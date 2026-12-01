//
//  AudioInputDevice.swift
//  Presto
//

import CoreAudio
import Foundation
import os

/// A macOS audio input device (built-in Mac microphone, AirPods, USB mic,
/// Continuity iPhone microphone, etc.) discovered through Core Audio.
public struct AudioInputDevice: Identifiable, Hashable, Codable, Sendable {
    public enum Transport: String, Codable, Sendable, Hashable {
        case builtIn
        case bluetooth
        case usb
        case continuity
        case airPlay
        case virtual
        case external

        public var label: String {
            switch self {
            case .builtIn: "Built-in"
            case .bluetooth: "Bluetooth"
            case .usb: "USB"
            case .continuity: "Continuity"
            case .airPlay: "AirPlay"
            case .virtual: "Virtual"
            case .external: "External"
            }
        }
    }

    public static let preferenceKey = "selectedMicrophoneUID"
    public static let preferenceNameKey = "selectedMicrophoneName"

    /// Stable Core Audio device UID persisted across reconnects and restarts.
    public let uid: String
    /// Current Core Audio runtime object ID for this session.
    public let deviceID: AudioDeviceID
    /// User-visible device name (e.g. "MacBook Pro Microphone", "AirPods Pro").
    public let name: String
    /// Hardware/software transport category.
    public let transport: Transport
    /// Total input channel count reported by Core Audio.
    public let inputChannelCount: Int
    /// Whether this device is currently macOS's default audio input device.
    public let isDefault: Bool

    public var id: String { uid }

    /// Native SF Symbol reflecting the hardware form factor.
    public var systemImage: String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("iphone") { return "iphone" }
        if lower.contains("ipad") { return "ipad" }
        switch transport {
        case .builtIn: return "laptopcomputer"
        case .bluetooth: return "headphones"
        case .continuity: return "iphone"
        case .airPlay: return "airplayaudio"
        case .usb, .external, .virtual: return "mic.fill"
        }
    }

    /// Concise secondary metadata describing the device's transport and default role.
    public var subtitle: String {
        isDefault ? "\(transport.label) · System default" : transport.label
    }
}

/// Discovers macOS audio input devices and listens for Core Audio hot-plug and
/// default-input changes (such as AirPods connecting or disconnecting).
final class AudioInputDeviceManager: @unchecked Sendable {
    private static let internalAggregatePrefix = "app.getdroppy.droplet.presto.aggregate."

    private struct ListenerState: @unchecked Sendable {
        var devicesBlock: AudioObjectPropertyListenerBlock?
        var defaultInputBlock: AudioObjectPropertyListenerBlock?
    }

    private let listenerState = OSAllocatedUnfairLock(initialState: ListenerState())
    private let listenerQueue = DispatchQueue(
        label: "app.getdroppy.droplet.presto.audio-devices",
        qos: .utility
    )

    /// Returns all currently connected macOS audio input devices, sorted with
    /// the current system default first, then built-in, then alphabetically.
    static func availableInputDevices() -> [AudioInputDevice] {
        guard let dataSize = AudioObjectID.system.propertyDataSize(kAudioHardwarePropertyDevices) else {
            return []
        }

        var mutableSize = dataSize
        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: kAudioObjectUnknown, count: deviceCount)
        var devicesAddress = AudioObjectPropertyAddress.global(kAudioHardwarePropertyDevices)
        guard AudioObjectGetPropertyData(.system, &devicesAddress, 0, nil, &mutableSize, &deviceIDs) == noErr else {
            return []
        }

        let defaultInputID = AudioObjectID.system.propertyData(
            kAudioHardwarePropertyDefaultInputDevice,
            initial: AudioDeviceID(kAudioObjectUnknown)
        ) ?? AudioDeviceID(kAudioObjectUnknown)

        var discovered: [AudioInputDevice] = []
        discovered.reserveCapacity(deviceIDs.count)

        for deviceID in deviceIDs where deviceID != kAudioObjectUnknown {
            let inputChannels = inputChannelCount(for: deviceID)
            guard inputChannels > 0 else { continue }

            guard let uid = deviceID.stringProperty(kAudioDevicePropertyDeviceUID),
                  !uid.isEmpty,
                  !uid.hasPrefix(internalAggregatePrefix) else {
                continue
            }

            let name = deviceID.stringProperty(kAudioObjectPropertyName) ?? "Microphone"
            let transport = transportType(for: deviceID, name: name)

            discovered.append(
                AudioInputDevice(
                    uid: uid,
                    deviceID: deviceID,
                    name: name,
                    transport: transport,
                    inputChannelCount: inputChannels,
                    isDefault: deviceID == defaultInputID
                )
            )
        }

        return discovered.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault {
                return lhs.isDefault
            }
            if (lhs.transport == .builtIn) != (rhs.transport == .builtIn) {
                return lhs.transport == .builtIn
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Resolves a persisted microphone UID to its live Core Audio `AudioDeviceID`
    /// via a direct O(1) translation query, verifying the device has input channels.
    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        guard !uid.isEmpty,
              !uid.hasPrefix(internalAggregatePrefix),
              let deviceID = AudioObjectID.translateUIDToDevice(uid),
              inputChannelCount(for: deviceID) > 0 else {
            return nil
        }
        return deviceID
    }

    /// Queries connected macOS audio input devices off the main actor.
    func fetchAvailableInputDevices() async -> [AudioInputDevice] {
        await withCheckedContinuation { continuation in
            listenerQueue.async {
                continuation.resume(returning: Self.availableInputDevices())
            }
        }
    }

    /// Begins observing Core Audio device list and default-input changes.
    func startObserving(onChange: @escaping @Sendable () -> Void) {
        stopObserving()

        let block: AudioObjectPropertyListenerBlock = { _, _ in onChange() }
        var devicesAddress = AudioObjectPropertyAddress.global(kAudioHardwarePropertyDevices)
        var defaultInputAddress = AudioObjectPropertyAddress.global(kAudioHardwarePropertyDefaultInputDevice)

        let status1 = AudioObjectAddPropertyListenerBlock(.system, &devicesAddress, listenerQueue, block)
        let status2 = AudioObjectAddPropertyListenerBlock(.system, &defaultInputAddress, listenerQueue, block)

        listenerState.withLockUnchecked { state in
            state.devicesBlock = (status1 == noErr) ? block : nil
            state.defaultInputBlock = (status2 == noErr) ? block : nil
        }
    }

    /// Stops observing Core Audio device changes and releases listener blocks.
    func stopObserving() {
        let removed = listenerState.withLockUnchecked { state -> ListenerState in
            let copy = state
            state.devicesBlock = nil
            state.defaultInputBlock = nil
            return copy
        }

        if let devBlock = removed.devicesBlock {
            var devicesAddress = AudioObjectPropertyAddress.global(kAudioHardwarePropertyDevices)
            AudioObjectRemovePropertyListenerBlock(.system, &devicesAddress, listenerQueue, devBlock)
        }
        if let defBlock = removed.defaultInputBlock {
            var defaultInputAddress = AudioObjectPropertyAddress.global(kAudioHardwarePropertyDefaultInputDevice)
            AudioObjectRemovePropertyListenerBlock(.system, &defaultInputAddress, listenerQueue, defBlock)
        }
    }

    deinit {
        stopObserving()
    }

    // MARK: - Core Audio Helpers

    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        guard let size = deviceID.propertyDataSize(
            kAudioDevicePropertyStreamConfiguration,
            scope: kAudioDevicePropertyScopeInput
        ) else {
            return 0
        }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }

        var mutableSize = size
        var address = AudioObjectPropertyAddress.input(kAudioDevicePropertyStreamConfiguration)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &mutableSize, raw) == noErr else {
            return 0
        }

        let bufferList = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func transportType(for deviceID: AudioDeviceID, name: String) -> AudioInputDevice.Transport {
        if let transport = deviceID.propertyData(kAudioDevicePropertyTransportType, initial: UInt32(0)) {
            switch transport {
            case kAudioDeviceTransportTypeBuiltIn:
                return .builtIn
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
                return .bluetooth
            case kAudioDeviceTransportTypeUSB:
                return .usb
            case kAudioDeviceTransportTypeAirPlay:
                return .airPlay
            case kAudioDeviceTransportTypeContinuityCaptureWired,
                 kAudioDeviceTransportTypeContinuityCaptureWireless:
                return .continuity
            case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeVirtual:
                return .virtual
            default:
                break
            }
        }

        let lower = name.lowercased()
        if lower.contains("airpods") || lower.contains("bluetooth") { return .bluetooth }
        if lower.contains("iphone") || lower.contains("ipad") { return .continuity }
        return .external
    }
}

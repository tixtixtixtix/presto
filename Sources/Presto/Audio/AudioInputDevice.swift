//
//  AudioInputDevice.swift
//  Presto
//
//

import CoreAudio
import Foundation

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
        if lower.contains("airpods max") {
            return "airpodsmax"
        }
        if lower.contains("airpods pro") {
            return "airpodspro"
        }
        if lower.contains("airpods") {
            return "airpods"
        }
        if lower.contains("iphone") {
            return "iphone"
        }
        if lower.contains("ipad") {
            return "ipad"
        }
        switch transport {
        case .builtIn:
            return "laptopcomputer"
        case .bluetooth:
            return "headphones"
        case .continuity:
            return "iphone"
        case .airPlay:
            return "airplayaudio"
        case .usb, .external, .virtual:
            return "mic.fill"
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

    private let lock = NSLock()
    private let listenerQueue = DispatchQueue(
        label: "app.getdroppy.droplet.presto.audio-devices",
        qos: .utility
    )
    private var devicesListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?

    /// Returns all currently connected macOS audio input devices, sorted with
    /// the current system default first, then built-in, then alphabetically.
    static func availableInputDevices() -> [AudioInputDevice] {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &devicesAddress, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return []
        }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: kAudioObjectUnknown, count: deviceCount)
        guard AudioObjectGetPropertyData(systemObject, &devicesAddress, 0, nil, &dataSize, &deviceIDs) == noErr else {
            return []
        }

        let defaultInputID = defaultInputDeviceID()
        var discovered: [AudioInputDevice] = []
        discovered.reserveCapacity(deviceIDs.count)

        for deviceID in deviceIDs where deviceID != kAudioObjectUnknown {
            let inputChannels = inputChannelCount(for: deviceID)
            guard inputChannels > 0 else { continue }

            guard let uid = stringProperty(kAudioDevicePropertyDeviceUID, on: deviceID),
                  !uid.isEmpty,
                  !uid.hasPrefix(internalAggregatePrefix) else {
                continue
            }

            let name = stringProperty(kAudioObjectPropertyName, on: deviceID) ?? "Microphone"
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

    /// Resolves a persisted microphone UID to its live Core Audio `AudioDeviceID`.
    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        availableInputDevices().first(where: { $0.uid == uid })?.deviceID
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

        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            onChange()
        }

        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var defaultInputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status1 = AudioObjectAddPropertyListenerBlock(systemObject, &devicesAddress, listenerQueue, block)
        let status2 = AudioObjectAddPropertyListenerBlock(systemObject, &defaultInputAddress, listenerQueue, block)

        lock.lock()
        devicesListenerBlock = (status1 == noErr) ? block : nil
        defaultInputListenerBlock = (status2 == noErr) ? block : nil
        lock.unlock()
    }

    /// Stops observing Core Audio device changes and releases listener blocks.
    func stopObserving() {
        lock.lock()
        let devBlock = devicesListenerBlock
        let defBlock = defaultInputListenerBlock
        devicesListenerBlock = nil
        defaultInputListenerBlock = nil
        lock.unlock()

        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        if let devBlock {
            var devicesAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &devicesAddress, listenerQueue, devBlock)
        }
        if let defBlock {
            var defaultInputAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &defaultInputAddress, listenerQueue, defBlock)
        }
    }

    deinit {
        stopObserving()
    }

    // MARK: - Core Audio Helpers

    private static func defaultInputDeviceID() -> AudioDeviceID {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size > 0 else {
            return 0
        }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else {
            return 0
        }

        let bufferList = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(
        _ selector: AudioObjectPropertySelector,
        on deviceID: AudioDeviceID
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr, let cfString = value?.takeRetainedValue() else {
            return nil
        }
        return (cfString as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func transportType(for deviceID: AudioDeviceID, name: String) -> AudioInputDevice.Transport {
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport)
        if status == noErr {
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
        if lower.contains("airpods") || lower.contains("bluetooth") {
            return .bluetooth
        }
        if lower.contains("iphone") || lower.contains("ipad") {
            return .continuity
        }
        return .external
    }
}

//
//  SystemAudioCapturer.swift
//  Presto
//

@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import CoreMedia
import Foundation
import os
@preconcurrency import ScreenCaptureKit

/// Captures internal macOS audio playback for ShazamKit matching.
///
/// Uses Core Audio process taps (`AudioHardwareCreateProcessTap`) on macOS 14.2+
/// to capture stereo system audio with minimal overhead and no screen video,
/// falling back cleanly to `ScreenCaptureKit` (`SCStream`) audio capture when
/// unavailable or on macOS 14.0–14.1.
final class SystemAudioCapturer: @unchecked Sendable {
    typealias BufferHandler = @Sendable (AVAudioPCMBuffer, AVAudioTime?) -> Void

    enum CaptureError: Error, LocalizedError {
        case permissionDenied
        case noDisplayAvailable
        case coreAudioFailed(OSStatus)
        case invalidAudioFormat

        var errorDescription: String? {
            switch self {
            case .permissionDenied:
                "System audio recording permission was denied."
            case .noDisplayAvailable:
                "No display was found for system audio capture."
            case .coreAudioFailed(let status):
                "Core Audio tap failed with status \(status)."
            case .invalidAudioFormat:
                "Could not determine a valid PCM format for system audio."
            }
        }
    }

    private struct ActiveBackends: Sendable {
        var coreAudio: (any Sendable)?
        var screenCapture: ScreenCaptureAudioBackend?
    }

    private let backends = OSAllocatedUnfairLock(initialState: ActiveBackends())

    func start(onBuffer: @escaping BufferHandler) async throws {
        stop()

        if #available(macOS 14.2, *) {
            let tapBackend = CoreAudioProcessTapBackend()
            do {
                try tapBackend.start(onBuffer: onBuffer)
                backends.withLock { $0.coreAudio = tapBackend }
                return
            } catch {
                tapBackend.stop()
                // Fall through to ScreenCaptureKit audio capture if the Core Audio
                // process tap fails (e.g. missing audio capture entitlement or
                // driver error).
            }
        }

        let scBackend = ScreenCaptureAudioBackend()
        do {
            try await scBackend.start(onBuffer: onBuffer)
            backends.withLock { $0.screenCapture = scBackend }
        } catch {
            scBackend.stop()
            throw error
        }
    }

    func stop() {
        let removed = backends.withLock { state -> ActiveBackends in
            let copy = state
            state.coreAudio = nil
            state.screenCapture = nil
            return copy
        }

        if #available(macOS 14.2, *), let tap = removed.coreAudio as? CoreAudioProcessTapBackend {
            tap.stop()
        }
        removed.screenCapture?.stop()
    }

    deinit {
        stop()
    }
}

// MARK: - Core Audio Process Tap (macOS 14.2+)

@available(macOS 14.2, *)
private final class CoreAudioProcessTapBackend: @unchecked Sendable {
    private struct TapState {
        var tapID: AudioObjectID = kAudioObjectUnknown
        var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
        var ioProcID: AudioDeviceIOProcID?
    }

    private let state = OSAllocatedUnfairLock(initialState: TapState())
    private let ioQueue = DispatchQueue(label: "app.getdroppy.droplet.presto.coreaudio-tap", qos: .userInitiated)

    func start(onBuffer: @escaping SystemAudioCapturer.BufferHandler) throws {
        stop()

        let excludedProcesses = AudioObjectID
            .translatePIDToProcessObject(ProcessInfo.processInfo.processIdentifier)
            .map { [$0] } ?? []
        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: excludedProcesses)
        let tapUUID = UUID()
        tapDescription.uuid = tapUUID
        tapDescription.muteBehavior = .unmuted
        tapDescription.isPrivate = true
        tapDescription.isExclusive = true

        var createdTapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
        guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
            throw SystemAudioCapturer.CaptureError.coreAudioFailed(tapStatus)
        }

        guard var asbd = createdTapID.propertyData(
            kAudioTapPropertyFormat,
            initial: AudioStreamBasicDescription()
        ),
        let format = AVAudioFormat(streamDescription: &asbd),
        format.sampleRate > 0,
        format.channelCount > 0 else {
            AudioHardwareDestroyProcessTap(createdTapID)
            throw SystemAudioCapturer.CaptureError.invalidAudioFormat
        }

        let aggregateUID = "app.getdroppy.droplet.presto.aggregate.\(tapUUID.uuidString)"
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "Presto System Audio",
            kAudioAggregateDeviceUIDKey as String: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceIsStackedKey as String: false,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceTapListKey as String: [
                [
                    kAudioSubTapUIDKey as String: tapUUID.uuidString,
                    kAudioSubTapDriftCompensationKey as String: true
                ]
            ]
        ]

        var createdAggregateID: AudioObjectID = kAudioObjectUnknown
        let aggregateStatus = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary,
            &createdAggregateID
        )
        guard aggregateStatus == noErr, createdAggregateID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(createdTapID)
            throw SystemAudioCapturer.CaptureError.coreAudioFailed(aggregateStatus)
        }

        let bytesPerFrame = max(UInt32(1), asbd.mBytesPerFrame)
        let bytesPerSample = max(UInt32(1), asbd.mBitsPerChannel / 8)
        let isInterleaved = format.isInterleaved
        var createdIOProcID: AudioDeviceIOProcID?

        let procStatus = AudioDeviceCreateIOProcIDWithBlock(
            &createdIOProcID,
            createdAggregateID,
            ioQueue
        ) { _, inInputData, inInputTime, _, _ in
            let bufferList = UnsafeMutableAudioBufferListPointer(
                UnsafeMutablePointer(mutating: inInputData)
            )
            guard let firstBuffer = bufferList.first, firstBuffer.mDataByteSize > 0 else { return }

            let divisor = isInterleaved ? bytesPerFrame : bytesPerSample
            let frameCount = AVAudioFrameCount(firstBuffer.mDataByteSize / divisor)
            guard frameCount > 0,
                  let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
                return
            }
            pcmBuffer.frameLength = frameCount

            let dstList = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
            let count = min(bufferList.count, dstList.count)
            for idx in 0..<count {
                guard let srcData = bufferList[idx].mData,
                      let dstData = dstList[idx].mData else { continue }
                let copyBytes = Int(min(bufferList[idx].mDataByteSize, dstList[idx].mDataByteSize))
                if copyBytes > 0 {
                    memcpy(dstData, srcData, copyBytes)
                }
            }

            let audioTime = AVAudioTime(audioTimeStamp: inInputTime, sampleRate: format.sampleRate)
            onBuffer(pcmBuffer, audioTime)
        }

        guard procStatus == noErr, let ioProc = createdIOProcID else {
            AudioHardwareDestroyAggregateDevice(createdAggregateID)
            AudioHardwareDestroyProcessTap(createdTapID)
            throw SystemAudioCapturer.CaptureError.coreAudioFailed(procStatus)
        }

        let startStatus = AudioDeviceStart(createdAggregateID, ioProc)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(createdAggregateID, ioProc)
            AudioHardwareDestroyAggregateDevice(createdAggregateID)
            AudioHardwareDestroyProcessTap(createdTapID)
            throw SystemAudioCapturer.CaptureError.coreAudioFailed(startStatus)
        }

        let finalTapID = createdTapID
        let finalAggregateID = createdAggregateID
        state.withLock {
            $0.tapID = finalTapID
            $0.aggregateDeviceID = finalAggregateID
            $0.ioProcID = ioProc
        }
    }

    func stop() {
        let removed = state.withLock { current -> TapState in
            let copy = current
            current = TapState()
            return copy
        }

        if removed.aggregateDeviceID != kAudioObjectUnknown {
            if let currentProc = removed.ioProcID {
                AudioDeviceStop(removed.aggregateDeviceID, currentProc)
                AudioDeviceDestroyIOProcID(removed.aggregateDeviceID, currentProc)
            }
            AudioHardwareDestroyAggregateDevice(removed.aggregateDeviceID)
        }
        if removed.tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(removed.tapID)
        }
    }

    deinit {
        stop()
    }
}

// MARK: - ScreenCaptureKit Audio Fallback (macOS 14.0+)

private final class ScreenCaptureAudioBackend: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private struct StreamState {
        var stream: SCStream?
        var bufferHandler: SystemAudioCapturer.BufferHandler?
    }

    private let state = OSAllocatedUnfairLock(initialState: StreamState())
    private let sampleQueue = DispatchQueue(label: "app.getdroppy.droplet.presto.sckit-audio", qos: .userInitiated)
    // Accessed exclusively on `sampleQueue`.
    private var cachedASBD: AudioStreamBasicDescription?
    private var cachedAudioFormat: AVAudioFormat?

    func start(onBuffer: @escaping SystemAudioCapturer.BufferHandler) async throws {
        stop()

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw Self.mappedError(error)
        }

        guard let display = content.displays.first else {
            throw SystemAudioCapturer.CaptureError.noDisplayAvailable
        }

        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        // Minimal video configuration required by macOS 14 SCStream audio-only capture.
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.showsCursor = false

        let createdStream = SCStream(filter: filter, configuration: configuration, delegate: self)

        state.withLock {
            $0.bufferHandler = onBuffer
            $0.stream = createdStream
        }

        try createdStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)

        do {
            try await createdStream.startCapture()
        } catch {
            stop()
            throw Self.mappedError(error)
        }
    }

    func stop() {
        let activeStream = state.withLock { current -> SCStream? in
            let existing = current.stream
            current.stream = nil
            current.bufferHandler = nil
            return existing
        }

        sampleQueue.async { [weak self] in
            self?.cachedASBD = nil
            self?.cachedAudioFormat = nil
        }

        guard let activeStream else { return }
        Task {
            try? await activeStream.stopCapture()
        }
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .audio, sampleBuffer.isValid else { return }
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0 else { return }

        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription),
              let audioFormat = resolvedAudioFormat(for: asbdPointer),
              let pcmBuffer = AVAudioPCMBuffer(
                  pcmFormat: audioFormat,
                  frameCapacity: AVAudioFrameCount(frameCount)
              ) else {
            return
        }

        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)
        let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: pcmBuffer.mutableAudioBufferList
        )
        guard copyStatus == noErr else { return }

        let handler = state.withLock { $0.bufferHandler }
        handler?(pcmBuffer, nil)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        stop()
    }

    private func resolvedAudioFormat(
        for asbdPointer: UnsafePointer<AudioStreamBasicDescription>
    ) -> AVAudioFormat? {
        let incoming = asbdPointer.pointee
        if let cached = cachedASBD,
           let format = cachedAudioFormat,
           cached.mSampleRate == incoming.mSampleRate,
           cached.mFormatID == incoming.mFormatID,
           cached.mFormatFlags == incoming.mFormatFlags,
           cached.mBytesPerPacket == incoming.mBytesPerPacket,
           cached.mFramesPerPacket == incoming.mFramesPerPacket,
           cached.mBytesPerFrame == incoming.mBytesPerFrame,
           cached.mChannelsPerFrame == incoming.mChannelsPerFrame,
           cached.mBitsPerChannel == incoming.mBitsPerChannel {
            return format
        }
        guard let format = AVAudioFormat(streamDescription: asbdPointer) else {
            return nil
        }
        cachedASBD = incoming
        cachedAudioFormat = format
        return format
    }

    private static func mappedError(_ error: any Error) -> any Error {
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain,
           nsError.code == SCStreamError.userDeclined.rawValue {
            return SystemAudioCapturer.CaptureError.permissionDenied
        }
        return error
    }
}

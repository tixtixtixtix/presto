//
//  SystemAudioCapturer.swift
//  Presto
//

@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import CoreMedia
import Foundation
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

    private let lock = NSLock()
    private var coreAudioBackend: AnyObject?
    private var screenCaptureBackend: ScreenCaptureAudioBackend?

    func start(onBuffer: @escaping BufferHandler) async throws {
        stop()

        if #available(macOS 14.2, *) {
            let tapBackend = CoreAudioProcessTapBackend()
            do {
                try tapBackend.start(onBuffer: onBuffer)
                lock.withLock {
                    self.coreAudioBackend = tapBackend
                }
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
            lock.withLock {
                self.screenCaptureBackend = scBackend
            }
        } catch {
            scBackend.stop()
            throw error
        }
    }

    func stop() {
        lock.lock()
        let currentCoreAudio = coreAudioBackend
        let currentSC = screenCaptureBackend
        coreAudioBackend = nil
        screenCaptureBackend = nil
        lock.unlock()

        if #available(macOS 14.2, *), let tap = currentCoreAudio as? CoreAudioProcessTapBackend {
            tap.stop()
        }
        currentSC?.stop()
    }

    deinit {
        stop()
    }
}

// MARK: - Core Audio Process Tap (macOS 14.2+)

@available(macOS 14.2, *)
private final class CoreAudioProcessTapBackend: @unchecked Sendable {
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "app.getdroppy.droplet.presto.coreaudio-tap", qos: .userInitiated)
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?

    func start(onBuffer: @escaping SystemAudioCapturer.BufferHandler) throws {
        stop()

        let excludedProcesses = currentProcessAudioObjectID().map { [$0] } ?? []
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

        var asbd = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let formatStatus = AudioObjectGetPropertyData(
            createdTapID,
            &formatAddress,
            0,
            nil,
            &formatSize,
            &asbd
        )
        guard formatStatus == noErr,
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

            let frameCount: AVAudioFrameCount
            if isInterleaved {
                frameCount = AVAudioFrameCount(firstBuffer.mDataByteSize / bytesPerFrame)
            } else {
                let bytesPerSample = max(UInt32(1), asbd.mBitsPerChannel / 8)
                frameCount = AVAudioFrameCount(firstBuffer.mDataByteSize / bytesPerSample)
            }
            guard frameCount > 0 else { return }

            guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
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

        lock.lock()
        tapID = createdTapID
        aggregateDeviceID = createdAggregateID
        ioProcID = ioProc
        lock.unlock()
    }

    func stop() {
        lock.lock()
        let currentTap = tapID
        let currentAggregate = aggregateDeviceID
        let currentProc = ioProcID
        tapID = kAudioObjectUnknown
        aggregateDeviceID = kAudioObjectUnknown
        ioProcID = nil
        lock.unlock()

        if currentAggregate != kAudioObjectUnknown {
            if let currentProc {
                AudioDeviceStop(currentAggregate, currentProc)
                AudioDeviceDestroyIOProcID(currentAggregate, currentProc)
            }
            AudioHardwareDestroyAggregateDevice(currentAggregate)
        }
        if currentTap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(currentTap)
        }
    }

    deinit {
        stop()
    }

    private func currentProcessAudioObjectID() -> AudioObjectID? {
        var pid = ProcessInfo.processInfo.processIdentifier
        var objectID: AudioObjectID = kAudioObjectUnknown
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &dataSize,
            &objectID
        )
        guard status == noErr, objectID != kAudioObjectUnknown else { return nil }
        return objectID
    }
}

// MARK: - ScreenCaptureKit Audio Fallback (macOS 14.0+)

private final class ScreenCaptureAudioBackend: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let sampleQueue = DispatchQueue(label: "app.getdroppy.droplet.presto.sckit-audio", qos: .userInitiated)
    private var stream: SCStream?
    private var bufferHandler: SystemAudioCapturer.BufferHandler?

    func start(onBuffer: @escaping SystemAudioCapturer.BufferHandler) async throws {
        stop()

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch let error as NSError {
            if error.domain == SCStreamErrorDomain,
               error.code == SCStreamError.userDeclined.rawValue {
                throw SystemAudioCapturer.CaptureError.permissionDenied
            }
            throw error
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

        lock.withLock {
            self.bufferHandler = onBuffer
            self.stream = createdStream
        }

        try createdStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)

        do {
            try await createdStream.startCapture()
        } catch let error as NSError {
            stop()
            if error.domain == SCStreamErrorDomain,
               error.code == SCStreamError.userDeclined.rawValue {
                throw SystemAudioCapturer.CaptureError.permissionDenied
            }
            throw error
        }
    }

    func stop() {
        lock.lock()
        let activeStream = stream
        stream = nil
        bufferHandler = nil
        lock.unlock()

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
              let audioFormat = AVAudioFormat(streamDescription: asbdPointer),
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

        lock.lock()
        let handler = bufferHandler
        lock.unlock()

        handler?(pcmBuffer, nil)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        stop()
    }
}

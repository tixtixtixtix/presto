//
//  MicrophoneAudioCapturer.swift
//  Presto
//

@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import os

/// Captures ambient microphone audio through `AVAudioEngine` and streams PCM
/// buffers suitable for `SHSession.matchStreamingBuffer(_:at:)`.
final class MicrophoneAudioCapturer: @unchecked Sendable {
    typealias BufferHandler = @Sendable (AVAudioPCMBuffer, AVAudioTime?) -> Void

    enum CaptureError: Error, LocalizedError {
        case invalidInputFormat
        case converterUnavailable
        case deviceSelectionFailed(OSStatus)

        var errorDescription: String? {
            switch self {
            case .invalidInputFormat:
                "No active microphone input format was reported by macOS."
            case .converterUnavailable:
                "Could not prepare the audio converter for the selected microphone."
            case .deviceSelectionFailed(let status):
                "Could not switch audio capture to the selected microphone (Core Audio status \(status))."
            }
        }
    }

    private struct State: @unchecked Sendable {
        var generation: UInt64 = 0
        var engine: AVAudioEngine?
    }

    private struct EngineBox: @unchecked Sendable {
        let engine: AVAudioEngine
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let captureQueue = DispatchQueue(
        label: "app.getdroppy.droplet.presto.microphone-capture",
        qos: .userInitiated
    )

    func start(deviceID: AudioDeviceID? = nil, onBuffer: @escaping BufferHandler) async throws {
        try Task.checkCancellation()

        let (token, previousEngine) = state.withLockUnchecked { current -> (UInt64, EngineBox?) in
            current.generation &+= 1
            let previous = current.engine.map(EngineBox.init)
            current.engine = nil
            return (current.generation, previous)
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                captureQueue.async { [weak self] in
                    if let previousEngine {
                        Self.tearDown(previousEngine.engine)
                    }

                    guard let self else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    guard self.state.withLockUnchecked({ $0.generation == token }) else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    do {
                        let engine = try Self.createAndStartEngine(deviceID: deviceID, onBuffer: onBuffer)
                        let shouldKeep = self.state.withLockUnchecked { current -> Bool in
                            guard current.generation == token else { return false }
                            current.engine = engine
                            return true
                        }

                        if !shouldKeep {
                            Self.tearDown(engine)
                            continuation.resume(throwing: CancellationError())
                            return
                        }

                        continuation.resume(returning: ())
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            let engineToStop = self.state.withLockUnchecked { current -> EngineBox? in
                guard current.generation == token else { return nil }
                current.generation &+= 1
                let existing = current.engine.map(EngineBox.init)
                current.engine = nil
                return existing
            }

            if let engineToStop {
                self.captureQueue.async {
                    Self.tearDown(engineToStop.engine)
                }
            }
        }
    }

    func stop() {
        let engineToStop = state.withLockUnchecked { current -> EngineBox? in
            current.generation &+= 1
            let existing = current.engine.map(EngineBox.init)
            current.engine = nil
            return existing
        }

        guard let engineToStop else { return }
        captureQueue.async {
            Self.tearDown(engineToStop.engine)
        }
    }

    deinit {
        stop()
    }

    private static func createAndStartEngine(
        deviceID: AudioDeviceID?,
        onBuffer: @escaping BufferHandler
    ) throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        if let deviceID, deviceID != kAudioObjectUnknown {
            guard let audioUnit = inputNode.audioUnit else {
                throw CaptureError.deviceSelectionFailed(kAudioUnitErr_NoConnection)
            }
            var mutableDeviceID = deviceID
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &mutableDeviceID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            guard status == noErr else {
                throw CaptureError.deviceSelectionFailed(status)
            }
        }

        let hardwareFormat = inputNode.outputFormat(forBus: 0)

        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            throw CaptureError.invalidInputFormat
        }

        // ShazamKit accepts 1- or 2-channel standard PCM buffers. Downmix
        // multi-channel (>2) or non-standard audio interfaces into clean mono Float32.
        let needsConversion = hardwareFormat.channelCount > 2 || !hardwareFormat.isStandard
        let targetFormat: AVAudioFormat
        let converter: AVAudioConverter?

        if needsConversion {
            guard let mono = AVAudioFormat(
                standardFormatWithSampleRate: hardwareFormat.sampleRate,
                channels: 1
            ),
            let audioConverter = AVAudioConverter(from: hardwareFormat, to: mono) else {
                throw CaptureError.converterUnavailable
            }
            targetFormat = mono
            converter = audioConverter
        } else {
            targetFormat = hardwareFormat
            converter = nil
        }

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: hardwareFormat) { buffer, time in
            guard buffer.frameLength > 0 else { return }
            if let converter {
                guard let converted = AVAudioPCMBuffer(
                    pcmFormat: targetFormat,
                    frameCapacity: buffer.frameLength
                ) else { return }

                var conversionError: NSError?
                var didSupply = false
                let status = converter.convert(to: converted, error: &conversionError) { _, outStatus in
                    if didSupply {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    didSupply = true
                    outStatus.pointee = .haveData
                    return buffer
                }
                if status == .haveData, converted.frameLength > 0 {
                    onBuffer(converted, time)
                }
            } else {
                onBuffer(buffer, time)
            }
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            engine.reset()
            throw error
        }

        return engine
    }

    private static func tearDown(_ engine: AVAudioEngine) {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine.reset()
    }
}

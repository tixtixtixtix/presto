//
//  MicrophoneAudioCapturer.swift
//  Presto
//

@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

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

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var isRunning = false

    func start(deviceID: AudioDeviceID? = nil, onBuffer: @escaping BufferHandler) throws {
        stop()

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
            ) else {
                throw CaptureError.converterUnavailable
            }
            guard let audioConverter = AVAudioConverter(from: hardwareFormat, to: mono) else {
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

        lock.lock()
        self.engine = engine
        self.isRunning = true
        lock.unlock()
    }

    func stop() {
        lock.lock()
        let currentEngine = engine
        engine = nil
        isRunning = false
        lock.unlock()

        guard let currentEngine else { return }
        currentEngine.inputNode.removeTap(onBus: 0)
        currentEngine.stop()
        currentEngine.reset()
    }

    deinit {
        stop()
    }
}

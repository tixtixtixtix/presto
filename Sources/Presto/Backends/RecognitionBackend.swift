//
//  RecognitionBackend.swift
//  Presto
//

@preconcurrency import AVFoundation
import CoreAudio
import DroppyKit
import Foundation

/// Normalized outcome returned by any `RecognitionBackend`.
public enum RecognitionOutcome: Equatable, Sendable {
    case matched(MatchedSong)
    case noMatch
}

/// Structured failure thrown by a `RecognitionBackend`.
public enum RecognitionBackendFailure: Error, Equatable, Sendable {
    case cancelled
    case error(RecognitionError)
}

/// Per-run configuration handed to a `RecognitionBackend` when starting a scan.
@MainActor
struct RecognitionRunContext {
    let inputMode: AudioInputMode
    let shortcutName: String
    let preferredMicrophoneDeviceID: AudioDeviceID?
    let isShortcutKnownInstalled: Bool
    let host: DropletHost?
    let enrichment: SongEnrichmentPipeline
    let onShortcutStatusVerified: @MainActor (Bool) -> Void
}

/// Pluggable song recognition backend (Apple Shortcuts, Apple ShazamKit, or future providers).
@MainActor
protocol RecognitionBackend: AnyObject {
    var provider: RecognitionProvider { get }

    func recognize(
        context: RecognitionRunContext,
        onWaveformLevels: @escaping @MainActor ([CGFloat]) -> Void
    ) async throws -> RecognitionOutcome

    /// Attempts to swap the live audio source without cancelling an active scan.
    /// Returns `true` if handled in-place, or `false` if the coordinator should restart.
    func hotSwapInput(
        mode: AudioInputMode,
        preferredDeviceID: AudioDeviceID?,
        host: DropletHost?,
        onWaveformLevels: @escaping @MainActor ([CGFloat]) -> Void
    ) async -> Bool

    func stop()
}

extension RecognitionBackend {
    func hotSwapInput(
        mode: AudioInputMode,
        preferredDeviceID: AudioDeviceID?,
        host: DropletHost?,
        onWaveformLevels: @escaping @MainActor ([CGFloat]) -> Void
    ) async -> Bool {
        false
    }
}

/// Shared audio capture and real-time level-metering controller used by all backends.
@MainActor
final class AudioCaptureController {
    let levelMeter = AudioLevelMeter()
    private let microphoneCapturer = MicrophoneAudioCapturer()
    private let systemAudioCapturer = SystemAudioCapturer()

    func startCapture(
        mode: AudioInputMode,
        preferredDeviceID: AudioDeviceID?,
        host: DropletHost?,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime?) -> Void
    ) async throws {
        stop()
        switch mode {
        case .microphone:
            try await startMicrophone(preferredDeviceID: preferredDeviceID, host: host, onBuffer: onBuffer)
        case .systemAudio:
            try await systemAudioCapturer.start(onBuffer: onBuffer)
        }
    }

    func stop() {
        microphoneCapturer.stop()
        systemAudioCapturer.stop()
    }

    func resetMeter() {
        levelMeter.reset()
    }

    func snapshotLevels() -> [CGFloat] {
        levelMeter.snapshotLevels()
    }

    /// Starts microphone capture on the selected Core Audio device when connected,
    /// falling back gracefully to macOS's system default microphone on failure.
    private func startMicrophone(
        preferredDeviceID: AudioDeviceID?,
        host: DropletHost?,
        onBuffer: @escaping MicrophoneAudioCapturer.BufferHandler
    ) async throws {
        if let deviceID = preferredDeviceID, deviceID != kAudioObjectUnknown {
            do {
                try await microphoneCapturer.start(deviceID: deviceID, onBuffer: onBuffer)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                host?.log.notice("Selected microphone unavailable (\(error.localizedDescription)); falling back to system default.")
                microphoneCapturer.stop()
            }
        }
        try await microphoneCapturer.start(deviceID: nil, onBuffer: onBuffer)
    }
}

//
//  ShortcutsRecognitionBackend.swift
//  Presto
//

@preconcurrency import AVFoundation
import CoreAudio
@_weakLinked import DroppyKit
import Foundation

/// Apple Shortcuts recognition backend: runs the user's `Recognize Music`
/// shortcut via `/usr/bin/shortcuts`, drives a best-effort live audio waveform
/// in parallel, and enriches matched metadata via `SongEnrichmentPipeline`.
@MainActor
final class ShortcutsRecognitionBackend: RecognitionBackend {
    let provider: RecognitionProvider = .appleShortcuts

    private static let runTimeout: Duration = .seconds(25)

    private let audioCapture: AudioCaptureController
    private var activeMeterToken: UUID?

    init(audioCapture: AudioCaptureController) {
        self.audioCapture = audioCapture
    }

    func recognize(
        context: RecognitionRunContext,
        onWaveformLevels: @escaping @MainActor ([CGFloat]) -> Void
    ) async throws -> RecognitionOutcome {
        let trimmedName = context.shortcutName.trimmedNonEmpty ?? RecognitionProvider.defaultShortcutName

        // Always verify installation right before running when not yet confirmed
        // so a newly added Shortcut works immediately without a manual refresh.
        if !context.isShortcutKnownInstalled {
            let installed = await ShortcutInstaller.isShortcutInstalled(named: trimmedName)
            try Task.checkCancellation()
            context.onShortcutStatusVerified(installed)
            if !installed {
                throw RecognitionBackendFailure.error(.shortcutSetupRequired(trimmedName))
            }
        }

        // Start best-effort local audio capture purely for the live notch waveform.
        // Never block recognition if Droppy itself doesn't have mic/screen permission.
        await startWaveformMeter(
            mode: context.inputMode,
            preferredDeviceID: context.preferredMicrophoneDeviceID,
            host: context.host,
            onWaveformLevels: onWaveformLevels
        )
        defer { stop() }

        try Task.checkCancellation()

        let output: ShortcutsProcessRunner.Output
        do {
            output = try await ShortcutsProcessRunner.run(
                arguments: ["run", trimmedName, "--output-path", "-"],
                timeout: Self.runTimeout
            )
        } catch ShortcutsProcessRunner.RunnerError.cancelled {
            throw RecognitionBackendFailure.cancelled
        } catch ShortcutsProcessRunner.RunnerError.timedOut {
            return .noMatch
        } catch {
            throw RecognitionBackendFailure.error(.catalogFailed(error.localizedDescription))
        }

        try Task.checkCancellation()

        if output.exitStatus != 0 {
            let stderrText = String(decoding: output.stderr, as: UTF8.self)
            switch ShortcutOutputParser.classifyFailure(stderr: stderrText, exitStatus: output.exitStatus) {
            case .shortcutNotInstalled:
                context.onShortcutStatusVerified(false)
                throw RecognitionBackendFailure.error(.shortcutSetupRequired(trimmedName))
            case .noMatch:
                context.host?.log.info("Shortcuts returned no match (stdout: \(output.stdout.count) bytes)")
                return .noMatch
            case .executionFailed(let detail):
                throw RecognitionBackendFailure.error(.catalogFailed(detail))
            }
        }

        guard let rawSong = ShortcutOutputParser.parse(output.stdout) else {
            context.host?.log.info("Shortcuts returned no match (stdout: \(output.stdout.count) bytes)")
            return .noMatch
        }

        let enrichedSong: MatchedSong
        if context.host?.isGranted(.networkClient) ?? true {
            enrichedSong = await context.enrichment.enrichShortcutsMatch(
                rawSong,
                preferredService: context.musicService
            )
        } else {
            enrichedSong = rawSong
        }

        try Task.checkCancellation()
        return .matched(enrichedSong)
    }

    func hotSwapInput(
        mode: AudioInputMode,
        preferredDeviceID: AudioDeviceID?,
        host: DropletHost?,
        onWaveformLevels: @escaping @MainActor ([CGFloat]) -> Void
    ) async -> Bool {
        await startWaveformMeter(
            mode: mode,
            preferredDeviceID: preferredDeviceID,
            host: host,
            onWaveformLevels: onWaveformLevels
        )
        return true
    }

    func stop() {
        activeMeterToken = nil
        audioCapture.stop()
    }

    private func startWaveformMeter(
        mode: AudioInputMode,
        preferredDeviceID: AudioDeviceID?,
        host: DropletHost?,
        onWaveformLevels: @escaping @MainActor ([CGFloat]) -> Void
    ) async {
        audioCapture.stop()
        let token = UUID()
        activeMeterToken = token

        let canCapture: Bool
        switch mode {
        case .microphone:
            canCapture = host.map {
                $0.isGranted(.microphone) && $0.permissions.status(for: .microphone) == .granted
            } ?? true
        case .systemAudio:
            canCapture = host?.isGranted(.screenCapture) ?? true
        }

        guard canCapture else {
            onWaveformLevels(AudioLevelMeter.idleLevels)
            return
        }

        let meter = audioCapture.levelMeter
        let handler: @Sendable (AVAudioPCMBuffer, AVAudioTime?) -> Void = { [weak self] buffer, _ in
            if let levels = meter.process(buffer: buffer) {
                Task { @MainActor [weak self] in
                    guard let self, self.activeMeterToken == token else { return }
                    onWaveformLevels(levels)
                }
            }
        }

        do {
            try await audioCapture.startCapture(
                mode: mode,
                preferredDeviceID: preferredDeviceID,
                host: host,
                onBuffer: handler
            )
            if activeMeterToken != token {
                audioCapture.stop()
            }
        } catch {
            audioCapture.stop()
            onWaveformLevels(AudioLevelMeter.idleLevels)
        }
    }
}

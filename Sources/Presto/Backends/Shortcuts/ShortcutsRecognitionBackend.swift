//
//  ShortcutsRecognitionBackend.swift
//  Presto
//

import DroppyKit
import Foundation

/// Apple Shortcuts recognition backend: runs the user's `Recognize Music`
/// shortcut via `/usr/bin/shortcuts` and enriches matched metadata via
/// `SongEnrichmentPipeline`. The Shortcut always listens through macOS's
/// microphone directly, so this backend does not open local audio capture.
@MainActor
final class ShortcutsRecognitionBackend: RecognitionBackend {
    let provider: RecognitionProvider = .appleShortcuts

    private static let runTimeout: Duration = .seconds(25)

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
            enrichedSong = await context.enrichment.enrichShortcutsMatch(rawSong)
        } else {
            enrichedSong = rawSong
        }

        try Task.checkCancellation()
        return .matched(enrichedSong)
    }

    func stop() {}
}

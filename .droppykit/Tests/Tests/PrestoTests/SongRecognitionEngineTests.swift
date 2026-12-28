import Foundation
@testable import Presto
import Testing

@MainActor
private final class MockRecognitionBackend: RecognitionBackend {
    let provider: RecognitionProvider
    var nextResult: Result<RecognitionOutcome, any Error> = .success(.noMatch)
    var delay: Duration = .zero
    private(set) var stopCount = 0
    private(set) var runCount = 0

    init(provider: RecognitionProvider) {
        self.provider = provider
    }

    func recognize(
        context: RecognitionRunContext,
        onWaveformLevels: @escaping @MainActor ([CGFloat]) -> Void
    ) async throws -> RecognitionOutcome {
        runCount += 1
        onWaveformLevels([0.5, 0.7, 0.8, 0.6, 0.4, 0.2])
        if delay > .zero {
            try await Task.sleep(for: delay)
        }
        return try nextResult.get()
    }

    func stop() {
        stopCount += 1
    }
}

@Suite("SongRecognitionEngine & Droplet Helpers")
@MainActor
struct SongRecognitionEngineTests {
    @Test("Transitions idle -> listening -> matched and records history")
    func successfulMatchFlow() async throws {
        let mock = MockRecognitionBackend(provider: .appleShortcuts)
        let expected = MatchedSong(id: "track-1", title: "Something About Us", artist: "Daft Punk")
        mock.nextResult = .success(.matched(expected))

        let engine = SongRecognitionEngine(backends: [.appleShortcuts: mock])
        var callbackMatch: MatchedSong?
        engine.onMatchFound = { callbackMatch = $0 }

        engine.startListening()
        #expect(engine.state == .listening)

        try await Task.sleep(for: .milliseconds(30))

        #expect(engine.state == .matched(expected))
        #expect(callbackMatch == expected)
        #expect(engine.lastMatchedSong == expected)
        #expect(engine.songHistory == [expected])
    }

    @Test("Transitions to noMatch and structured error states")
    func noMatchAndErrorFlows() async throws {
        let mock = MockRecognitionBackend(provider: .appleShortcuts)
        let engine = SongRecognitionEngine(backends: [.appleShortcuts: mock])

        mock.nextResult = .success(.noMatch)
        engine.startListening()
        try await Task.sleep(for: .milliseconds(30))
        #expect(engine.state == .noMatch)
        #expect(engine.waveformState.levels == AudioLevelMeter.idleLevels)

        mock.nextResult = .failure(RecognitionBackendFailure.error(.shortcutSetupRequired("Presto Recognize")))
        engine.startListening()
        try await Task.sleep(for: .milliseconds(30))
        #expect(engine.state == .error(.shortcutSetupRequired("Presto Recognize")))
    }

    @Test("Cancelling listening stops backend and returns cleanly to idle")
    func cancelFlow() async throws {
        let mock = MockRecognitionBackend(provider: .appleShortcuts)
        mock.delay = .seconds(5)
        mock.nextResult = .success(.noMatch)

        let engine = SongRecognitionEngine(backends: [.appleShortcuts: mock])
        engine.startListening()
        #expect(engine.state == .listening)

        engine.cancelListening()
        #expect(engine.state == .idle)
        #expect(mock.stopCount >= 1)
        #expect(engine.waveformState.levels == AudioLevelMeter.idleLevels)
    }

    @Test("Widget content height formula matches single and split layouts")
    func widgetContentHeightsFormula() {
        #expect(PrestoDroplet.widgetContentHeights(for: .recognize, historyCount: 0) == (86, 108))
        #expect(PrestoDroplet.widgetContentHeights(for: .history, historyCount: 0) == (86, 88))
        #expect(PrestoDroplet.widgetContentHeights(for: .history, historyCount: 1) == (104, 80))
        #expect(PrestoDroplet.widgetContentHeights(for: .history, historyCount: 2) == (172, 130))
        #expect(PrestoDroplet.widgetContentHeights(for: .history, historyCount: 3) == (240, 180))
        #expect(PrestoDroplet.widgetContentHeights(for: .history, historyCount: 12) == (274, 204))
    }

    @Test("RecognizeRowModel maps states consistently across providers and layouts")
    func recognizeRowModelMapping() {
        let listeningShazam = RecognizeRowModel(
            state: .listening,
            provider: .shazamKit,
            inputMode: .microphone,
            needsShortcutSetup: false,
            isSplit: false
        )
        #expect(listeningShazam.showsLiveWaveform)
        #expect(!listeningShazam.showsAmbientWaveform)
        #expect(listeningShazam.showsAnyWaveform)
        #expect(listeningShazam.action == .stopListening)
        #expect(!listeningShazam.action.isAccent)

        let listeningShortcuts = RecognizeRowModel(
            state: .listening,
            provider: .appleShortcuts,
            inputMode: .systemAudio,
            needsShortcutSetup: false,
            isSplit: false
        )
        #expect(!listeningShortcuts.showsLiveWaveform)
        #expect(listeningShortcuts.showsAmbientWaveform)
        #expect(listeningShortcuts.showsAnyWaveform)
        #expect(listeningShortcuts.subtitle == "Apple Shortcuts · Mic")

        let setupSplit = RecognizeRowModel(
            state: .idle,
            provider: .appleShortcuts,
            inputMode: .systemAudio,
            needsShortcutSetup: true,
            isSplit: true
        )
        #expect(setupSplit.title == "Setup needed")
        #expect(setupSplit.action == .openSettings)

        let shazamError = RecognizeRowModel(
            state: .error(.shazamKitNotAuthorized),
            provider: .shazamKit,
            inputMode: .microphone,
            needsShortcutSetup: false,
            isSplit: false
        )
        #expect(shazamError.title == "ShazamKit unavailable")
        #expect(shazamError.action == .switchToShortcuts)
        #expect(shazamError.actionTitle == "Use Shortcuts")
        #expect(shazamError.secondaryAction == .openSettings)

        let permError = RecognizeRowModel(
            state: .error(.microphonePermissionDenied),
            provider: .shazamKit,
            inputMode: .microphone,
            needsShortcutSetup: false,
            isSplit: false
        )
        #expect(permError.action == .openSystemSettings(.microphone))
        #expect(permError.actionTitle == "Settings")
        #expect(permError.secondaryAction == nil)
    }

    @Test("Switching to Apple Shortcuts clears ShazamKit authorization error")
    func switchToAppleShortcutsClearsError() async throws {
        let shazamMock = MockRecognitionBackend(provider: .shazamKit)
        shazamMock.nextResult = .failure(RecognitionBackendFailure.error(.shazamKitNotAuthorized))
        let shortcutsMock = MockRecognitionBackend(provider: .appleShortcuts)
        let expected = MatchedSong(id: "track-2", title: "Digital Love", artist: "Daft Punk")
        shortcutsMock.nextResult = .success(.matched(expected))

        let engine = SongRecognitionEngine(backends: [
            .shazamKit: shazamMock,
            .appleShortcuts: shortcutsMock
        ])
        engine.setProvider(.shazamKit)
        engine.startListening()
        try await Task.sleep(for: .milliseconds(30))
        #expect(engine.state == .error(.shazamKitNotAuthorized))

        engine.switchToAppleShortcuts(startListeningIfReady: false)
        #expect(engine.provider == .appleShortcuts)
        #expect(engine.state == .idle)

        // Switching with immediate scan starts listening on Apple Shortcuts right away.
        engine.setProvider(.shazamKit)
        engine.startListening()
        try await Task.sleep(for: .milliseconds(30))
        #expect(engine.state == .error(.shazamKitNotAuthorized))

        engine.switchToAppleShortcuts(startListeningIfReady: true)
        #expect(engine.provider == .appleShortcuts)
        try await Task.sleep(for: .milliseconds(30))
        #expect(engine.state == .matched(expected))
    }

    @Test("Setup progress tracks 2 steps without a custom audio permission row")
    func setupProgressTracksTwoSteps() async throws {
        let mock = MockRecognitionBackend(provider: .shazamKit)
        let expected = MatchedSong(id: "track-3", title: "Harder, Better, Faster, Stronger", artist: "Daft Punk")
        mock.nextResult = .success(.matched(expected))

        let engine = SongRecognitionEngine(backends: [.shazamKit: mock])
        #expect(SettingsSetupStatusModel.totalStepCount == 2)
        #expect(SettingsSetupStatusModel.completedStepCount(for: engine) == 0)

        engine.setProvider(.shazamKit)
        #expect(SettingsSetupStatusModel.completedStepCount(for: engine) == 1)

        engine.startListening()
        try await Task.sleep(for: .milliseconds(30))
        #expect(SettingsSetupStatusModel.completedStepCount(for: engine) == 2)
    }
}

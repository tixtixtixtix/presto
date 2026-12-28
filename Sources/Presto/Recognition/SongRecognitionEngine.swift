//
//  SongRecognitionEngine.swift
//  Presto
//

import Combine
import CoreAudio
import DroppyKit
import Foundation

/// Active tab inside Presto's shelf widget.
public enum PrestoWidgetTab: Hashable, Sendable {
    case recognize
    case history
}

/// Active sub-page inside Presto's Settings pane (`nil` shows the 4-area main menu).
public enum PrestoSettingsArea: String, CaseIterable, Identifiable, Hashable, Sendable {
    case setup
    case recognition
    case input
    case shortcuts

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .setup: "Setup"
        case .recognition: "Recognition"
        case .input: "Input"
        case .shortcuts: "Shortcuts"
        }
    }

    public var systemImage: String {
        switch self {
        case .setup: "checklist"
        case .recognition: "waveform"
        case .input: "mic.fill"
        case .shortcuts: "command"
        }
    }
}

/// Main-actor coordinator for song recognition across pluggable `RecognitionBackend`s
/// (Apple Shortcuts, Apple ShazamKit, or future providers), delegating persistence,
/// history, audio devices, shortcut setup, enrichment, and 30 Hz waveform state to
/// focused collaborators.
@MainActor
public final class SongRecognitionEngine: ObservableObject {
    public static let identifySongShortcutID = "identify-song"

    @Published public private(set) var state: RecognitionState = .idle
    @Published public private(set) var inputMode: AudioInputMode = .microphone
    @Published public private(set) var provider: RecognitionProvider = .appleShortcuts
    @Published public private(set) var musicService: MusicService = .appleMusic
    @Published public private(set) var shortcutName: String = RecognitionProvider.defaultShortcutName
    @Published public private(set) var isShortcutInstalled = false
    @Published public private(set) var isCheckingShortcut = false
    @Published public private(set) var hasCheckedShortcut = false
    @Published public private(set) var isInstallingShortcut = false
    @Published public private(set) var shortcutInstallError: String?
    @Published public private(set) var lastMatchedSong: MatchedSong?
    @Published public private(set) var songHistory: [MatchedSong] = []
    @Published public private(set) var selectedWidgetTab: PrestoWidgetTab = .recognize
    @Published public private(set) var copiedFeedback = false
    @Published public private(set) var copiedSongID: String?
    @Published public private(set) var availableMicrophones: [AudioInputDevice] = []
    @Published public private(set) var selectedMicrophoneUID: String?
    @Published public private(set) var selectedMicrophoneName: String?
    @Published public var selectedSettingsArea: PrestoSettingsArea?

    /// Isolated 30 Hz waveform bar state observed only by `LiveAudioWaveformView`.
    public let waveformState = WaveformMeterState()

    /// Called whenever a song is matched while listening.
    var onMatchFound: ((MatchedSong) -> Void)?
    /// Called whenever the engine state changes so the droplet can update surfaces.
    var onStateDidChange: ((RecognitionState) -> Void)?

    /// True when Apple Shortcuts mode is active and the helper shortcut has been
    /// checked and is not yet installed.
    public var needsShortcutSetup: Bool {
        provider == .appleShortcuts && hasCheckedShortcut && !isShortcutInstalled
    }

    /// True when a specific microphone was selected by the user but is not
    /// currently connected (e.g. AirPods in their case).
    public var isSelectedMicrophoneOffline: Bool {
        deviceStore.isSelectedMicrophoneOffline
    }

    private var host: DropletHost?
    private let preferences = PrestoPreferencesStore()
    private let historyStore = SongHistoryStore()
    private let deviceStore = AudioDeviceStore()
    private let shortcutSetup = ShortcutSetupController()
    private let audioCapture: AudioCaptureController
    private let backends: [RecognitionProvider: any RecognitionBackend]
    private let enrichment: SongEnrichmentPipeline

    private var activeSessionToken: UUID?
    private var recognitionTask: Task<Void, Never>?
    private var copiedFeedbackTask: Task<Void, Never>?

    public convenience init() {
        let capture = AudioCaptureController()
        self.init(
            audioCapture: capture,
            backends: [
                .appleShortcuts: ShortcutsRecognitionBackend(),
                .shazamKit: ShazamKitRecognitionBackend(audioCapture: capture)
            ],
            enrichment: .live
        )
    }

    init(
        audioCapture: AudioCaptureController = AudioCaptureController(),
        backends: [RecognitionProvider: any RecognitionBackend],
        enrichment: SongEnrichmentPipeline = .live
    ) {
        self.audioCapture = audioCapture
        self.backends = backends
        self.enrichment = enrichment
        wireCollaborators()
    }

    private func wireCollaborators() {
        deviceStore.onChange = { [weak self] in
            self?.syncDeviceProperties()
        }
        deviceStore.onPersistSelection = { [weak self] uid, name in
            self?.preferences.write(uid, forKey: PrestoPreferencesStore.Key.selectedMicrophoneUID)
            self?.preferences.write(name, forKey: PrestoPreferencesStore.Key.selectedMicrophoneName)
        }
        shortcutSetup.onChange = { [weak self] in
            self?.syncShortcutProperties()
        }
        shortcutSetup.onBecameInstalled = { [weak self] in
            guard let self else { return }
            if case .error(.shortcutSetupRequired) = self.state {
                self.updateState(.idle)
            }
        }
    }

    // MARK: - Lifecycle

    /// Binds the engine to its DroppyKit host and loads persisted preferences.
    public func attach(host: DropletHost) {
        self.host = host
        preferences.attach(host: host) { [weak self] key in
            self?.handlePreferenceChange(forKey: key)
        }
        loadPersistedState()
        deviceStore.startObserving()
    }

    /// Stops all audio capture, cancels running tools and tasks, and releases host references.
    public func detach() {
        deviceStore.stopObserving()
        stopActiveSession()
        shortcutSetup.detach()
        preferences.detach()
        copiedFeedbackTask?.cancel()
        copiedFeedbackTask = nil
        copiedFeedback = false
        copiedSongID = nil
        updateState(.idle)
        host = nil
    }

    /// Snapshot of current waveform bars for `DroppyCompactClock` consumers.
    /// Uses real audio levels in ShazamKit mode and synthetic listening motion
    /// in Apple Shortcuts mode without opening audio capture.
    public func currentWaveformSnapshot(at date: Date = Date()) -> [CGFloat] {
        guard state.isListening else { return AudioLevelMeter.idleLevels }
        switch provider {
        case .shazamKit:
            return audioCapture.snapshotLevels()
        case .appleShortcuts:
            return SyntheticWaveformLevels.levels(at: date.timeIntervalSinceReferenceDate)
        }
    }

    /// Returns the currently bound global shortcut for identifying songs, if any.
    public func currentIdentifySongShortcut() -> DropletKeyboardShortcut? {
        host?.shortcuts.currentShortcut(id: Self.identifySongShortcutID)
    }

    // MARK: - Provider & Shortcut Setup

    /// Selects the recognition backend (`Apple Shortcuts` vs `Apple ShazamKit`).
    public func setProvider(_ newProvider: RecognitionProvider) {
        guard newProvider != provider else { return }
        if state.isListening {
            cancelListening()
        } else if case .error = state {
            updateState(.idle)
        } else if case .noMatch = state {
            updateState(.idle)
        }
        provider = newProvider
        preferences.writeEnum(newProvider, forKey: PrestoPreferencesStore.Key.provider)
        host?.feedback.play(.tick)

        if newProvider == .appleShortcuts {
            refreshShortcutStatus()
        } else {
            shortcutSetup.cancelPendingChecks()
        }
    }

    /// Switches to Apple Shortcuts, clearing any ShazamKit error state and
    /// optionally starting a recognition pass immediately.
    public func switchToAppleShortcuts(startListeningIfReady: Bool = false) {
        if provider != .appleShortcuts {
            setProvider(.appleShortcuts)
        } else if case .error = state {
            updateState(.idle)
        } else if case .noMatch = state {
            updateState(.idle)
        }

        if startListeningIfReady {
            startListening()
        }
    }

    /// Selects the preferred streaming service used when opening matched songs.
    public func setMusicService(_ service: MusicService) {
        guard service != musicService else { return }
        musicService = service
        preferences.writeEnum(service, forKey: PrestoPreferencesStore.Key.musicService)
        host?.feedback.play(.tick)
    }

    /// Returns true when the song can be opened in the currently selected music service.
    public func canOpenSong(_ song: MatchedSong) -> Bool {
        song.launchURL(for: musicService) != nil
    }

    /// Updates the macOS Shortcut name executed in Apple Shortcuts mode.
    public func setShortcutName(_ newName: String) {
        let resolved = newName.trimmedNonEmpty ?? RecognitionProvider.defaultShortcutName
        shortcutName = resolved
        preferences.write(resolved, forKey: PrestoPreferencesStore.Key.shortcutName)
        host?.feedback.play(.tick)
        if provider == .appleShortcuts {
            refreshShortcutStatus()
        }
    }

    public func refreshShortcutStatus() {
        guard provider == .appleShortcuts else { return }
        shortcutSetup.refreshStatus(shortcutName: shortcutName)
    }

    public func refreshShortcutStatusIfNeeded() {
        shortcutSetup.refreshStatusIfNeeded(provider: provider, shortcutName: shortcutName)
    }

    public func installShortcut() {
        shortcutSetup.installShortcut(named: shortcutName, host: host)
    }

    @discardableResult
    public func openShortcutsApp() -> Bool {
        shortcutSetup.openShortcutsApp(provider: provider, expectedName: shortcutName, host: host)
    }

    // MARK: - Input Mode & Microphones

    /// Updates the persisted audio input mode, hot-swapping or restarting capture when active.
    public func setInputMode(_ mode: AudioInputMode, restartIfActive: Bool = false) {
        guard mode != inputMode else { return }
        inputMode = mode
        preferences.writeEnum(mode, forKey: PrestoPreferencesStore.Key.inputMode)
        host?.feedback.play(.tick)

        guard restartIfActive, provider == .shazamKit else { return }
        switch state {
        case .listening:
            applyLiveInputChange(mode: mode)
        case .noMatch, .error:
            startListening()
        case .idle, .matched:
            break
        }
    }

    public func toggleInputMode(restartIfActive: Bool = true) {
        setInputMode(inputMode.toggled, restartIfActive: restartIfActive)
    }

    public func refreshMicrophones() {
        deviceStore.refresh()
    }

    /// Selects a specific microphone by Core Audio UID, or `nil` for System default.
    public func selectMicrophone(uid: String?, name: String? = nil) {
        deviceStore.select(uid: uid, name: name)
        host?.feedback.play(.tick)

        if state.isListening, provider == .shazamKit, inputMode == .microphone {
            applyLiveInputChange(mode: .microphone)
        }
    }

    private func applyLiveInputChange(mode: AudioInputMode) {
        guard let token = activeSessionToken, let backend = backends[provider] else { return }
        let preferredDeviceID = deviceStore.resolvedSelectedDeviceID()
        let host = self.host
        Task { @MainActor [weak self] in
            let handledInPlace = await backend.hotSwapInput(
                mode: mode,
                preferredDeviceID: preferredDeviceID,
                host: host,
                onWaveformLevels: { [weak self] levels in
                    guard let self, self.activeSessionToken == token, self.state.isListening else { return }
                    self.waveformState.update(levels)
                }
            )
            guard let self, !handledInPlace, self.activeSessionToken == token, self.state.isListening else { return }
            self.startListening()
        }
    }

    // MARK: - Recognition Lifecycle

    /// Starts song recognition using the selected `RecognitionBackend`.
    public func startListening() {
        stopActiveSession()
        copiedFeedback = false

        let token = UUID()
        activeSessionToken = token
        audioCapture.resetMeter()
        waveformState.reset()
        updateState(.listening)
        host?.feedback.play(.tick)
        let sourceDescription = provider == .appleShortcuts ? "Microphone" : inputMode.title
        host?.log.info("Started listening via \(provider.title) (\(sourceDescription))")

        guard let backend = backends[provider] else {
            finishSession(state: .error(.catalogFailed("Recognition backend unavailable.")), feedback: .failure, token: token)
            return
        }

        let context = RecognitionRunContext(
            inputMode: inputMode,
            shortcutName: shortcutName,
            preferredMicrophoneDeviceID: provider == .shazamKit ? deviceStore.resolvedSelectedDeviceID() : nil,
            isShortcutKnownInstalled: shortcutSetup.isShortcutInstalled,
            host: host,
            enrichment: enrichment,
            onShortcutStatusVerified: { [weak self] installed in
                self?.shortcutSetup.markVerified(installed: installed)
            }
        )

        recognitionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let outcome = try await backend.recognize(context: context) { [weak self] levels in
                    guard let self, self.activeSessionToken == token, self.state.isListening else { return }
                    self.waveformState.update(levels)
                }
                guard self.activeSessionToken == token, self.state.isListening else { return }

                switch outcome {
                case .matched(let song):
                    self.handleMatchedSong(song, token: token)
                case .noMatch:
                    self.host?.log.info("No match found")
                    self.finishSession(state: .noMatch, feedback: .failure, token: token)
                }
            } catch RecognitionBackendFailure.cancelled, is CancellationError {
                return
            } catch RecognitionBackendFailure.error(let error) {
                guard self.activeSessionToken == token, self.state.isListening else { return }
                self.host?.log.error("Recognition error: \(error.title) — \(error.message)")
                self.finishSession(state: .error(error), feedback: .failure, token: token)
            } catch {
                guard self.activeSessionToken == token, self.state.isListening else { return }
                let wrapped = RecognitionError.catalogFailed(error.localizedDescription)
                self.host?.log.error("Recognition error: \(wrapped.title) — \(wrapped.message)")
                self.finishSession(state: .error(wrapped), feedback: .failure, token: token)
            }
        }
    }

    /// Cancels active recognition and returns to the idle state.
    public func cancelListening() {
        finishSession(state: .idle, feedback: nil, token: nil)
        host?.log.info("Canceled song recognition")
    }

    /// Resets transient match or error state back to idle.
    public func resetToIdle() {
        finishSession(state: .idle, feedback: nil, token: nil)
    }

    // MARK: - Track Actions & Permissions

    /// Opens the matched track in the selected music service (`Apple Music`,
    /// `Spotify`, or `YouTube Music`).
    public func openSong(_ song: MatchedSong? = nil) {
        guard let target = song ?? state.matchedSong ?? lastMatchedSong,
              let url = target.launchURL(for: musicService) else {
            return
        }
        openTrackURL(url)
    }

    /// Copies `"Title - Artist"` to the pasteboard through DroppyKit's workspace service.
    @discardableResult
    public func copySong(_ song: MatchedSong? = nil) -> Bool {
        guard let target = song ?? state.matchedSong ?? lastMatchedSong else { return false }
        let copied = host?.workspace.copyToPasteboard(target.copyString) ?? false
        guard copied else { return false }
        host?.feedback.play(.tick)
        triggerCopiedFeedback(for: target.id)
        return true
    }

    public func isCopied(_ song: MatchedSong) -> Bool {
        copiedFeedback && copiedSongID == song.id
    }

    /// Clears all saved song recognition history.
    public func clearHistory() {
        historyStore.clear()
        syncHistoryProperties()
        preferences.write([MatchedSong](), forKey: PrestoPreferencesStore.Key.songHistory)
        preferences.write(nil as MatchedSong?, forKey: PrestoPreferencesStore.Key.lastMatchedSong)
        host?.feedback.play(.tick)
    }

    public func selectWidgetTab(_ tab: PrestoWidgetTab) {
        guard tab != selectedWidgetTab else { return }
        selectedWidgetTab = tab
        host?.feedback.play(.tick)
    }

    public func openSystemSettings(for permission: DropletPermission) {
        host?.permissions.openSystemSettings(for: permission)
    }

    // MARK: - Internal Session & State Synchronization

    private func handleMatchedSong(_ song: MatchedSong, token: UUID) {
        guard activeSessionToken == token, state.isListening else { return }
        stopActiveSession()

        historyStore.record(song)
        syncHistoryProperties()
        preferences.write(song, forKey: PrestoPreferencesStore.Key.lastMatchedSong)
        preferences.write(historyStore.items, forKey: PrestoPreferencesStore.Key.songHistory)
        host?.feedback.play(.success)
        host?.log.info("Matched track: \(song.copyString)")

        updateState(.matched(song))
        onMatchFound?(song)
    }

    private func finishSession(state newState: RecognitionState, feedback: DropletFeedbackCue?, token: UUID?) {
        if let token, activeSessionToken != token { return }
        stopActiveSession()
        audioCapture.resetMeter()
        waveformState.reset()
        if let feedback {
            host?.feedback.play(feedback)
        }
        updateState(newState)
    }

    private func stopActiveSession() {
        activeSessionToken = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        for backend in backends.values {
            backend.stop()
        }
        audioCapture.stop()
    }

    private func updateState(_ newState: RecognitionState) {
        guard state != newState else { return }
        state = newState
        onStateDidChange?(newState)
    }

    private func openTrackURL(_ rawURL: URL) {
        host?.feedback.play(.tick)
        _ = host?.workspace.open(rawURL.normalizedMusicWebURL)
    }

    private func triggerCopiedFeedback(for songID: String) {
        copiedFeedbackTask?.cancel()
        copiedFeedback = true
        copiedSongID = songID
        copiedFeedbackTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(1.8))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.copiedFeedback = false
            self?.copiedSongID = nil
        }
    }

    // MARK: - Preference Sync & Collaborator Mirrors

    private func loadPersistedState() {
        inputMode = preferences.readEnum(PrestoPreferencesStore.Key.inputMode, default: .microphone)
        provider = preferences.readEnum(PrestoPreferencesStore.Key.provider, default: .appleShortcuts)
        musicService = preferences.readEnum(PrestoPreferencesStore.Key.musicService, default: .appleMusic)
        shortcutName = preferences.readTrimmedString(PrestoPreferencesStore.Key.shortcutName)
            ?? RecognitionProvider.defaultShortcutName

        deviceStore.restore(
            uid: preferences.readTrimmedString(PrestoPreferencesStore.Key.selectedMicrophoneUID),
            name: preferences.readTrimmedString(PrestoPreferencesStore.Key.selectedMicrophoneName)
        )
        syncDeviceProperties()

        let migrated = historyStore.restore(
            lastMatched: preferences.readValue(PrestoPreferencesStore.Key.lastMatchedSong, as: MatchedSong.self),
            history: preferences.readValue(PrestoPreferencesStore.Key.songHistory, as: [MatchedSong].self)
        )
        syncHistoryProperties()
        if migrated {
            preferences.write(historyStore.items, forKey: PrestoPreferencesStore.Key.songHistory)
        }
    }

    private func handlePreferenceChange(forKey key: String) {
        switch key {
        case PrestoPreferencesStore.Key.inputMode:
            let updated = preferences.readEnum(key, default: inputMode)
            if updated != inputMode { inputMode = updated }
        case PrestoPreferencesStore.Key.provider:
            let updated = preferences.readEnum(key, default: provider)
            if updated != provider {
                if state.isListening {
                    cancelListening()
                } else if case .error = state {
                    updateState(.idle)
                } else if case .noMatch = state {
                    updateState(.idle)
                }
                provider = updated
                if updated == .appleShortcuts {
                    refreshShortcutStatus()
                } else {
                    shortcutSetup.cancelPendingChecks()
                }
            }
        case PrestoPreferencesStore.Key.musicService:
            let updated = preferences.readEnum(key, default: musicService)
            if updated != musicService { musicService = updated }
        case PrestoPreferencesStore.Key.shortcutName:
            if let saved = preferences.readTrimmedString(key), saved != shortcutName {
                shortcutName = saved
                if provider == .appleShortcuts {
                    refreshShortcutStatus()
                }
            }
        case PrestoPreferencesStore.Key.selectedMicrophoneUID, PrestoPreferencesStore.Key.selectedMicrophoneName:
            deviceStore.syncFromPreferences(
                uid: preferences.readTrimmedString(PrestoPreferencesStore.Key.selectedMicrophoneUID),
                name: preferences.readTrimmedString(PrestoPreferencesStore.Key.selectedMicrophoneName)
            )
        default:
            break
        }
    }

    private func syncDeviceProperties() {
        if availableMicrophones != deviceStore.availableMicrophones {
            availableMicrophones = deviceStore.availableMicrophones
        }
        if selectedMicrophoneUID != deviceStore.selectedMicrophoneUID {
            selectedMicrophoneUID = deviceStore.selectedMicrophoneUID
        }
        if selectedMicrophoneName != deviceStore.selectedMicrophoneName {
            selectedMicrophoneName = deviceStore.selectedMicrophoneName
        }
    }

    private func syncShortcutProperties() {
        if isShortcutInstalled != shortcutSetup.isShortcutInstalled {
            isShortcutInstalled = shortcutSetup.isShortcutInstalled
        }
        if isCheckingShortcut != shortcutSetup.isCheckingShortcut {
            isCheckingShortcut = shortcutSetup.isCheckingShortcut
        }
        if hasCheckedShortcut != shortcutSetup.hasCheckedShortcut {
            hasCheckedShortcut = shortcutSetup.hasCheckedShortcut
        }
        if isInstallingShortcut != shortcutSetup.isInstallingShortcut {
            isInstallingShortcut = shortcutSetup.isInstallingShortcut
        }
        if shortcutInstallError != shortcutSetup.shortcutInstallError {
            shortcutInstallError = shortcutSetup.shortcutInstallError
        }
    }

    private func syncHistoryProperties() {
        if lastMatchedSong != historyStore.lastMatchedSong {
            lastMatchedSong = historyStore.lastMatchedSong
        }
        if songHistory != historyStore.items {
            songHistory = historyStore.items
        }
    }
}

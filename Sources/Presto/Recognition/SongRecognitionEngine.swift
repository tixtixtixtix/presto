//
//  SongRecognitionEngine.swift
//  Presto
//
//

@preconcurrency import AVFoundation
import Combine
import CoreAudio
@_weakLinked import DroppyKit
import Foundation
@preconcurrency import ShazamKit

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

/// Main-actor coordinator for song recognition across Apple Shortcuts (free,
/// zero-API-key) and native ShazamKit, plus audio metering, permissions,
/// preferences synchronization, and interactive setup status.
@MainActor
public final class SongRecognitionEngine: ObservableObject {
    public static let identifySongShortcutID = "identify-song"

    private enum PreferenceKey {
        static let inputMode = AudioInputMode.preferenceKey
        static let provider = RecognitionProvider.preferenceKey
        static let musicService = MusicService.preferenceKey
        static let shortcutName = RecognitionProvider.shortcutNamePreferenceKey
        static let selectedMicrophoneUID = AudioInputDevice.preferenceKey
        static let selectedMicrophoneName = AudioInputDevice.preferenceNameKey
        static let lastMatchedSong = "lastMatchedSong"
        static let songHistory = "songHistory"
    }

    private static let listeningTimeout: Duration = .seconds(18)
    private static let shortcutsTimeout: Duration = .seconds(25)
    private static let maxNoMatchAttempts = 3
    private static let maxHistoryCount = 40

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
    @Published public private(set) var waveformLevels: [CGFloat] = AudioLevelMeter.idleLevels
    @Published public private(set) var lastMatchedSong: MatchedSong?
    @Published public private(set) var songHistory: [MatchedSong] = []
    @Published public private(set) var selectedWidgetTab: PrestoWidgetTab = .recognize
    @Published public private(set) var copiedFeedback = false
    @Published public private(set) var copiedSongID: String?
    @Published public private(set) var availableMicrophones: [AudioInputDevice] = []
    @Published public private(set) var selectedMicrophoneUID: String?
    @Published public private(set) var selectedMicrophoneName: String?
    @Published public var selectedSettingsArea: PrestoSettingsArea?

    /// Called whenever a song is matched while listening.
    var onMatchFound: ((MatchedSong) -> Void)?
    /// Called whenever the engine state changes so the droplet can update surfaces.
    var onStateDidChange: ((RecognitionState) -> Void)?

    /// True when Apple Shortcuts mode is active and the helper shortcut has been
    /// checked and is not yet installed.
    public var needsShortcutSetup: Bool {
        provider == .appleShortcuts && hasCheckedShortcut && !isShortcutInstalled
    }

    /// Currently active hardware microphone resolved from `selectedMicrophoneUID`
    /// (falling back to macOS's system default input when unset or disconnected).
    public var resolvedMicrophoneDevice: AudioInputDevice? {
        if let uid = selectedMicrophoneUID,
           let matched = availableMicrophones.first(where: { $0.uid == uid }) {
            return matched
        }
        return availableMicrophones.first(where: { $0.isDefault }) ?? availableMicrophones.first
    }

    /// True when a specific microphone was selected by the user but is not
    /// currently connected (e.g. AirPods in their case).
    public var isSelectedMicrophoneOffline: Bool {
        guard let uid = selectedMicrophoneUID, !uid.isEmpty else { return false }
        return !availableMicrophones.contains(where: { $0.uid == uid })
    }

    private var host: DropletHost?
    private let levelMeter = AudioLevelMeter()
    private let deviceManager = AudioInputDeviceManager()
    private let microphoneCapturer = MicrophoneAudioCapturer()
    private let systemAudioCapturer = SystemAudioCapturer()
    private var shazamSession: SHSession?
    private var shazamDelegate: ShazamDelegateBridge?

    private var activeSessionToken: UUID?
    private var startTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var waveformFallbackTask: Task<Void, Never>?
    private var shortcutCheckTask: Task<Void, Never>?
    private var shortcutInstallTask: Task<Void, Never>?
    private var shortcutInstallWatchTask: Task<Void, Never>?
    private var microphoneRefreshTask: Task<Void, Never>?
    private var copiedFeedbackTask: Task<Void, Never>?
    private var youtubeEnrichmentTask: Task<Void, Never>?
    private var openSongTask: Task<Void, Never>?
    private var preferencesCancellable: AnyCancellable?
    private var noMatchAttemptCount = 0

    public init() {}

    /// Binds the engine to its DroppyKit host and loads persisted preferences.
    public func attach(host: DropletHost) {
        self.host = host
        loadPersistedState(from: host)
        refreshMicrophones()

        deviceManager.startObserving { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshMicrophones()
            }
        }

        preferencesCancellable?.cancel()
        preferencesCancellable = host.preferences.didChange.sink { [weak self] key in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch key {
                case PreferenceKey.inputMode:
                    self.syncInputModeFromPreferences()
                case PreferenceKey.provider:
                    self.syncProviderFromPreferences()
                case PreferenceKey.musicService:
                    self.syncMusicServiceFromPreferences()
                case PreferenceKey.shortcutName:
                    self.syncShortcutNameFromPreferences()
                case PreferenceKey.selectedMicrophoneUID:
                    self.syncSelectedMicrophoneFromPreferences()
                default:
                    break
                }
            }
        }
    }

    /// Stops all audio capture, cancels running tools and tasks, and releases host references.
    public func detach() {
        deviceManager.stopObserving()
        stopCaptureAndTasks()
        shortcutCheckTask?.cancel()
        shortcutCheckTask = nil
        shortcutInstallTask?.cancel()
        shortcutInstallTask = nil
        shortcutInstallWatchTask?.cancel()
        shortcutInstallWatchTask = nil
        isInstallingShortcut = false
        shortcutInstallError = nil
        ShortcutsRecognitionBridge.cleanupInstallerArtifacts()
        microphoneRefreshTask?.cancel()
        microphoneRefreshTask = nil
        preferencesCancellable?.cancel()
        preferencesCancellable = nil
        copiedFeedbackTask?.cancel()
        copiedFeedbackTask = nil
        youtubeEnrichmentTask?.cancel()
        youtubeEnrichmentTask = nil
        openSongTask?.cancel()
        openSongTask = nil
        copiedFeedback = false
        copiedSongID = nil
        updateState(.idle)
        host = nil
    }

    /// Snapshot of current live waveform bars for `DroppyCompactClock` consumers.
    public func currentWaveformSnapshot() -> [CGFloat] {
        state.isListening ? levelMeter.snapshotLevels() : AudioLevelMeter.idleLevels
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
        }
        provider = newProvider
        host?.preferences.setValue(newProvider.rawValue, forKey: PreferenceKey.provider)
        host?.feedback.play(.tick)

        if newProvider == .appleShortcuts {
            refreshShortcutStatus()
        }
    }

    /// Selects the preferred streaming service used when opening matched songs.
    public func setMusicService(_ service: MusicService) {
        guard service != musicService else { return }
        musicService = service
        host?.preferences.setValue(service.rawValue, forKey: PreferenceKey.musicService)
        host?.feedback.play(.tick)
    }

    /// Returns true when the song can be opened in the currently selected music service.
    public func canOpenSong(_ song: MatchedSong) -> Bool {
        song.launchURL(for: musicService) != nil
    }

    /// Updates the macOS Shortcut name executed in Apple Shortcuts mode.
    /// Always saves and re-checks shortcut availability even when unchanged.
    public func setShortcutName(_ newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? RecognitionProvider.defaultShortcutName : trimmed
        shortcutName = resolved
        host?.preferences.setValue(resolved, forKey: PreferenceKey.shortcutName)
        host?.feedback.play(.tick)
        refreshShortcutStatus()
    }

    /// Checks whether the configured Shortcut exists in Apple's Shortcuts library.
    public func refreshShortcutStatus() {
        let nameToCheck = shortcutName
        shortcutCheckTask?.cancel()
        isCheckingShortcut = true

        shortcutCheckTask = Task { @MainActor [weak self] in
            let installed = await ShortcutsRecognitionBridge.isShortcutInstalled(named: nameToCheck)
            guard let self, !Task.isCancelled else { return }
            self.isShortcutInstalled = installed
            self.hasCheckedShortcut = true
            self.isCheckingShortcut = false

            if installed {
                self.shortcutInstallError = nil
                if case .error(.shortcutSetupRequired) = self.state {
                    self.updateState(.idle)
                }
            }
        }
    }

    /// Lazily checks shortcut availability once when a visible surface appears.
    public func refreshShortcutStatusIfNeeded() {
        guard provider == .appleShortcuts, !hasCheckedShortcut, !isCheckingShortcut else { return }
        refreshShortcutStatus()
    }

    /// Generates and signs the Presto Recognize `.shortcut` file and opens it in
    /// Apple Shortcuts so the user can add it with one click, watching for install
    /// completion so Setup updates automatically.
    public func installShortcut() {
        guard !isInstallingShortcut else { return }

        let targetName = shortcutName
        shortcutInstallTask?.cancel()
        isInstallingShortcut = true
        shortcutInstallError = nil
        host?.feedback.play(.tick)

        shortcutInstallTask = Task { @MainActor [weak self] in
            do {
                let signedURL = try await ShortcutsRecognitionBridge.buildSignedShortcutFile(named: targetName)
                guard let self, !Task.isCancelled else { return }

                let opened = self.host?.workspace.open(signedURL) ?? false
                self.isInstallingShortcut = false

                if opened {
                    self.host?.log.info("Opened signed shortcut installer for \"\(targetName)\"")
                    self.startWatchingForShortcutInstall()
                } else {
                    self.shortcutInstallError = "Could not open Apple Shortcuts to add \"\(targetName)\"."
                    self.host?.feedback.play(.failure)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.isInstallingShortcut = false
                self.shortcutInstallError = "Couldn't sign the shortcut automatically — add it in Apple Shortcuts below."
                self.host?.log.error("Shortcut auto-install failed: \(error.localizedDescription)")
                self.host?.feedback.play(.failure)
                _ = self.openShortcutsApp()
            }
        }
    }

    /// Opens Apple's Shortcuts app through DroppyKit's workspace service and watches
    /// briefly for the configured shortcut to appear so the setup status updates live.
    @discardableResult
    public func openShortcutsApp() -> Bool {
        let shortcutsApp = URL(fileURLWithPath: "/System/Applications/Shortcuts.app")
        let opened = host?.workspace.open(shortcutsApp) ?? false
        host?.feedback.play(opened ? .tick : .failure)
        if opened, provider == .appleShortcuts, !isShortcutInstalled {
            startWatchingForShortcutInstall()
        }
        return opened
    }

    // MARK: - Input Mode

    /// Updates the persisted audio input mode. When `restartIfActive` is true:
    /// - In ShazamKit mode, restarts active capture immediately with the new source.
    /// - In Apple Shortcuts mode, live-swaps the notch waveform's audio meter source
    ///   without interrupting an in-flight recognition run.
    public func setInputMode(_ mode: AudioInputMode, restartIfActive: Bool = false) {
        guard mode != inputMode else { return }
        inputMode = mode
        persistInputMode(mode)
        host?.feedback.play(.tick)

        guard restartIfActive else { return }
        switch state {
        case .listening:
            switch provider {
            case .shazamKit:
                startListening()
            case .appleShortcuts:
                if let token = activeSessionToken {
                    Task { @MainActor [weak self] in
                        await self?.startWaveformMeterOnly(mode: mode, token: token)
                    }
                }
            }
        case .noMatch, .error:
            startListening()
        case .idle, .matched:
            break
        }
    }

    /// Swaps between Microphone and System Audio, restarting capture immediately
    /// when invoked from an active or error notch pill.
    public func toggleInputMode(restartIfActive: Bool = true) {
        setInputMode(inputMode.toggled, restartIfActive: restartIfActive)
    }

    /// Re-enumerates connected macOS audio input devices (built-in mic, AirPods,
    /// USB microphones, Continuity iPhone mics, etc.) off the main actor.
    public func refreshMicrophones() {
        microphoneRefreshTask?.cancel()
        let manager = deviceManager
        microphoneRefreshTask = Task { @MainActor [weak self] in
            let updated = await manager.fetchAvailableInputDevices()
            guard let self, !Task.isCancelled else { return }
            if updated != self.availableMicrophones {
                self.availableMicrophones = updated
            }
            if let uid = self.selectedMicrophoneUID,
               let matched = updated.first(where: { $0.uid == uid }),
               self.selectedMicrophoneName != matched.name {
                self.selectedMicrophoneName = matched.name
                self.host?.preferences.setValue(matched.name, forKey: PreferenceKey.selectedMicrophoneName)
            }
        }
    }

    /// Selects a specific microphone by Core Audio UID, or `nil` for System default.
    public func selectMicrophone(uid: String?, name: String? = nil) {
        let normalizedUID = uid?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedUID = (normalizedUID?.isEmpty == false) ? normalizedUID : nil
        let resolvedName: String?
        if let resolvedUID {
            resolvedName = name
                ?? availableMicrophones.first(where: { $0.uid == resolvedUID })?.name
                ?? selectedMicrophoneName
        } else {
            resolvedName = nil
        }

        selectedMicrophoneUID = resolvedUID
        selectedMicrophoneName = resolvedName

        host?.preferences.setValue(resolvedUID, forKey: PreferenceKey.selectedMicrophoneUID)
        host?.preferences.setValue(resolvedName, forKey: PreferenceKey.selectedMicrophoneName)
        host?.feedback.play(.tick)

        if state.isListening, inputMode == .microphone {
            switch provider {
            case .shazamKit:
                startListening()
            case .appleShortcuts:
                if let token = activeSessionToken {
                    Task { @MainActor [weak self] in
                        await self?.startWaveformMeterOnly(mode: .microphone, token: token)
                    }
                }
            }
        }
    }

    // MARK: - Recognition Lifecycle

    /// Starts song recognition using the selected recognition service.
    public func startListening() {
        stopCaptureAndTasks()
        copiedFeedback = false
        noMatchAttemptCount = 0

        let token = UUID()
        activeSessionToken = token
        levelMeter.reset()
        waveformLevels = AudioLevelMeter.idleLevels
        updateState(.listening)
        host?.feedback.play(.tick)
        host?.log.info("Started listening via \(provider.title) (\(inputMode.title))")

        let chosenMode = inputMode
        let chosenProvider = provider
        let chosenShortcut = shortcutName

        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            switch chosenProvider {
            case .appleShortcuts:
                await self.beginShortcutsRecognition(
                    shortcutName: chosenShortcut,
                    waveformMode: chosenMode,
                    token: token
                )
            case .shazamKit:
                await self.beginShazamKitCapture(mode: chosenMode, token: token)
            }
        }
    }

    /// Cancels active recognition and returns to the idle state.
    public func cancelListening() {
        stopCaptureAndTasks()
        levelMeter.reset()
        waveformLevels = AudioLevelMeter.idleLevels
        updateState(.idle)
        host?.log.info("Canceled song recognition")
    }

    /// Resets transient match or error state back to idle.
    public func resetToIdle() {
        stopCaptureAndTasks()
        levelMeter.reset()
        waveformLevels = AudioLevelMeter.idleLevels
        updateState(.idle)
    }

    // MARK: - Actions

    /// Opens the matched track in the selected music service (`Apple Music`,
    /// `Spotify`, or `YouTube Music`).
    public func openSong(_ song: MatchedSong? = nil) {
        guard let initialTarget = song ?? state.matchedSong ?? lastMatchedSong else { return }
        let target = latestCachedSong(matching: initialTarget)
        let selectedService = musicService

        if let direct = target.directURL(for: selectedService) {
            openTrackURL(direct)
            return
        }

        if selectedService == .youtubeMusic, host?.isGranted(.networkClient) ?? false {
            host?.feedback.play(.tick)
            openSongTask?.cancel()
            openSongTask = Task { @MainActor [weak self] in
                let enriched = await YouTubeMusicLookup.enrich(target)
                guard let self, !Task.isCancelled else { return }
                if enriched != target {
                    self.updateCachedSong(enriched)
                }
                if let launchURL = enriched.launchURL(for: selectedService) {
                    _ = self.host?.workspace.open(self.normalizedLaunchURL(launchURL))
                }
            }
            return
        }

        guard let fallback = target.launchURL(for: selectedService) else { return }
        openTrackURL(fallback)
    }

    private func openTrackURL(_ rawURL: URL) {
        host?.feedback.play(.tick)
        _ = host?.workspace.open(normalizedLaunchURL(rawURL))
    }

    private func normalizedLaunchURL(_ rawURL: URL) -> URL {
        if rawURL.scheme?.lowercased() == "music",
           var components = URLComponents(url: rawURL, resolvingAgainstBaseURL: false) {
            components.scheme = "https"
            return components.url ?? rawURL
        }
        return rawURL
    }

    private func latestCachedSong(matching song: MatchedSong) -> MatchedSong {
        if let current = state.matchedSong, current.id == song.id, current.youtubeMusicURL != nil {
            return current
        }
        if let last = lastMatchedSong, last.id == song.id, last.youtubeMusicURL != nil {
            return last
        }
        if let saved = songHistory.first(where: { $0.id == song.id && $0.youtubeMusicURL != nil }) {
            return saved
        }
        return song
    }

    private func updateCachedSong(_ updated: MatchedSong) {
        if case .matched(let current) = state, current.id == updated.id {
            state = .matched(updated)
        }
        if lastMatchedSong?.id == updated.id {
            lastMatchedSong = updated
            host?.preferences.setValue(updated, forKey: PreferenceKey.lastMatchedSong)
        }
        if let index = songHistory.firstIndex(where: { $0.id == updated.id }) {
            songHistory[index] = updated
            host?.preferences.setValue(songHistory, forKey: PreferenceKey.songHistory)
        }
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

    /// Returns true while the recent copy confirmation applies to a specific history track.
    public func isCopied(_ song: MatchedSong) -> Bool {
        copiedFeedback && copiedSongID == song.id
    }

    /// Clears all saved song recognition history.
    public func clearHistory() {
        songHistory.removeAll()
        lastMatchedSong = nil
        host?.preferences.setValue([MatchedSong](), forKey: PreferenceKey.songHistory)
        host?.preferences.setValue(nil as MatchedSong?, forKey: PreferenceKey.lastMatchedSong)
        host?.feedback.play(.tick)
    }

    /// Switches the active shelf widget tab (`Recognize` vs `History`).
    public func selectWidgetTab(_ tab: PrestoWidgetTab) {
        guard tab != selectedWidgetTab else { return }
        selectedWidgetTab = tab
        host?.feedback.play(.tick)
    }

    /// Checks the current macOS permission status for a given audio input mode.
    public func permissionStatus(for mode: AudioInputMode) -> DropletPermissionStatus {
        guard let host else { return .notDetermined }
        switch mode {
        case .microphone:
            return host.permissions.status(for: .microphone)
        case .systemAudio:
            return host.permissions.status(for: .screenCapture)
        }
    }

    /// Requests system permission via DroppyKit's permission service.
    public func requestPermission(for mode: AudioInputMode) async -> DropletPermissionStatus {
        guard let host else { return .unavailable }
        switch mode {
        case .microphone:
            return await host.permissions.request(.microphone)
        case .systemAudio:
            return await host.permissions.request(.screenCapture)
        }
    }

    /// Opens the relevant macOS System Settings privacy pane.
    public func openSystemSettings(for permission: DropletPermission) {
        host?.permissions.openSystemSettings(for: permission)
    }

    // MARK: - Apple Shortcuts Recognition (Free, No API Key)

    private func beginShortcutsRecognition(
        shortcutName: String,
        waveformMode: AudioInputMode,
        token: UUID
    ) async {
        guard activeSessionToken == token else { return }

        // Always verify installation right before running so a newly added
        // Shortcut works immediately without requiring a manual refresh.
        if !isShortcutInstalled {
            let installed = await ShortcutsRecognitionBridge.isShortcutInstalled(named: shortcutName)
            guard activeSessionToken == token else { return }
            isShortcutInstalled = installed
            hasCheckedShortcut = true
            if !installed {
                finishWithError(.shortcutSetupRequired(shortcutName), token: token)
                return
            }
        }

        // Start best-effort local audio capture purely for the live notch waveform.
        // Never block recognition if Droppy itself doesn't have mic/screen permission.
        await startWaveformMeterOnly(mode: waveformMode, token: token)
        guard activeSessionToken == token else { return }

        do {
            let result = try await ShortcutsRecognitionBridge.recognize(
                shortcutName: shortcutName,
                timeout: Self.shortcutsTimeout
            )
            guard activeSessionToken == token, state.isListening else { return }

            switch result {
            case .noMatch(let stdoutBytes):
                host?.log.info("Shortcuts returned no match (stdout: \(stdoutBytes) bytes)")
                finishWithNoMatch(token: token)
            case .matched(let rawSong):
                let enrichedSong: MatchedSong
                if host?.isGranted(.networkClient) ?? true {
                    enrichedSong = await ITunesMetadataLookup.enrich(rawSong)
                } else {
                    enrichedSong = rawSong
                }
                guard activeSessionToken == token, state.isListening else { return }
                handleMatchedSong(enrichedSong, token: token)
            }
        } catch let error as ShortcutsRecognitionBridge.BridgeError {
            guard activeSessionToken == token, state.isListening else { return }
            switch error {
            case .shortcutNotInstalled(let name):
                isShortcutInstalled = false
                hasCheckedShortcut = true
                finishWithError(.shortcutSetupRequired(name), token: token)
            case .cancelled:
                break
            case .timedOut:
                finishWithNoMatch(token: token)
            case .shortcutsCLIUnavailable, .executionFailed:
                finishWithError(.catalogFailed(error.localizedDescription), token: token)
            }
        } catch {
            guard activeSessionToken == token, state.isListening else { return }
            finishWithError(.catalogFailed(error.localizedDescription), token: token)
        }
    }

    private func startWaveformMeterOnly(mode: AudioInputMode, token: UUID) async {
        microphoneCapturer.stop()
        systemAudioCapturer.stop()
        waveformFallbackTask?.cancel()
        waveformFallbackTask = nil

        let meter = levelMeter
        let meterHandler: @Sendable (AVAudioPCMBuffer, AVAudioTime?) -> Void = { [weak self] buffer, _ in
            if let levels = meter.process(buffer: buffer) {
                Task { @MainActor [weak self] in
                    guard let self, self.activeSessionToken == token, self.state.isListening else { return }
                    self.waveformLevels = levels
                }
            }
        }

        var startedLiveMeter = false
        switch mode {
        case .microphone:
            let canCaptureMic = host.map {
                $0.isGranted(.microphone) && $0.permissions.status(for: .microphone) == .granted
            } ?? true
            if canCaptureMic {
                do {
                    try startSelectedMicrophoneCapture(onBuffer: meterHandler)
                    startedLiveMeter = true
                } catch {
                    microphoneCapturer.stop()
                }
            }
        case .systemAudio:
            let canCaptureSystem = host?.isGranted(.screenCapture) ?? true
            if canCaptureSystem {
                do {
                    try await systemAudioCapturer.start(onBuffer: meterHandler)
                    startedLiveMeter = true
                } catch {
                    systemAudioCapturer.stop()
                }
            }
        }

        guard activeSessionToken == token, state.isListening else {
            microphoneCapturer.stop()
            systemAudioCapturer.stop()
            return
        }

        if !startedLiveMeter {
            startBreathingWaveformFallback(token: token)
        }
    }

    private func startBreathingWaveformFallback(token: UUID) {
        waveformFallbackTask?.cancel()
        // When no local audio tap is permitted, keep all bars flat and uniform
        // rather than inventing an artificial center peak.
        waveformLevels = AudioLevelMeter.idleLevels
    }

    // MARK: - Native ShazamKit Streaming Capture

    private func beginShazamKitCapture(mode: AudioInputMode, token: UUID) async {
        guard activeSessionToken == token else { return }

        if let host {
            switch mode {
            case .microphone:
                if !host.isGranted(.microphone) {
                    finishWithError(.microphonePermissionDenied, token: token)
                    return
                }
                let status = await resolvePermission(.microphone, host: host)
                guard activeSessionToken == token else { return }
                switch status {
                case .granted:
                    break
                case .denied, .notDetermined:
                    finishWithError(.microphonePermissionDenied, token: token)
                    return
                case .unavailable:
                    finishWithError(.microphoneUnavailable, token: token)
                    return
                @unknown default:
                    finishWithError(.microphoneUnavailable, token: token)
                    return
                }

            case .systemAudio:
                if !host.isGranted(.screenCapture) {
                    finishWithError(.systemAudioPermissionDenied, token: token)
                    return
                }
                if #unavailable(macOS 14.2) {
                    let status = await resolvePermission(.screenCapture, host: host)
                    guard activeSessionToken == token else { return }
                    if status != .granted {
                        finishWithError(.systemAudioPermissionDenied, token: token)
                        return
                    }
                }
            }
        }

        let session = SHSession()
        let bridge = ShazamDelegateBridge(
            onMatch: { [weak self] item in
                Task { @MainActor [weak self] in
                    self?.handleMatchedSong(MatchedSong(item: item), token: token)
                }
            },
            onNoMatch: { [weak self] error in
                Task { @MainActor [weak self] in
                    self?.handleShazamNoMatch(error: error, token: token)
                }
            }
        )
        session.delegate = bridge
        shazamSession = session
        shazamDelegate = bridge

        let meter = levelMeter
        let sessionBox = SendableSessionBox(session)
        let bufferHandler: @Sendable (AVAudioPCMBuffer, AVAudioTime?) -> Void = { [weak self] buffer, time in
            sessionBox.matchStreamingBuffer(buffer, at: time)
            if let levels = meter.process(buffer: buffer) {
                Task { @MainActor [weak self] in
                    guard let self, self.activeSessionToken == token, self.state.isListening else { return }
                    self.waveformLevels = levels
                }
            }
        }

        do {
            switch mode {
            case .microphone:
                try startSelectedMicrophoneCapture(onBuffer: bufferHandler)
            case .systemAudio:
                try await systemAudioCapturer.start(onBuffer: bufferHandler)
            }
        } catch let error as SystemAudioCapturer.CaptureError {
            guard activeSessionToken == token else { return }
            switch error {
            case .permissionDenied:
                finishWithError(.systemAudioPermissionDenied, token: token)
            case .noDisplayAvailable, .invalidAudioFormat, .coreAudioFailed:
                finishWithError(.systemAudioUnavailable, token: token)
            }
            return
        } catch let error as MicrophoneAudioCapturer.CaptureError {
            guard activeSessionToken == token else { return }
            switch error {
            case .invalidInputFormat, .converterUnavailable, .deviceSelectionFailed:
                finishWithError(.microphoneUnavailable, token: token)
            }
            return
        } catch {
            guard activeSessionToken == token else { return }
            finishWithError(.captureFailed(error.localizedDescription), token: token)
            return
        }

        guard activeSessionToken == token else {
            stopCaptureAndTasks()
            return
        }

        timeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.listeningTimeout)
            } catch {
                return
            }
            guard let self, self.activeSessionToken == token, self.state.isListening else { return }
            self.finishWithNoMatch(token: token)
        }
    }

    /// Starts microphone capture on the selected Core Audio input device when
    /// connected, falling back gracefully to macOS's system default microphone
    /// if the chosen device is offline or rejects capture.
    private func startSelectedMicrophoneCapture(
        onBuffer: @escaping MicrophoneAudioCapturer.BufferHandler
    ) throws {
        if let uid = selectedMicrophoneUID,
           !uid.isEmpty,
           let deviceID = AudioInputDeviceManager.deviceID(forUID: uid) {
            do {
                try microphoneCapturer.start(deviceID: deviceID, onBuffer: onBuffer)
                return
            } catch {
                host?.log.notice("Selected microphone unavailable (\(error.localizedDescription)); falling back to system default.")
                microphoneCapturer.stop()
            }
        }
        try microphoneCapturer.start(deviceID: nil, onBuffer: onBuffer)
    }

    private func resolvePermission(
        _ permission: DropletPermission,
        host: DropletHost
    ) async -> DropletPermissionStatus {
        let current = host.permissions.status(for: permission)
        if current == .notDetermined {
            return await host.permissions.request(permission)
        }
        return current
    }

    // MARK: - Outcome Handlers

    private func handleMatchedSong(_ song: MatchedSong, token: UUID) {
        guard activeSessionToken == token, state.isListening else { return }
        stopCaptureAndTasks()

        lastMatchedSong = song
        recordInHistory(song)
        host?.preferences.setValue(song, forKey: PreferenceKey.lastMatchedSong)
        host?.feedback.play(.success)
        host?.log.info("Matched track: \(song.copyString)")

        updateState(.matched(song))
        onMatchFound?(song)
        prefetchYouTubeMusicLinkIfNeeded(for: song)
    }

    private func prefetchYouTubeMusicLinkIfNeeded(for song: MatchedSong) {
        guard musicService == .youtubeMusic,
              song.youtubeMusicURL == nil,
              host?.isGranted(.networkClient) ?? false else {
            return
        }

        youtubeEnrichmentTask?.cancel()
        youtubeEnrichmentTask = Task { @MainActor [weak self] in
            let enriched = await YouTubeMusicLookup.enrich(song)
            guard let self, !Task.isCancelled, enriched != song else { return }
            self.updateCachedSong(enriched)
        }
    }

    private func recordInHistory(_ song: MatchedSong) {
        let normalizedTitle = song.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedArtist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        songHistory.removeAll { existing in
            if let newID = song.shazamID, let existingID = existing.shazamID, !newID.isEmpty, newID == existingID {
                return true
            }
            return existing.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedTitle
                && existing.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedArtist
        }

        songHistory.insert(song, at: 0)
        if songHistory.count > Self.maxHistoryCount {
            songHistory.removeLast(songHistory.count - Self.maxHistoryCount)
        }
        host?.preferences.setValue(songHistory, forKey: PreferenceKey.songHistory)
    }

    private func handleShazamNoMatch(error: (any Error)?, token: UUID) {
        guard activeSessionToken == token, state.isListening else { return }

        if let error {
            let nsError = error as NSError
            host?.log.error(
                "ShazamKit match error (\(nsError.domain) \(nsError.code)): \(nsError.localizedDescription)"
            )

            if isShazamKitAuthorizationError(nsError) {
                finishWithError(.shazamKitNotAuthorized, token: token)
                return
            }

            if let shError = error as? SHError {
                switch shError.code {
                case .signatureDurationInvalid:
                    noMatchAttemptCount += 1
                    if noMatchAttemptCount >= Self.maxNoMatchAttempts {
                        finishWithNoMatch(token: token)
                    }
                default:
                    finishWithError(.catalogFailed(shError.localizedDescription), token: token)
                }
                return
            }

            finishWithError(.catalogFailed(error.localizedDescription), token: token)
            return
        }

        noMatchAttemptCount += 1
        if noMatchAttemptCount >= Self.maxNoMatchAttempts {
            finishWithNoMatch(token: token)
        }
    }

    private func isShazamKitAuthorizationError(_ error: NSError) -> Bool {
        if let debug = error.userInfo[NSDebugDescriptionErrorKey] as? String,
           debug.localizedCaseInsensitiveContains("entitlement") {
            return true
        }
        if error.localizedDescription.localizedCaseInsensitiveContains("entitlement") {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            if let statusCode = underlying.userInfo["AMSStatusCode"] as? Int,
               statusCode == 401 || statusCode == 404 {
                return true
            }
            if underlying.domain == "AMSErrorDomain",
               underlying.code == 306 || underlying.code == 301 {
                return true
            }
        }
        return false
    }

    private func finishWithNoMatch(token: UUID) {
        guard activeSessionToken == token else { return }
        stopCaptureAndTasks()
        levelMeter.reset()
        waveformLevels = AudioLevelMeter.idleLevels
        host?.feedback.play(.failure)
        host?.log.info("No match found")
        updateState(.noMatch)
    }

    private func finishWithError(_ error: RecognitionError, token: UUID) {
        guard activeSessionToken == token else { return }
        stopCaptureAndTasks()
        levelMeter.reset()
        waveformLevels = AudioLevelMeter.idleLevels
        host?.feedback.play(.failure)
        host?.log.error("Recognition error: \(error.title) — \(error.message)")
        updateState(.error(error))
    }

    private func stopCaptureAndTasks() {
        activeSessionToken = nil
        startTask?.cancel()
        startTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        waveformFallbackTask?.cancel()
        waveformFallbackTask = nil
        microphoneCapturer.stop()
        systemAudioCapturer.stop()
        shazamSession?.delegate = nil
        shazamSession = nil
        shazamDelegate = nil
    }

    private func updateState(_ newState: RecognitionState) {
        guard state != newState else { return }
        state = newState
        onStateDidChange?(newState)
    }

    private func startWatchingForShortcutInstall() {
        shortcutInstallWatchTask?.cancel()
        let expectedName = shortcutName

        shortcutInstallWatchTask = Task { @MainActor [weak self] in
            for _ in 0..<30 {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                let installed = await ShortcutsRecognitionBridge.isShortcutInstalled(named: expectedName)
                guard !Task.isCancelled else { return }
                self.isShortcutInstalled = installed
                self.hasCheckedShortcut = true
                if installed {
                    self.shortcutInstallError = nil
                    self.host?.feedback.play(.success)
                    if case .error(.shortcutSetupRequired) = self.state {
                        self.updateState(.idle)
                    }
                    return
                }
            }
        }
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

    // MARK: - Preferences

    private func loadPersistedState(from host: DropletHost) {
        if let raw = host.preferences.value(forKey: PreferenceKey.inputMode, as: String.self),
           let mode = AudioInputMode(rawValue: raw) {
            inputMode = mode
        } else {
            inputMode = .microphone
        }

        if let rawProvider = host.preferences.value(forKey: PreferenceKey.provider, as: String.self),
           let parsedProvider = RecognitionProvider(rawValue: rawProvider) {
            provider = parsedProvider
        } else {
            provider = .appleShortcuts
        }

        if let rawService = host.preferences.value(forKey: PreferenceKey.musicService, as: String.self),
           let parsedService = MusicService(rawValue: rawService) {
            musicService = parsedService
        } else {
            musicService = .appleMusic
        }

        if let savedName = host.preferences.value(forKey: PreferenceKey.shortcutName, as: String.self),
           !savedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            shortcutName = savedName
        } else {
            shortcutName = RecognitionProvider.defaultShortcutName
        }

        if let savedMicUID = host.preferences.value(forKey: PreferenceKey.selectedMicrophoneUID, as: String.self),
           !savedMicUID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            selectedMicrophoneUID = savedMicUID
        } else {
            selectedMicrophoneUID = nil
        }

        if let savedMicName = host.preferences.value(forKey: PreferenceKey.selectedMicrophoneName, as: String.self),
           !savedMicName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            selectedMicrophoneName = savedMicName
        } else {
            selectedMicrophoneName = nil
        }

        if let storedSong = host.preferences.value(forKey: PreferenceKey.lastMatchedSong, as: MatchedSong.self) {
            lastMatchedSong = storedSong
        }

        if let storedHistory = host.preferences.value(forKey: PreferenceKey.songHistory, as: [MatchedSong].self),
           !storedHistory.isEmpty {
            songHistory = storedHistory
        } else if let lastMatchedSong {
            songHistory = [lastMatchedSong]
            host.preferences.setValue(songHistory, forKey: PreferenceKey.songHistory)
        } else {
            songHistory = []
        }
    }

    private func persistInputMode(_ mode: AudioInputMode) {
        host?.preferences.setValue(mode.rawValue, forKey: PreferenceKey.inputMode)
    }

    private func syncInputModeFromPreferences() {
        guard let raw = host?.preferences.value(forKey: PreferenceKey.inputMode, as: String.self),
              let mode = AudioInputMode(rawValue: raw),
              mode != inputMode else { return }
        inputMode = mode
    }

    private func syncProviderFromPreferences() {
        guard let raw = host?.preferences.value(forKey: PreferenceKey.provider, as: String.self),
              let updated = RecognitionProvider(rawValue: raw),
              updated != provider else { return }
        provider = updated
    }

    private func syncMusicServiceFromPreferences() {
        guard let raw = host?.preferences.value(forKey: PreferenceKey.musicService, as: String.self),
              let updated = MusicService(rawValue: raw),
              updated != musicService else { return }
        musicService = updated
    }

    private func syncShortcutNameFromPreferences() {
        guard let saved = host?.preferences.value(forKey: PreferenceKey.shortcutName, as: String.self),
              !saved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              saved != shortcutName else { return }
        shortcutName = saved
        refreshShortcutStatus()
    }

    private func syncSelectedMicrophoneFromPreferences() {
        let savedUID = host?.preferences.value(forKey: PreferenceKey.selectedMicrophoneUID, as: String.self)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedUID = (savedUID?.isEmpty == false) ? savedUID : nil
        guard resolvedUID != selectedMicrophoneUID else { return }
        selectedMicrophoneUID = resolvedUID
        selectedMicrophoneName = host?.preferences.value(forKey: PreferenceKey.selectedMicrophoneName, as: String.self)
    }
}

// MARK: - SHSessionDelegate Bridge

private final class SendableSessionBox: @unchecked Sendable {
    private weak var session: SHSession?

    init(_ session: SHSession) {
        self.session = session
    }

    func matchStreamingBuffer(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime?) {
        session?.matchStreamingBuffer(buffer, at: time)
    }
}

private final class ShazamDelegateBridge: NSObject, SHSessionDelegate, @unchecked Sendable {
    private let onMatch: @Sendable (SHMatchedMediaItem) -> Void
    private let onNoMatch: @Sendable ((any Error)?) -> Void

    init(
        onMatch: @escaping @Sendable (SHMatchedMediaItem) -> Void,
        onNoMatch: @escaping @Sendable ((any Error)?) -> Void
    ) {
        self.onMatch = onMatch
        self.onNoMatch = onNoMatch
    }

    func session(_ session: SHSession, didFind match: SHMatch) {
        guard let item = match.mediaItems.first else {
            onNoMatch(nil)
            return
        }
        onMatch(item)
    }

    func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature, error: (any Error)?) {
        onNoMatch(error)
    }
}

//
//  PrestoDroplet.swift
//  Presto
//

import Combine
@_weakLinked import DroppyKit
import SwiftUI

// MARK: - Principal

/// Bundle entry point resolved via `NSPrincipalClass`. Keep empty and cheap.
@objc(PrestoPrincipal)
public final class PrestoPrincipal: NSObject, DropletPrincipal {
    public override init() { super.init() }

    @MainActor public func makeDroplet() -> AnyObject { PrestoDroplet() }
}

// MARK: - Droplet

/// Presto — native macOS song recognition droplet for Droppy using ShazamKit.
@MainActor
public final class PrestoDroplet: NSObject, ObservableObject, Droplet {
    /// Must equal `DroppyDropletID` in Info.plist and `id` in `droplet.json`.
    public nonisolated static let id: DropletID = "presto"

    static let widgetID: ShelfWidgetID = "presto"
    static let pillSurfaceID: ExpandedSurfaceID = "song-recognition-pill"
    static let matchHUDID = "presto.match"
    static let copiedHUDID = "presto.copied"

    var host: DropletHost?
    let engine = SongRecognitionEngine()
    let activitySubject = CurrentValueSubject<LiveActivityState?, Never>(nil)

    private var activePillPresentation: ExpandedSurfacePresentation?
    private var cancellables: Set<AnyCancellable> = []

    // MARK: Lifecycle

    public func activate(host: DropletHost) throws {
        self.host = host
        engine.attach(host: host)

        engine.onStateDidChange = { [weak self] newState in
            guard let self else { return }
            self.updateLiveActivity(for: newState)
            self.objectWillChange.send()
        }

        engine.onMatchFound = { [weak self] song in
            guard let self else { return }
            // If the user collapsed the notch pill while listening continued in
            // the live activity, surface the matched song as a native HUD card.
            if self.activePillPresentation == nil {
                self.presentMatchHUD(for: song)
            }
        }

        // Forward state, mode, and last-match changes to the droplet's publisher
        // so Droppy re-reads expanded surface sizing and Command Center state
        // without re-measuring on high-frequency waveform updates.
        engine.$inputMode
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        engine.$lastMatchedSong
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        engine.$provider
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        engine.$musicService
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        engine.$isShortcutInstalled
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        engine.$selectedWidgetTab
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self else { return }
                self.objectWillChange.send()
                self.host?.shelf.invalidateLayout(for: Self.widgetID)
            }
            .store(in: &cancellables)

        engine.$songHistory
            .dropFirst()
            .map { min($0.count, 4) }
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self else { return }
                self.objectWillChange.send()
                self.host?.shelf.invalidateLayout(for: Self.widgetID)
            }
            .store(in: &cancellables)

        host.shortcuts.register(
            id: SongRecognitionEngine.identifySongShortcutID,
            title: "Identify playing song",
            defaultShortcut: nil
        ) { [weak self] in
            self?.handleShortcutTrigger()
        }

        host.log.info("Presto activated (input: \(engine.inputMode.title))")
    }

    public func deactivate() {
        cancellables.removeAll()
        engine.onStateDidChange = nil
        engine.onMatchFound = nil
        engine.detach()
        activitySubject.send(nil)
        host?.hud.dismiss(id: Self.matchHUDID)
        host?.hud.dismiss(id: Self.copiedHUDID)
        if activePillPresentation != nil {
            host?.notchSurface.dismissExpandedSurface(Self.pillSurfaceID)
            activePillPresentation = nil
        }
        host = nil
    }

    // MARK: Presentation Helpers

    /// Starts song recognition and presents the interactive notch pill.
    func startRecognitionInPill() {
        engine.startListening()
        presentPill()
    }

    /// Presents Presto's expanded notch pill takeover surface.
    func presentPill() {
        guard let host else { return }
        if activePillPresentation != nil {
            objectWillChange.send()
            return
        }
        let presentation = host.notchSurface.presentExpandedSurface(
            ExpandedSurfacePresentationRequest(
                surfaceID: Self.pillSurfaceID,
                opensShelf: true,
                triggersHaptic: true
            )
        )
        activePillPresentation = presentation
    }

    /// Dismisses Presto's expanded notch pill.
    func dismissPill() {
        host?.notchSurface.dismissExpandedSurface(Self.pillSurfaceID)
        activePillPresentation = nil
    }

    /// Copies the song title and artist and shows a concise HUD confirmation
    /// when invoked outside the expanded pill.
    func copySongWithFeedback(_ song: MatchedSong, showHUD: Bool) {
        guard engine.copySong(song) else { return }
        guard showHUD, let host else { return }
        _ = host.hud.present(
            DropletHUDRequest(
                id: Self.copiedHUDID,
                duration: 2.0,
                priority: .normal,
                accessibilityLabel: "Copied \(song.copyString)"
            ) {
                Image(systemName: "checkmark")
                    .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .semibold))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
            } trailing: {
                Text("Copied")
                    .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .medium))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
            }
        )
    }

    func openSettings() {
        _ = host?.workspace.openSettings()
    }

    func openShortcuts() {
        _ = host?.workspace.openShortcuts()
    }

    @discardableResult
    func openSettingsPage(_ area: PrestoSettingsArea) -> Bool {
        host?.workspace.openSettingsPage(area.rawValue, title: area.title) ?? false
    }

    private func handleShortcutTrigger() {
        if engine.state.isListening {
            engine.cancelListening()
            dismissPill()
        } else {
            startRecognitionInPill()
        }
    }

    private func presentMatchHUD(for song: MatchedSong) {
        guard let host else { return }
        let artworkURL = song.artworkURL
        let title = song.title
        let artist = song.artist

        var actions: [DropletHUDAction] = [
            DropletHUDAction(id: "copy", title: "Copy", isPrimary: false) { [weak self] in
                self?.engine.copySong(song)
            }
        ]
        if engine.canOpenSong(song) {
            actions.append(
                DropletHUDAction(id: "open", title: "Open", isPrimary: true) { [weak self] in
                    self?.engine.openSong(song)
                }
            )
        }

        let card = DropletHUDCard(
            title: title,
            message: artist,
            art: DropletHUDArt {
                AlbumArtworkView(url: artworkURL, side: 40, cornerRadius: 9.6)
            },
            systemImage: "music.note",
            tint: PrestoPalette.blue,
            trailingText: nil,
            actions: actions
        )

        _ = host.hud.present(
            DropletHUDRequest(
                id: Self.matchHUDID,
                duration: 6.0,
                priority: .normal,
                accessibilityLabel: "Matched \(song.copyString)",
                card: card,
                isExpanded: true
            ) {
                Image(systemName: "music.note")
                    .font(.system(size: DroppyLiveActivityMetrics.iconSize, weight: .semibold))
                    .foregroundStyle(PrestoPalette.blue)
            } trailing: {
                Text(verbatim: title)
                    .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .medium))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                    .lineLimit(1)
            }
        )
    }
}

// MARK: - Shelf Widget

extension PrestoDroplet: ShelfWidgetCompositionProviding {
    public var widgetDescriptors: [ShelfWidgetDescriptor] {
        let singleHeight: CGFloat
        let splitHeight: CGFloat
        switch engine.selectedWidgetTab {
        case .recognize:
            // Exact header (34) + sectionSpacing (10) + 38pt row = 86pt (zero chin).
            singleHeight = 86
            splitHeight = 100
        case .history:
            switch engine.songHistory.count {
            case 0:
                singleHeight = 86
                splitHeight = 88
            case 1:
                // 44pt header+gap + 1 × 60pt card = 104pt.
                singleHeight = 104
                splitHeight = 80
            case 2:
                // 44pt header+gap + 2 × 60pt cards + 8pt spacing = 172pt.
                singleHeight = 172
                splitHeight = 130
            case 3:
                // 44pt header+gap + 3 × 60pt cards + 16pt spacing = 240pt.
                singleHeight = 240
                splitHeight = 180
            default:
                // Cap at ~3.5 visible cards (3 full cards + half of the 4th peeking
                // through the bottom edge fade to suggest scrolling).
                singleHeight = 274
                splitHeight = 204
            }
        }

        return [
            ShelfWidgetDescriptor(
                id: Self.widgetID,
                title: "Presto",
                systemImage: "waveform",
                layoutTraits: ShelfWidgetLayoutTraits(
                    single: ShelfWidgetModeSize(width: 440, contentHeight: singleHeight),
                    split: ShelfWidgetModeSize(width: 210, contentHeight: splitHeight),
                    header: ShelfWidgetHeaderTraits(
                        height: DroppyWidgetMetrics.single.headerHeight,
                        besideExtent: 76
                    )
                ),
                prewarmPolicy: .allowed,
                searchKeywords: ["music", "song", "shazam", "recognize", "audio", "identify"]
            )
        ]
    }

    public func makeWidgetContent(_ id: ShelfWidgetID, layout: ShelfWidgetLayout) -> AnyView {
        AnyView(
            PrestoShelfWidget(
                engine: engine,
                onStartInPill: { [weak self] in
                    self?.startRecognitionInPill()
                },
                onOpenSettings: { [weak self] in
                    self?.openSettings()
                }
            )
        )
    }

    public func makeWidgetSettingsPopover(_ id: ShelfWidgetID) -> AnyView? { nil }
}

// MARK: - Expanded Surface (Notch Pill)

extension PrestoDroplet: ExpandedSurfaceHosting, ExpandedSurfaceProviding {
    public var expandedSurfaceProvider: (any ExpandedSurfaceProviding)? { self }

    public var expandedSurfaces: [ExpandedSurfaceDescriptor] {
        [
            ExpandedSurfaceDescriptor(
                id: Self.pillSurfaceID,
                title: "Presto",
                systemImage: "waveform",
                suppresses: [.shelfWidgets, .favoritesBar, .floatingNavLane, .autoCollapse]
            )
        ]
    }

    public func makeExpandedSurfaceView(_ id: ExpandedSurfaceID, context: ExpandedSurfaceContext) -> AnyView {
        guard id == Self.pillSurfaceID else { return AnyView(EmptyView()) }
        return AnyView(
            RecognitionPillView(
                engine: engine,
                context: context,
                onDismiss: { [weak self] in
                    self?.dismissPill()
                },
                onOpenSettings: { [weak self] in
                    self?.openSettings()
                }
            )
        )
    }

    public func expandedSurfaceSize(
        _ id: ExpandedSurfaceID,
        fitting proposal: ExpandedSurfaceSizeProposal
    ) -> CGSize? {
        guard id == Self.pillSurfaceID else { return nil }
        switch engine.state {
        case .matched:
            return CGSize(
                width: min(proposal.maximumSize.width, 460),
                height: min(proposal.maximumSize.height, 96)
            )
        case .listening:
            return CGSize(
                width: min(proposal.maximumSize.width, 424),
                height: min(proposal.maximumSize.height, 68)
            )
        case .noMatch, .error, .idle:
            return CGSize(
                width: min(proposal.maximumSize.width, 424),
                height: min(proposal.maximumSize.height, 76)
            )
        }
    }

    public func expandedSurfaceDidDismiss(
        _ id: ExpandedSurfaceID,
        presentation: ExpandedSurfacePresentation,
        reason: ExpandedSurfaceDismissalReason
    ) {
        guard activePillPresentation?.id == presentation.id else { return }
        activePillPresentation = nil

        switch reason {
        case .hostPolicy, .shelfDisabled:
            engine.cancelListening()
        case .dropletRequested:
            break
        case .userCollapsedShelf, .preempted, .displayChanged:
            // Keep active listening alive in the compact Live Activity if the
            // user collapses the notch; reset completed or failed states to idle.
            if !engine.state.isListening {
                engine.resetToIdle()
            }
        @unknown default:
            if !engine.state.isListening {
                engine.resetToIdle()
            }
        }
    }
}

// MARK: - HUD

extension PrestoDroplet: HUDPresenting {}

// MARK: - Menu Bar Extra (Command Center)

extension PrestoDroplet: MenuBarExtraProviding {
    public func makeMenuBarExtra() -> MenuBarExtraDescriptor? {
        let title = engine.state.isListening ? "Listening..." : "Presto"
        return MenuBarExtraDescriptor(title: title, systemImage: "waveform") { [weak self] in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(
                PrestoMenuBarView(
                    engine: self.engine,
                    onStartInPill: { [weak self] in
                        self?.startRecognitionInPill()
                    },
                    onOpenSettings: { [weak self] in
                        self?.openSettings()
                    }
                )
            )
        }
    }
}

// MARK: - Settings Pane & Sub-Pages

extension PrestoDroplet: SettingsPagesProviding {
    public func makeSettingsPane(context: SettingsPaneContext) -> AnyView {
        AnyView(
            PrestoSettingsView(
                engine: engine,
                onOpenShortcuts: { [weak self] in
                    self?.openShortcuts()
                },
                onTestRecognition: { [weak self] in
                    self?.startRecognitionInPill()
                },
                onOpenSettingsPage: { [weak self] area in
                    self?.openSettingsPage(area) ?? false
                }
            )
        )
    }

    public func makeSettingsPage(id: String, context: SettingsPaneContext) -> AnyView? {
        guard let area = PrestoSettingsArea(rawValue: id) else { return nil }
        return AnyView(
            PrestoSettingsSubpageView(
                area: area,
                engine: engine,
                onOpenShortcuts: { [weak self] in
                    self?.openShortcuts()
                },
                onTestRecognition: { [weak self] in
                    self?.startRecognitionInPill()
                }
            )
        )
    }

    public var settingsSearchEntries: [SettingsSearchEntry] {
        [
            SettingsSearchEntry(
                title: "Setup",
                keywords: ["setup", "tutorial", "guide", "install", "manual", "permissions", "shortcut", "free", "recognize music", "music service", "apple music", "spotify", "youtube music"]
            ),
            SettingsSearchEntry(
                title: "Recognition",
                keywords: ["shortcuts", "shazamkit", "provider", "engine", "shortcut name", "rename", "free", "music"]
            ),
            SettingsSearchEntry(
                title: "Input",
                keywords: ["microphone", "microphones", "airpods", "system audio", "input", "device", "song", "music", "recognition", "shazam"]
            ),
            SettingsSearchEntry(
                title: "Shortcuts",
                keywords: ["shortcut", "keybind", "hotkey", "identify playing song", "music", "listen", "presto"]
            )
        ]
    }
}

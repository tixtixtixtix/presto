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
    /// Shared content width for both the solo shelf widget and the listening pill.
    static let mainSurfaceWidth: CGFloat = 440

    var host: DropletHost?
    let engine = SongRecognitionEngine()
    let activitySubject = CurrentValueSubject<LiveActivityState?, Never>(nil)

    private var activePillPresentation: ExpandedSurfacePresentation?
    private var lastDeclaredWidgetHeights: (single: CGFloat, split: CGFloat)?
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

        // Forward discrete state/settings changes to the droplet's publisher so Droppy
        // re-reads expanded surface sizing and Command Center state without re-measuring
        // on 30 Hz waveform updates.
        Publishers.MergeMany([
            engine.$inputMode.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            engine.$lastMatchedSong.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            engine.$provider.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            engine.$musicService.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            engine.$isShortcutInstalled.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            host.environment.didChange.eraseToAnyPublisher()
        ])
        .sink { [weak self] in
            self?.objectWillChange.send()
        }
        .store(in: &cancellables)

        lastDeclaredWidgetHeights = Self.widgetContentHeights(
            for: engine.selectedWidgetTab,
            historyCount: engine.songHistory.count
        )

        Publishers.CombineLatest(
            engine.$selectedWidgetTab.removeDuplicates(),
            engine.$songHistory.map { min($0.count, 4) }.removeDuplicates()
        )
        .dropFirst()
        .sink { [weak self] tab, clampedCount in
            guard let self else { return }
            let nextHeights = Self.widgetContentHeights(for: tab, historyCount: clampedCount)
            guard self.lastDeclaredWidgetHeights?.single != nextHeights.single
                || self.lastDeclaredWidgetHeights?.split != nextHeights.split else {
                return
            }
            self.lastDeclaredWidgetHeights = nextHeights
            // Defer one main-actor turn because `@Published` emits on `willSet`,
            // ensuring `widgetDescriptors` reads the newly stored tab/history state.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.host?.shelf.invalidateLayout(for: Self.widgetID)
            }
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
    static func widgetContentHeights(
        for tab: PrestoWidgetTab,
        historyCount: Int
    ) -> (single: CGFloat, split: CGFloat) {
        switch tab {
        case .recognize:
            // Header (34) + sectionSpacing (10) + 38pt row = 86pt solo.
            return (86, 108)
        case .history:
            switch historyCount {
            case ...0:
                return (86, 88)
            case 1...3:
                // Solo: 44pt header+gap + n × 60pt cards + (n-1) × 8pt gaps.
                // Split: 30pt base + n × 50pt rows.
                let n = CGFloat(historyCount)
                return (36 + n * 68, 30 + n * 50)
            default:
                // Cap at ~3.5 visible cards to suggest vertical scrolling.
                return (274, 204)
            }
        }
    }

    public var widgetDescriptors: [ShelfWidgetDescriptor] {
        let heights = Self.widgetContentHeights(
            for: engine.selectedWidgetTab,
            historyCount: engine.songHistory.count
        )

        return [
            ShelfWidgetDescriptor(
                id: Self.widgetID,
                title: "Presto",
                systemImage: "waveform",
                layoutTraits: ShelfWidgetLayoutTraits(
                    single: ShelfWidgetModeSize(width: Self.mainSurfaceWidth, contentHeight: heights.single),
                    split: ShelfWidgetModeSize(width: 210, contentHeight: heights.split),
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
                shellCornerRadius: host?.environment.notchGeometry.cornerRadius,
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
                height: min(proposal.maximumSize.height, 92)
            )
        case .listening:
            return CGSize(
                width: min(proposal.maximumSize.width, Self.mainSurfaceWidth),
                height: min(proposal.maximumSize.height, 68)
            )
        case .noMatch, .error, .idle:
            return CGSize(
                width: min(proposal.maximumSize.width, Self.mainSurfaceWidth),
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

//
//  PrestoSettingsView.swift
//  Presto
//

import AppKit
import DroppyKit
import SwiftUI

/// Native Droppy Settings pane for Presto presenting the 4-area overview
/// (Setup, Recognition, Input, Shortcuts). Inside Droppy, tapping any row
/// opens a dedicated `DropletSettingsPage` via `SettingsPagesProviding`;
/// in standalone harnesses without a page opener, it falls back to in-pane navigation.
struct PrestoSettingsView: View {
    @ObservedObject var engine: SongRecognitionEngine
    let onOpenShortcuts: () -> Void
    let onTestRecognition: () -> Void
    let onOpenSettingsPage: (PrestoSettingsArea) -> Bool

    @Environment(\.dropletSettingsPageOpener) private var pageOpener
    @State private var setupStatus = SettingsSetupStatusModel()

    var body: some View {
        DropletSettingsPane {
            if let fallbackArea = engine.selectedSettingsArea, pageOpener == nil {
                PrestoSettingsAreaBody(
                    area: fallbackArea,
                    engine: engine,
                    setupStatus: setupStatus,
                    showsInlineBackButton: true,
                    onBack: {
                        withAnimation(DroppyAnimation.panelSlide) {
                            engine.selectedSettingsArea = nil
                        }
                    },
                    onOpenShortcuts: onOpenShortcuts,
                    onTestRecognition: onTestRecognition
                )
            } else {
                DropletSettingsCard {
                    ForEach(PrestoSettingsArea.allCases) { area in
                        PrestoSettingsNavigationRow(
                            title: area.title,
                            systemImage: area.systemImage
                        ) {
                            if area == .setup {
                                PrestoSetupStatusBadge(
                                    isCheckingInitial: engine.provider == .appleShortcuts && engine.isCheckingShortcut && !engine.hasCheckedShortcut,
                                    completedStepCount: setupStatus.completedStepCount(for: engine)
                                )
                            }
                        } action: {
                            openArea(area)
                        }
                    }
                }
            }
        }
        .onAppear { refreshOverview() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshOverview()
        }
    }

    private func openArea(_ area: PrestoSettingsArea) {
        if let pageOpener {
            pageOpener(page: area.rawValue, title: area.title)
            return
        }
        if onOpenSettingsPage(area) {
            return
        }
        withAnimation(DroppyAnimation.panelSlide) {
            engine.selectedSettingsArea = area
        }
    }

    private func refreshOverview() {
        setupStatus.refreshPermissions(from: engine)
        if engine.provider == .appleShortcuts {
            engine.refreshShortcutStatus()
        }
    }
}

/// Dedicated native Settings sub-page returned by `SettingsPagesProviding/makeSettingsPage(id:context:)`.
struct PrestoSettingsSubpageView: View {
    let area: PrestoSettingsArea
    @ObservedObject var engine: SongRecognitionEngine
    let onOpenShortcuts: () -> Void
    let onTestRecognition: () -> Void

    @State private var setupStatus = SettingsSetupStatusModel()

    var body: some View {
        DropletSettingsPage {
            PrestoSettingsAreaBody(
                area: area,
                engine: engine,
                setupStatus: setupStatus,
                showsInlineBackButton: false,
                onBack: {},
                onOpenShortcuts: onOpenShortcuts,
                onTestRecognition: onTestRecognition
            )
        }
    }
}

private struct PrestoSettingsAreaBody: View {
    let area: PrestoSettingsArea
    @ObservedObject var engine: SongRecognitionEngine
    let setupStatus: SettingsSetupStatusModel
    let showsInlineBackButton: Bool
    let onBack: () -> Void
    let onOpenShortcuts: () -> Void
    let onTestRecognition: () -> Void

    @State private var currentIdentifyShortcut: DropletKeyboardShortcut?

    var body: some View {
        Group {
            switch area {
            case .setup:
                SetupSettingsPage(
                    engine: engine,
                    setupStatus: setupStatus,
                    showsInlineBackButton: showsInlineBackButton,
                    onBack: onBack,
                    onTestRecognition: onTestRecognition
                )
            case .recognition:
                RecognitionSettingsPage(
                    engine: engine,
                    showsInlineBackButton: showsInlineBackButton,
                    onBack: onBack
                )
            case .input:
                InputSettingsPage(
                    engine: engine,
                    showsInlineBackButton: showsInlineBackButton,
                    onBack: onBack
                )
            case .shortcuts:
                ShortcutsSettingsPage(
                    currentShortcut: currentIdentifyShortcut,
                    showsInlineBackButton: showsInlineBackButton,
                    onBack: onBack,
                    onOpenShortcuts: onOpenShortcuts
                )
            }
        }
        .onAppear { refreshSubpage() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshSubpage()
        }
    }

    private func refreshSubpage() {
        setupStatus.refreshPermissions(from: engine)
        currentIdentifyShortcut = engine.currentIdentifySongShortcut()
        engine.refreshMicrophones()
        if engine.provider == .appleShortcuts {
            engine.refreshShortcutStatus()
        }
    }
}

//
//  PrestoSettingsView.swift
//  Presto
//
//

import AppKit
@_weakLinked import DroppyKit
import SwiftUI

/// Native Droppy Settings pane for Presto presenting the 4-area overview
/// (Setup, Recognition, Input, Shortcuts). Inside Droppy, tapping any row
/// opens a dedicated `DropletSettingsPage` via `SettingsPagesProviding`,
/// hiding the main droplet chrome and using Droppy's native top-left
/// Liquid Glass back button. In standalone harnesses without a page opener,
/// it falls back to in-pane navigation.
struct PrestoSettingsView: View {
    @ObservedObject var engine: SongRecognitionEngine
    let onOpenShortcuts: () -> Void
    let onTestRecognition: () -> Void
    let onOpenSettingsPage: (PrestoSettingsArea) -> Bool

    @Environment(\.dropletSettingsPageOpener) private var pageOpener

    @State private var microphoneStatus: DropletPermissionStatus = .notDetermined
    @State private var systemAudioStatus: DropletPermissionStatus = .notDetermined

    private var isAudioPermissionReady: Bool {
        microphoneStatus == .granted || systemAudioStatus == .granted
    }

    private var isShortcutStepComplete: Bool {
        engine.provider == .shazamKit || engine.isShortcutInstalled
    }

    private var completedStepCount: Int {
        var count = 0
        if isShortcutStepComplete { count += 1 }
        if isAudioPermissionReady { count += 1 }
        if engine.lastMatchedSong != nil { count += 1 }
        return count
    }

    var body: some View {
        DropletSettingsPane {
            if let fallbackArea = engine.selectedSettingsArea, pageOpener == nil {
                PrestoSettingsAreaBody(
                    area: fallbackArea,
                    engine: engine,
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
                                    isCheckingInitial: engine.isCheckingShortcut && !engine.hasCheckedShortcut,
                                    completedStepCount: completedStepCount
                                )
                            }
                        } action: {
                            openArea(area)
                        }
                    }
                }
            }
        }
        .onAppear {
            refreshPermissionStatuses()
            engine.refreshShortcutStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissionStatuses()
            engine.refreshShortcutStatus()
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

    private func refreshPermissionStatuses() {
        microphoneStatus = engine.permissionStatus(for: .microphone)
        systemAudioStatus = engine.permissionStatus(for: .systemAudio)
    }
}

/// Dedicated native Settings sub-page returned by `SettingsPagesProviding/makeSettingsPage(id:context:)`.
/// Rooted in `DropletSettingsPage` so Droppy replaces the main droplet chrome
/// and presents its own native top-left Liquid Glass back button.
struct PrestoSettingsSubpageView: View {
    let area: PrestoSettingsArea
    @ObservedObject var engine: SongRecognitionEngine
    let onOpenShortcuts: () -> Void
    let onTestRecognition: () -> Void

    var body: some View {
        DropletSettingsPage {
            PrestoSettingsAreaBody(
                area: area,
                engine: engine,
                showsInlineBackButton: false,
                onBack: {},
                onOpenShortcuts: onOpenShortcuts,
                onTestRecognition: onTestRecognition
            )
        }
    }
}

// MARK: - Sub-Page Content (Shared Between DropletSettingsPage & Harness Fallback)

private struct PrestoSettingsAreaBody: View {
    let area: PrestoSettingsArea
    @ObservedObject var engine: SongRecognitionEngine
    let showsInlineBackButton: Bool
    let onBack: () -> Void
    let onOpenShortcuts: () -> Void
    let onTestRecognition: () -> Void

    @State private var microphoneStatus: DropletPermissionStatus = .notDetermined
    @State private var systemAudioStatus: DropletPermissionStatus = .notDetermined
    @State private var shortcutNameDraft: String = RecognitionProvider.defaultShortcutName
    @State private var justSavedShortcutName = false
    @State private var savedFeedbackTask: Task<Void, Never>?
    @State private var currentIdentifyShortcut: DropletKeyboardShortcut?
    @FocusState private var isShortcutFieldFocused: Bool

    private var isAudioPermissionReady: Bool {
        microphoneStatus == .granted || systemAudioStatus == .granted
    }

    private var isShortcutStepComplete: Bool {
        engine.provider == .shazamKit || engine.isShortcutInstalled
    }

    private var completedStepCount: Int {
        var count = 0
        if isShortcutStepComplete { count += 1 }
        if isAudioPermissionReady { count += 1 }
        if engine.lastMatchedSong != nil { count += 1 }
        return count
    }

    private var systemDefaultMicrophoneName: String? {
        engine.availableMicrophones.first(where: { $0.isDefault })?.name
    }

    var body: some View {
        Group {
            switch area {
            case .setup:
                setupPageSections
            case .recognition:
                recognitionPageSections
            case .input:
                inputPageSections
            case .shortcuts:
                shortcutsPageSections
            }
        }
        .onAppear {
            shortcutNameDraft = engine.shortcutName
            refreshPermissionStatuses()
            refreshShortcutBinding()
            engine.refreshMicrophones()
            engine.refreshShortcutStatus()
        }
        .onDisappear {
            savedFeedbackTask?.cancel()
            savedFeedbackTask = nil
        }
        .onChange(of: engine.shortcutName) { _, newName in
            if !isShortcutFieldFocused {
                shortcutNameDraft = newName
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissionStatuses()
            refreshShortcutBinding()
            engine.refreshMicrophones()
            engine.refreshShortcutStatus()
        }
    }

    // MARK: - Setup Page Sections

    @ViewBuilder
    private var setupPageSections: some View {
        // Section 1: Setup checklist card
        if showsInlineBackButton {
            DropletSettingsSection {
                PrestoLiquidBackButton(action: onBack)
            } content: {
                setupChecklistCard
            }
        } else {
            setupChecklistCard
        }

        // Section 2: Music service
        DropletSettingsSection {
            settingsSectionHeader("Music service")
        } content: {
            DropletSettingsCard {
                settingsUnifiedPickerRow(
                    title: "Open songs in",
                    subtitle: engine.musicService.summary,
                    options: MusicService.allCases,
                    accessibilityLabel: "Music service",
                    groupPosition: .only,
                    isSelected: { $0 == engine.musicService },
                    action: { service in
                        engine.setMusicService(service)
                    }
                ) { service, isSelected, isEnabled in
                    settingsUnifiedSegmentLabel(
                        icon: service.systemImage,
                        title: service.title,
                        isSelected: isSelected,
                        isEnabled: isEnabled
                    )
                }
            }
        }

        // Section 3: Manual setup
        DropletSettingsSection {
            settingsSectionHeader("Manual setup")
        } content: {
            DropletSettingsCard {
                VStack(alignment: .leading, spacing: DroppySpacing.sm) {
                    Text("Build the shortcut yourself in 30 seconds:")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)

                    manualStepLine(
                        number: 1,
                        text: "Open Apple Shortcuts and click + to create a new shortcut named \"\(engine.shortcutName)\"."
                    )
                    manualStepLine(
                        number: 2,
                        text: "Search for and add the Recognize Music action (you can turn off Show When Run for silent listening)."
                    )
                    manualStepLine(
                        number: 3,
                        text: "Return here and click the refresh button above — Presto automatically fetches album art and opens matched tracks in your chosen music service."
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .prestoSettingsRowInsets(extraVertical: 3)

                DropletControlRow(
                    title: "Apple Shortcuts",
                    infoTip: "Open the macOS Shortcuts app to create or inspect your recognition shortcut."
                ) {
                    Button {
                        _ = engine.openShortcutsApp()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "square.2.layers.3d")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Open Shortcuts")
                        }
                    }
                    .buttonStyle(PrestoSettingsPillButtonStyle())
                }
            }
        }
    }

    private var setupChecklistCard: some View {
        DropletSettingsCard {
            // Header row inside card
            HStack(spacing: 10) {
                Text("Setup")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                PrestoSetupStatusBadge(
                    isCheckingInitial: engine.isCheckingShortcut && !engine.hasCheckedShortcut,
                    completedStepCount: completedStepCount
                )
            }
            .prestoSettingsRowInsets(extraVertical: 2)

            // Step 1: Add shortcut
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    droppyStepCheckmark(completed: isShortcutStepComplete)

                    HStack(spacing: 6) {
                        Text("Add shortcut")
                            .font(.body)
                            .foregroundStyle(.primary)
                        SettingsInfoTip(
                            "Installs the \"\(engine.shortcutName)\" shortcut into Apple Shortcuts in one click so macOS can identify songs for free with no API key."
                        )
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 8) {
                        Button {
                            engine.installShortcut()
                        } label: {
                            HStack(spacing: 6) {
                                if engine.isInstallingShortcut {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .frame(width: 12, height: 12)
                                } else {
                                    Image(systemName: "square.and.arrow.down")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                Text(engine.isInstallingShortcut ? "Installing…" : "Install shortcut")
                            }
                        }
                        .buttonStyle(PrestoSettingsPillButtonStyle())
                        .disabled(engine.isInstallingShortcut)

                        Button {
                            engine.refreshShortcutStatus()
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(PrestoSettingsCircleButtonStyle())
                        .disabled(engine.isCheckingShortcut || engine.isInstallingShortcut)
                        .help("Check shortcut installation")
                        .accessibilityLabel("Check shortcut installation")
                    }
                }

                if let installError = engine.shortcutInstallError, !isShortcutStepComplete {
                    Text(verbatim: installError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.leading, 32)
                }
            }
            .prestoSettingsRowInsets(extraVertical: 3)

            // Step 2: Audio access
            HStack(spacing: 10) {
                droppyStepCheckmark(completed: isAudioPermissionReady)

                HStack(spacing: 6) {
                    Text("Audio access")
                        .font(.body)
                        .foregroundStyle(.primary)
                    SettingsInfoTip(
                        "Grant Microphone or Screen and system audio access so Presto can listen and drive the live notch waveform."
                    )
                }

                Spacer(minLength: 12)

                setupPermissionsStepButton
            }
            .prestoSettingsRowInsets(extraVertical: 3)

            // Step 3: Test
            HStack(spacing: 10) {
                droppyStepCheckmark(completed: engine.lastMatchedSong != nil)

                HStack(spacing: 6) {
                    Text("Test")
                        .font(.body)
                        .foregroundStyle(.primary)
                    SettingsInfoTip(
                        "Play any song aloud or on your Mac, then run a live test scan to watch the notch pill identify it."
                    )
                }

                Spacer(minLength: 12)

                HStack(spacing: 8) {
                    liveTestInlineStatus

                    if engine.state.isListening {
                        Button {
                            engine.cancelListening()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("Stop")
                            }
                        }
                        .buttonStyle(PrestoSettingsPillButtonStyle())
                    } else {
                        Button {
                            onTestRecognition()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("Test")
                            }
                        }
                        .buttonStyle(PrestoSettingsPillButtonStyle())
                        .disabled(engine.provider == .appleShortcuts && !engine.isShortcutInstalled)
                    }
                }
            }
            .prestoSettingsRowInsets(extraVertical: 3)
        }
    }

    // MARK: - Recognition Page Sections

    @ViewBuilder
    private var recognitionPageSections: some View {
        DropletSettingsSection {
            sectionHeaderWithOptionalBack("Recognition")
        } content: {
            DropletSettingsCard {
                settingsUnifiedPickerRow(
                    title: "Recognition service",
                    subtitle: engine.provider.summary,
                    options: RecognitionProvider.allCases,
                    accessibilityLabel: "Recognition service",
                    groupPosition: .only,
                    isSelected: { $0 == engine.provider },
                    action: { selected in
                        engine.setProvider(selected)
                    }
                ) { option, isSelected, isEnabled in
                    settingsUnifiedSegmentLabel(
                        icon: option.systemImage,
                        title: option.title,
                        isSelected: isSelected,
                        isEnabled: isEnabled
                    )
                }

                if engine.provider == .appleShortcuts {
                    HStack(spacing: 12) {
                        HStack(spacing: 6) {
                            Text("Shortcut name")
                                .font(.body)
                                .foregroundStyle(.primary)
                            SettingsInfoTip("The shortcut Presto runs when identifying a song.")
                        }

                        Spacer(minLength: 12)

                        HStack(spacing: 8) {
                            TextField(
                                "",
                                text: $shortcutNameDraft,
                                prompt: Text(RecognitionProvider.defaultShortcutName)
                            )
                            .labelsHidden()
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, weight: .regular))
                            .focused($isShortcutFieldFocused)
                            .onSubmit {
                                commitShortcutName()
                            }
                            .padding(.horizontal, 14)
                            .frame(width: 215, height: 30)
                            .background(
                                Capsule(style: .circular)
                                    .fill(AdaptiveColors.overlayAuto(isShortcutFieldFocused ? 0.15 : 0.10))
                            )
                            .overlay {
                                if isShortcutFieldFocused {
                                    Capsule(style: .circular)
                                        .stroke(PrestoPalette.blue.opacity(0.75), lineWidth: 1.5)
                                }
                            }
                            .accessibilityLabel("Shortcut name")

                            Button {
                                commitShortcutName()
                            } label: {
                                HStack(spacing: 6) {
                                    if justSavedShortcutName {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11.5, weight: .bold))
                                            .foregroundStyle(.green)
                                    } else {
                                        FloppyDiskIcon()
                                            .frame(width: 13, height: 13)
                                    }
                                    Text(justSavedShortcutName ? "Saved" : "Save")
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            .buttonStyle(PrestoSettingsPillButtonStyle(height: 30))
                            .fixedSize()
                            .accessibilityLabel("Save shortcut name")
                        }
                    }
                    .prestoSettingsRowInsets(extraVertical: 3)
                }
            }
        }
    }

    // MARK: - Input Page Sections

    @ViewBuilder
    private var inputPageSections: some View {
        DropletSettingsSection {
            sectionHeaderWithOptionalBack("Input")
        } content: {
            DropletSettingsCard {
                settingsUnifiedPickerRow(
                    title: "Audio input mode",
                    subtitle: "Default audio source for the live notch waveform and native recognition. Syncs live with the in-notch toggle.",
                    options: AudioInputMode.allCases,
                    accessibilityLabel: "Audio input mode",
                    groupPosition: .only,
                    isSelected: { $0 == engine.inputMode },
                    action: { mode in
                        engine.setInputMode(mode, restartIfActive: false)
                    }
                ) { mode, isSelected, isEnabled in
                    settingsUnifiedSegmentLabel(
                        icon: mode.systemImage,
                        title: mode.title,
                        isSelected: isSelected,
                        isEnabled: isEnabled
                    )
                }
            }
        }

        DropletSettingsSection {
            VStack(alignment: .leading, spacing: 2) {
                settingsSectionHeader("Microphones")
                if engine.inputMode == .systemAudio {
                    Text("Used when audio input mode is set to Microphone.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } content: {
            DropletSettingsCard {
                // Header row with refresh button
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Text("Input device")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        SettingsInfoTip(
                            "Choose between connected microphones like AirPods, external USB mics, or your Mac's built-in microphone. System default follows macOS Sound settings."
                        )
                    }
                    Spacer(minLength: 12)
                    Button {
                        engine.refreshMicrophones()
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(PrestoSettingsCircleButtonStyle())
                    .help("Refresh microphones")
                    .accessibilityLabel("Refresh microphones")
                }
                .prestoSettingsRowInsets(extraVertical: 2)

                // System default option
                PrestoMicrophoneSelectionRow(
                    title: "System default",
                    subtitle: systemDefaultMicrophoneName.map { "Follows macOS · \($0)" } ?? "Follows macOS Sound settings",
                    systemImage: "mic.fill",
                    isSelected: engine.selectedMicrophoneUID == nil
                ) {
                    engine.selectMicrophone(uid: nil)
                }

                // Offline saved microphone notice (e.g. AirPods currently in case)
                if engine.isSelectedMicrophoneOffline {
                    HStack(spacing: 10) {
                        Image(systemName: "airpodspro")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, alignment: .center)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: engine.selectedMicrophoneName ?? "Saved microphone")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text("Disconnected · using System default")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        droppySealCheckmark(size: 16)
                    }
                    .prestoSettingsRowInsets(extraVertical: 2)
                }

                // Connected hardware microphones (Mac mic, AirPods, iPhone, USB, etc.)
                ForEach(engine.availableMicrophones) { device in
                    PrestoMicrophoneSelectionRow(
                        title: device.name,
                        subtitle: device.subtitle,
                        systemImage: device.systemImage,
                        isSelected: engine.selectedMicrophoneUID == device.uid
                    ) {
                        engine.selectMicrophone(uid: device.uid, name: device.name)
                    }
                }

                if engine.availableMicrophones.isEmpty {
                    Text("No microphones detected.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .prestoSettingsRowInsets(extraVertical: 2)
                }
            }
        }
    }

    // MARK: - Shortcuts Page Sections

    @ViewBuilder
    private var shortcutsPageSections: some View {
        DropletSettingsSection {
            sectionHeaderWithOptionalBack("Shortcuts")
        } content: {
            DropletSettingsCard {
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Text("Identify playing song")
                            .font(.body)
                            .foregroundStyle(.primary)
                        SettingsInfoTip("Set a global keyboard shortcut on Droppy's Shortcuts page.")
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 8) {
                        ShortcutKeybindBadge(shortcut: currentIdentifyShortcut)

                        Button {
                            onOpenShortcuts()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "command")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("Configure…")
                            }
                        }
                        .buttonStyle(PrestoSettingsPillButtonStyle())
                    }
                }
                .prestoSettingsRowInsets(extraVertical: 3)
            }
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private func sectionHeaderWithOptionalBack(_ title: LocalizedStringKey) -> some View {
        if showsInlineBackButton {
            VStack(alignment: .leading, spacing: 12) {
                PrestoLiquidBackButton(action: onBack)
                settingsSectionHeader(title)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            settingsSectionHeader(title)
        }
    }

    private func droppySealCheckmark(size: CGFloat = 17) -> some View {
        Image(systemName: "checkmark.seal.fill")
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(.green)
            .symbolRenderingMode(.monochrome)
    }

    @ViewBuilder
    private func droppyStepCheckmark(completed: Bool) -> some View {
        if completed {
            droppySealCheckmark(size: 18)
                .frame(width: 22, alignment: .center)
                .contentTransition(.symbolEffect(.replace))
        } else {
            Image(systemName: "checkmark.seal")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary.opacity(0.55))
                .frame(width: 22, alignment: .center)
                .contentTransition(.symbolEffect(.replace))
        }
    }

    @ViewBuilder
    private var setupPermissionsStepButton: some View {
        if isAudioPermissionReady {
            Button {
                refreshPermissionStatuses()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Check")
                }
            }
            .buttonStyle(PrestoSettingsPillButtonStyle())
        } else if microphoneStatus == .notDetermined || systemAudioStatus == .notDetermined {
            let targetMode: AudioInputMode = (microphoneStatus == .notDetermined) ? .microphone : .systemAudio
            Button {
                Task { @MainActor in
                    let updated = await engine.requestPermission(for: targetMode)
                    updateStatus(updated, for: targetMode)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Allow")
                }
            }
            .buttonStyle(PrestoSettingsPillButtonStyle())
        } else {
            Button {
                engine.openSystemSettings(for: .microphone)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Settings")
                }
            }
            .buttonStyle(PrestoSettingsPillButtonStyle())
        }
    }

    @ViewBuilder
    private var liveTestInlineStatus: some View {
        switch engine.state {
        case .listening:
            Text("Listening…")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .matched(let song):
            Text(verbatim: "Matched: \(song.title)")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 160, alignment: .trailing)
        case .noMatch:
            Text("No match")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .error(let error):
            Text(verbatim: error.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.orange)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 160, alignment: .trailing)
        case .idle:
            EmptyView()
        }
    }

    private func manualStepLine(number: Int, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(number).")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 16, alignment: .trailing)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Actions & Sync

    private func commitShortcutName() {
        engine.setShortcutName(shortcutNameDraft)
        shortcutNameDraft = engine.shortcutName
        isShortcutFieldFocused = false

        savedFeedbackTask?.cancel()
        withAnimation(DroppyAnimation.state) {
            justSavedShortcutName = true
        }
        savedFeedbackTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(1.2))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            withAnimation(DroppyAnimation.state) {
                justSavedShortcutName = false
            }
        }
    }

    private func refreshPermissionStatuses() {
        microphoneStatus = engine.permissionStatus(for: .microphone)
        systemAudioStatus = engine.permissionStatus(for: .systemAudio)
    }

    private func refreshShortcutBinding() {
        currentIdentifyShortcut = engine.currentIdentifySongShortcut()
    }

    private func updateStatus(_ status: DropletPermissionStatus, for mode: AudioInputMode) {
        switch mode {
        case .microphone: microphoneStatus = status
        case .systemAudio: systemAudioStatus = status
        }
    }
}

// MARK: - Reusable Row & Pill Components

/// Setup completion badge shared between the main screen's Setup row and the Setup card header.
private struct PrestoSetupStatusBadge: View {
    let isCheckingInitial: Bool
    let completedStepCount: Int

    var body: some View {
        if isCheckingInitial {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking…")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        } else if completedStepCount == 3 {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.green)
                    .symbolRenderingMode(.monochrome)
                Text("Done")
                    .font(.body)
                    .foregroundStyle(.primary)
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("\(completedStepCount) of 3")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }
}

/// Native 36pt circular Liquid Glass back button fallback for standalone harnesses
/// that do not supply `DropletSettingsPageOpener`.
private struct PrestoLiquidBackButton: View {
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        DropletSettingsToolbarPill {
            Button(action: action) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AdaptiveColors.primaryTextAuto.opacity(isHovering ? 1.0 : 0.90))
                    .offset(x: -0.5)
                    .frame(
                        width: DropletSettingsToolbarMetrics.pillHeight,
                        height: DropletSettingsToolbarMetrics.pillHeight
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
        }
        .fixedSize()
        .help("Back")
        .accessibilityLabel("Back to settings")
    }
}

/// Main-screen clickable navigation row for one of the 4 setting areas.
private struct PrestoSettingsNavigationRow<Trailing: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let trailing: () -> Trailing
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 22, alignment: .center)

                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 12)

                trailing()

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isHovering ? .secondary : .tertiary)
            }
            .prestoSettingsRowInsets(extraVertical: 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(.isButton)
    }
}

/// Clickable row for selecting an audio input device (System default, Mac mic, AirPods, etc.).
private struct PrestoMicrophoneSelectionRow: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .frame(width: 22, alignment: .center)

                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 12)

                if isSelected {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.green)
                        .symbolRenderingMode(.monochrome)
                        .contentTransition(.symbolEffect(.replace))
                } else if isHovering {
                    Text("Select")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .prestoSettingsRowInsets(extraVertical: 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }
}

/// Displays the currently bound global shortcut keybind (e.g. `⌘⇧S`) or `"Not set"`.
private struct ShortcutKeybindBadge: View {
    let shortcut: DropletKeyboardShortcut?

    var body: some View {
        if let shortcut {
            let tokens = KeyboardShortcutFormatter.tokens(for: shortcut)
            HStack(spacing: 3) {
                ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                    Text(verbatim: token)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(
                Capsule(style: .circular)
                    .fill(AdaptiveColors.overlayAuto(0.08))
            )
            .fixedSize()
            .accessibilityLabel("Current shortcut \(KeyboardShortcutFormatter.string(for: shortcut))")
        } else {
            Text("Not set")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(
                    Capsule(style: .circular)
                        .fill(AdaptiveColors.overlayAuto(0.05))
                )
                .fixedSize()
                .accessibilityLabel("No shortcut set")
        }
    }
}

/// Pill-shaped action button for Presto's Settings pages.
private struct PrestoSettingsPillButtonStyle: ButtonStyle {
    var height: CGFloat = 28
    var horizontalPadding: CGFloat = 13

    func makeBody(configuration: Configuration) -> some View {
        PrestoSettingsPillButtonContent(
            configuration: configuration,
            height: height,
            horizontalPadding: horizontalPadding
        )
    }
}

private struct PrestoSettingsPillButtonContent: View {
    let configuration: ButtonStyleConfiguration
    let height: CGFloat
    let horizontalPadding: CGFloat

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    private var fillOpacity: Double {
        if !isEnabled { return 0.05 }
        if configuration.isPressed { return 0.20 }
        if isHovering { return 0.15 }
        return 0.10
    }

    var body: some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isEnabled ? AdaptiveColors.primaryTextAuto : AdaptiveColors.secondaryTextAuto.opacity(0.6))
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(
                Capsule(style: .circular)
                    .fill(AdaptiveColors.overlayAuto(fillOpacity))
            )
            .fixedSize()
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(DroppyAnimation.hoverQuick, value: configuration.isPressed)
            .animation(DroppyAnimation.hoverQuick, value: isHovering)
            .contentShape(Capsule(style: .circular))
            .onHover { isHovering = $0 }
    }
}

/// Circular icon button (e.g. refresh button next to pill buttons).
private struct PrestoSettingsCircleButtonStyle: ButtonStyle {
    var diameter: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        PrestoSettingsCircleButtonContent(configuration: configuration, diameter: diameter)
    }
}

private struct PrestoSettingsCircleButtonContent: View {
    let configuration: ButtonStyleConfiguration
    let diameter: CGFloat

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    private var fillOpacity: Double {
        if !isEnabled { return 0.05 }
        if configuration.isPressed { return 0.20 }
        if isHovering { return 0.15 }
        return 0.10
    }

    var body: some View {
        configuration.label
            .foregroundStyle(isEnabled ? AdaptiveColors.primaryTextAuto : AdaptiveColors.secondaryTextAuto.opacity(0.6))
            .frame(width: diameter, height: diameter)
            .background(
                Circle()
                    .fill(AdaptiveColors.overlayAuto(fillOpacity))
            )
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(DroppyAnimation.hoverQuick, value: configuration.isPressed)
            .animation(DroppyAnimation.hoverQuick, value: isHovering)
            .contentShape(Circle())
            .onHover { isHovering = $0 }
    }
}

/// Crisp vector floppy-disk save glyph rendered with even-odd cutouts to match
/// SF Symbol visual weight and foreground inheritance.
private struct FloppyDiskIcon: View {
    var body: some View {
        FloppyDiskShape()
            .fill(style: FillStyle(eoFill: true))
            .aspectRatio(1, contentMode: .fit)
    }
}

private struct FloppyDiskShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let r = min(w, h) * 0.14

        var path = Path()

        // Outer disk silhouette with chamfered top-right corner
        let left = rect.minX + w * 0.06
        let right = rect.maxX - w * 0.06
        let top = rect.minY + h * 0.06
        let bottom = rect.maxY - h * 0.06
        let bevel = w * 0.22

        path.move(to: CGPoint(x: left + r, y: top))
        path.addLine(to: CGPoint(x: right - bevel, y: top))
        path.addLine(to: CGPoint(x: right, y: top + bevel))
        path.addLine(to: CGPoint(x: right, y: bottom - r))
        path.addQuadCurve(to: CGPoint(x: right - r, y: bottom), control: CGPoint(x: right, y: bottom))
        path.addLine(to: CGPoint(x: left + r, y: bottom))
        path.addQuadCurve(to: CGPoint(x: left, y: bottom - r), control: CGPoint(x: left, y: bottom))
        path.addLine(to: CGPoint(x: left, y: top + r))
        path.addQuadCurve(to: CGPoint(x: left + r, y: top), control: CGPoint(x: left, y: top))
        path.closeSubpath()

        // Cutout 1: top sliding shutter slot
        let shutterRect = CGRect(
            x: rect.minX + w * 0.25,
            y: rect.minY + h * 0.15,
            width: w * 0.42,
            height: h * 0.24
        )
        path.addRoundedRect(in: shutterRect, cornerSize: CGSize(width: w * 0.05, height: h * 0.05))

        // Cutout 2: bottom label area
        let labelRect = CGRect(
            x: rect.minX + w * 0.23,
            y: rect.minY + h * 0.54,
            width: w * 0.54,
            height: h * 0.30
        )
        path.addRoundedRect(in: labelRect, cornerSize: CGSize(width: w * 0.06, height: h * 0.06))

        return path
    }
}

private extension View {
    /// Applies native-matching row insets on macOS 14 (legacy cards) and gentle
    /// breathing room inside macOS 15+ grouped Form rows without double-padding.
    @ViewBuilder
    func prestoSettingsRowInsets(extraVertical: CGFloat = 0) -> some View {
        if #available(macOS 15.0, *) {
            padding(.vertical, extraVertical)
        } else {
            padding(.horizontal, DroppySettingsLayoutMetrics.rowPadding)
                .padding(.vertical, DroppySettingsLayoutMetrics.rowVerticalPadding + extraVertical)
        }
    }
}

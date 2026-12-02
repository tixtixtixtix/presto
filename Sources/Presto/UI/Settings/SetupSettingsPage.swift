//
//  SetupSettingsPage.swift
//  Presto
//

import DroppyKit
import SwiftUI

/// Setup sub-page: 3-step onboarding checklist, preferred music service picker,
/// and manual Apple Shortcuts guide.
struct SetupSettingsPage: View {
    @ObservedObject var engine: SongRecognitionEngine
    let setupStatus: SettingsSetupStatusModel
    let showsInlineBackButton: Bool
    let onBack: () -> Void
    let onTestRecognition: () -> Void

    private var isShortcutStepComplete: Bool {
        setupStatus.isShortcutStepComplete(for: engine)
    }

    var body: some View {
        if showsInlineBackButton {
            DropletSettingsSection {
                PrestoLiquidBackButton(action: onBack)
            } content: {
                setupChecklistCard
            }
        } else {
            setupChecklistCard
        }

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
                    action: { engine.setMusicService($0) }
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
                        text: "Return here and click the refresh button above. Presto automatically fetches album art and opens matched tracks in your chosen music service."
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .prestoSettingsRowInsets(extraVertical: 3)

                DropletControlRow(
                    title: "Apple Shortcuts",
                    infoTip: "Open the macOS Shortcuts app to create or inspect your recognition shortcut."
                ) {
                    PrestoSettingsActionButton(title: "Open Shortcuts", systemImage: "square.2.layers.3d") {
                        _ = engine.openShortcutsApp()
                    }
                }
            }
        }
    }

    private var setupChecklistCard: some View {
        DropletSettingsCard {
            HStack(spacing: 10) {
                Text("Setup")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                PrestoSetupStatusBadge(
                    isCheckingInitial: engine.provider == .appleShortcuts && engine.isCheckingShortcut && !engine.hasCheckedShortcut,
                    completedStepCount: setupStatus.completedStepCount(for: engine)
                )
            }
            .prestoSettingsRowInsets(extraVertical: 2)

            VStack(alignment: .leading, spacing: 6) {
                PrestoSetupStepRow(
                    completed: isShortcutStepComplete,
                    title: "Add shortcut",
                    infoTip: "Generates and signs the \"\(engine.shortcutName)\" shortcut through Apple's signing service so Apple Shortcuts can import it cleanly."
                ) {
                    if engine.provider == .appleShortcuts {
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
                            .buttonStyle(PrestoSettingsButtonStyle.pill())
                            .disabled(engine.isInstallingShortcut)

                            Button {
                                engine.refreshShortcutStatus()
                            } label: {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(PrestoSettingsButtonStyle.circle())
                            .disabled(engine.isCheckingShortcut || engine.isInstallingShortcut)
                            .help("Check shortcut installation")
                            .accessibilityLabel("Check shortcut installation")
                        }
                    } else {
                        Text("Apple Shortcuts only")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if engine.provider == .appleShortcuts, let installError = engine.shortcutInstallError, !isShortcutStepComplete {
                    Text(verbatim: installError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.leading, 32)
                }
            }
            .prestoSettingsRowInsets(extraVertical: 3)

            PrestoSetupStepRow(
                completed: setupStatus.isAudioPermissionStepComplete(for: engine),
                title: "Audio access",
                infoTip: "Required for Apple ShazamKit (Microphone or Screen and system audio). Apple Shortcuts listens directly through your Mac's default microphone."
            ) {
                setupPermissionsStepButton
            }
            .prestoSettingsRowInsets(extraVertical: 3)

            PrestoSetupStepRow(
                completed: engine.lastMatchedSong != nil,
                title: "Test",
                infoTip: "Play any song aloud or on your Mac, then run a live test scan to watch the notch pill identify it."
            ) {
                HStack(spacing: 8) {
                    liveTestInlineStatus

                    if engine.state.isListening {
                        PrestoSettingsActionButton(title: "Stop", systemImage: "stop.fill", symbolSize: 11) {
                            engine.cancelListening()
                        }
                    } else {
                        PrestoSettingsActionButton(title: "Test", systemImage: "play.fill", symbolSize: 11) {
                            onTestRecognition()
                        }
                        .disabled(engine.provider == .appleShortcuts && !engine.isShortcutInstalled)
                    }
                }
            }
            .prestoSettingsRowInsets(extraVertical: 3)
        }
    }

    @ViewBuilder
    private var setupPermissionsStepButton: some View {
        if engine.provider == .appleShortcuts {
            Text("ShazamKit only")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if setupStatus.isAudioPermissionReady {
            PrestoSettingsActionButton(title: "Check", systemImage: "checkmark.shield.fill") {
                setupStatus.refreshPermissions(from: engine)
            }
        } else if setupStatus.microphoneStatus == .notDetermined || setupStatus.systemAudioStatus == .notDetermined {
            let targetMode: AudioInputMode = (setupStatus.microphoneStatus == .notDetermined) ? .microphone : .systemAudio
            PrestoSettingsActionButton(title: "Allow", systemImage: "hand.raised.fill") {
                Task { @MainActor in
                    let updated = await engine.requestPermission(for: targetMode)
                    setupStatus.updateStatus(updated, for: targetMode)
                }
            }
        } else {
            PrestoSettingsActionButton(title: "Settings", systemImage: "gearshape.fill") {
                engine.openSystemSettings(for: .microphone)
            }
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
}

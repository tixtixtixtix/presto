//
//  InputSettingsPage.swift
//  Presto
//

import DroppyKit
import SwiftUI

/// Input sub-page: default audio input mode picker and hardware microphone selector.
struct InputSettingsPage: View {
    @ObservedObject var engine: SongRecognitionEngine
    let showsInlineBackButton: Bool
    let onBack: () -> Void

    private var systemDefaultMicrophoneName: String? {
        engine.availableMicrophones.first(where: { $0.isDefault })?.name
    }

    var body: some View {
        DropletSettingsSection {
            PrestoSectionHeader(
                title: "Input",
                showsInlineBackButton: showsInlineBackButton,
                onBack: onBack
            )
        } content: {
            DropletSettingsCard {
                settingsUnifiedPickerRow(
                    title: "Audio input mode",
                    subtitle: "Applies to Apple ShazamKit only. Apple Shortcuts always listens through your Mac's default microphone.",
                    options: AudioInputMode.allCases,
                    accessibilityLabel: "Audio input mode",
                    groupPosition: .only,
                    isSelected: { $0 == engine.inputMode },
                    action: { engine.setInputMode($0, restartIfActive: false) }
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
                if engine.provider == .appleShortcuts {
                    Text("Applies to Apple ShazamKit only. Apple Shortcuts always uses your Mac's default microphone.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if engine.inputMode == .systemAudio {
                    Text("Used when audio input mode is set to Microphone.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } content: {
            DropletSettingsCard {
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
                    .buttonStyle(PrestoSettingsButtonStyle.circle())
                    .help("Refresh microphones")
                    .accessibilityLabel("Refresh microphones")
                }
                .prestoSettingsRowInsets(extraVertical: 2)

                PrestoMicrophoneSelectionRow(
                    title: "System default",
                    subtitle: systemDefaultMicrophoneName.map { "Follows macOS · \($0)" } ?? "Follows macOS Sound settings",
                    systemImage: "mic.fill",
                    isSelected: engine.selectedMicrophoneUID == nil
                ) {
                    engine.selectMicrophone(uid: nil)
                }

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

                        PrestoSealCheckmark(size: 16)
                    }
                    .prestoSettingsRowInsets(extraVertical: 2)
                }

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
}

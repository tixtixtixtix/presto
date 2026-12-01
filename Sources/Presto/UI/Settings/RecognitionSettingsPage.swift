//
//  RecognitionSettingsPage.swift
//  Presto
//

@_weakLinked import DroppyKit
import SwiftUI

/// Recognition sub-page: recognition provider switcher and Apple Shortcuts name editor.
struct RecognitionSettingsPage: View {
    @ObservedObject var engine: SongRecognitionEngine
    let showsInlineBackButton: Bool
    let onBack: () -> Void

    @State private var shortcutNameDraft: String = RecognitionProvider.defaultShortcutName
    @State private var justSavedShortcutName = false
    @State private var savedFeedbackTask: Task<Void, Never>?
    @FocusState private var isShortcutFieldFocused: Bool

    var body: some View {
        DropletSettingsSection {
            PrestoSectionHeader(
                title: "Recognition",
                showsInlineBackButton: showsInlineBackButton,
                onBack: onBack
            )
        } content: {
            DropletSettingsCard {
                settingsUnifiedPickerRow(
                    title: "Recognition service",
                    subtitle: engine.provider.summary,
                    options: RecognitionProvider.allCases,
                    accessibilityLabel: "Recognition service",
                    groupPosition: .only,
                    isSelected: { $0 == engine.provider },
                    action: { engine.setProvider($0) }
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
                            .onSubmit { commitShortcutName() }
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
                            .buttonStyle(PrestoSettingsButtonStyle.pill(height: 30))
                            .fixedSize()
                            .accessibilityLabel("Save shortcut name")
                        }
                    }
                    .prestoSettingsRowInsets(extraVertical: 3)
                }
            }
        }
        .onAppear {
            shortcutNameDraft = engine.shortcutName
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
    }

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
}

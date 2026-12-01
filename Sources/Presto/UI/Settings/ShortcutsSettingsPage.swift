//
//  ShortcutsSettingsPage.swift
//  Presto
//

@_weakLinked import DroppyKit
import SwiftUI

/// Shortcuts sub-page: displays the currently bound global shortcut and opens
/// Droppy's Shortcuts page to configure it.
struct ShortcutsSettingsPage: View {
    let currentShortcut: DropletKeyboardShortcut?
    let showsInlineBackButton: Bool
    let onBack: () -> Void
    let onOpenShortcuts: () -> Void

    var body: some View {
        DropletSettingsSection {
            PrestoSectionHeader(
                title: "Shortcuts",
                showsInlineBackButton: showsInlineBackButton,
                onBack: onBack
            )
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
                        ShortcutKeybindBadge(shortcut: currentShortcut)
                        PrestoSettingsActionButton(
                            title: "Configure…",
                            systemImage: "command",
                            symbolSize: 11.5,
                            action: onOpenShortcuts
                        )
                    }
                }
                .prestoSettingsRowInsets(extraVertical: 3)
            }
        }
    }
}

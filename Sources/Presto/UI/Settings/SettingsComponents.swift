//
//  SettingsComponents.swift
//  Presto
//

import DroppyKit
import SwiftUI

/// Optional harness inline back header shared across the 4 Settings sub-pages.
struct PrestoSectionHeader: View {
    let title: LocalizedStringKey
    let showsInlineBackButton: Bool
    let onBack: () -> Void

    var body: some View {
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
}

/// Green filled seal checkmark reused across Setup steps, completion badges,
/// and selected microphone rows.
struct PrestoSealCheckmark: View {
    var size: CGFloat = 17

    var body: some View {
        Image(systemName: "checkmark.seal.fill")
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(.green)
            .symbolRenderingMode(.monochrome)
    }
}

/// Checklist step row with leading completion seal, title + info tip, and trailing control.
struct PrestoSetupStepRow<Trailing: View>: View {
    let completed: Bool
    let title: LocalizedStringKey
    let infoTip: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if completed {
                    PrestoSealCheckmark(size: 18)
                } else {
                    Image(systemName: "checkmark.seal")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.secondary.opacity(0.55))
                }
            }
            .frame(width: 22, alignment: .center)
            .contentTransition(.symbolEffect(.replace))

            HStack(spacing: 6) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                SettingsInfoTip(infoTip)
            }

            Spacer(minLength: 12)

            trailing()
        }
    }
}

/// Compact pill button with an SF Symbol and sentence-case title used across Settings rows.
struct PrestoSettingsActionButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    var symbolSize: CGFloat = 12
    var height: CGFloat = 28
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: symbolSize, weight: .semibold))
                Text(title)
            }
        }
        .buttonStyle(PrestoSettingsButtonStyle.pill(height: height))
    }
}

/// Setup completion badge shared between the main screen's Setup row and the Setup card header.
struct PrestoSetupStatusBadge: View {
    let isCheckingInitial: Bool
    let completedStepCount: Int
    var totalStepCount: Int = SettingsSetupStatusModel.totalStepCount

    var body: some View {
        if isCheckingInitial {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking…")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        } else if completedStepCount >= totalStepCount {
            HStack(spacing: 6) {
                PrestoSealCheckmark(size: 17)
                Text("Done")
                    .font(.body)
                    .foregroundStyle(.primary)
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("\(completedStepCount) of \(totalStepCount)")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }
}

/// Native 36pt circular Liquid Glass back button fallback for standalone harnesses
/// that do not supply `DropletSettingsPageOpener`.
struct PrestoLiquidBackButton: View {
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
struct PrestoSettingsNavigationRow<Trailing: View>: View {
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
struct PrestoMicrophoneSelectionRow: View {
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
                    PrestoSealCheckmark(size: 16)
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
struct ShortcutKeybindBadge: View {
    let shortcut: DropletKeyboardShortcut?

    var body: some View {
        Group {
            if let shortcut {
                let tokens = KeyboardShortcutFormatter.tokens(for: shortcut)
                HStack(spacing: 3) {
                    ForEach(0..<tokens.count, id: \.self) { index in
                        Text(verbatim: tokens[index])
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary)
                    }
                }
                .accessibilityLabel("Current shortcut \(KeyboardShortcutFormatter.string(for: shortcut))")
            } else {
                Text("Not set")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("No shortcut set")
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background(
            Capsule(style: .circular)
                .fill(AdaptiveColors.overlayAuto(shortcut != nil ? 0.08 : 0.05))
        )
        .fixedSize()
    }
}

/// Unified pill and circle button style for Presto's Settings rows.
struct PrestoSettingsButtonStyle: ButtonStyle {
    enum ShapeKind {
        case pill(height: CGFloat, horizontalPadding: CGFloat)
        case circle(diameter: CGFloat)
    }

    let shapeKind: ShapeKind

    static func pill(height: CGFloat = 28, horizontalPadding: CGFloat = 13) -> Self {
        Self(shapeKind: .pill(height: height, horizontalPadding: horizontalPadding))
    }

    static func circle(diameter: CGFloat = 28) -> Self {
        Self(shapeKind: .circle(diameter: diameter))
    }

    func makeBody(configuration: Configuration) -> some View {
        Content(configuration: configuration, shapeKind: shapeKind)
    }

    private struct Content: View {
        let configuration: ButtonStyleConfiguration
        let shapeKind: ShapeKind

        @State private var isHovering = false
        @Environment(\.isEnabled) private var isEnabled

        private var fillOpacity: Double {
            if !isEnabled { return 0.05 }
            if configuration.isPressed { return 0.20 }
            if isHovering { return 0.15 }
            return 0.10
        }

        private var foreground: Color {
            isEnabled ? AdaptiveColors.primaryTextAuto : AdaptiveColors.secondaryTextAuto.opacity(0.6)
        }

        var body: some View {
            Group {
                switch shapeKind {
                case .pill(let height, let horizontalPadding):
                    configuration.label
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(foreground)
                        .padding(.horizontal, horizontalPadding)
                        .frame(height: height)
                        .background(Capsule(style: .circular).fill(AdaptiveColors.overlayAuto(fillOpacity)))
                        .fixedSize()
                        .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
                        .contentShape(Capsule(style: .circular))
                case .circle(let diameter):
                    configuration.label
                        .foregroundStyle(foreground)
                        .frame(width: diameter, height: diameter)
                        .background(Circle().fill(AdaptiveColors.overlayAuto(fillOpacity)))
                        .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
                        .contentShape(Circle())
                }
            }
            .animation(DroppyAnimation.hoverQuick, value: configuration.isPressed)
            .animation(DroppyAnimation.hoverQuick, value: isHovering)
            .onHover { isHovering = $0 }
        }
    }
}

/// Crisp vector floppy-disk save glyph rendered with even-odd cutouts to match
/// SF Symbol visual weight and foreground inheritance.
struct FloppyDiskIcon: View {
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
        let left = rect.minX + w * 0.06
        let right = rect.maxX - w * 0.06
        let top = rect.minY + h * 0.06
        let bottom = rect.maxY - h * 0.06
        let bevel = w * 0.22

        var path = Path()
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

        path.addRoundedRect(
            in: CGRect(x: rect.minX + w * 0.25, y: rect.minY + h * 0.15, width: w * 0.42, height: h * 0.24),
            cornerSize: CGSize(width: w * 0.05, height: h * 0.05)
        )
        path.addRoundedRect(
            in: CGRect(x: rect.minX + w * 0.23, y: rect.minY + h * 0.54, width: w * 0.54, height: h * 0.30),
            cornerSize: CGSize(width: w * 0.06, height: h * 0.06)
        )
        return path
    }
}

extension View {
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

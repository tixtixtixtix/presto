//
//  RecognitionPillView.swift
//  Presto
//

import DroppyKit
import SwiftUI

/// Interactive notch / Dynamic Island pill surface presenting Presto's
/// recognition states: compact Listening pill, expanded Match Found pill
/// with concentric Dynamic Island artwork, and compact No Match / Error pill.
struct RecognitionPillView: View {
    private static let matchedArtworkSide: CGFloat = 88
    private static let matchedArtworkInset: CGFloat = 2
    /// Host expanded shelf edge inset (14.5pt) plus `matchedArtworkInset` (2pt).
    private static let matchedTotalShellInset: CGFloat = 14.5 + matchedArtworkInset

    @ObservedObject var engine: SongRecognitionEngine
    let context: ExpandedSurfaceContext
    var shellCornerRadius: CGFloat?
    let onDismiss: () -> Void
    let onOpenSettings: () -> Void

    private var matchedArtworkCornerRadius: CGFloat {
        let outerRadius = shellCornerRadius ?? (
            context.surface == .builtInNotch
                ? DroppyShellMetrics.expandedShelfCornerRadius
                : DroppyShellMetrics.expandedIslandCornerRadius
        )
        let concentric = outerRadius - Self.matchedTotalShellInset
        return min(max(concentric, DroppyRadius.medium), Self.matchedArtworkSide * 0.30)
    }

    var body: some View {
        ExpandedSurfaceBox(context: context) {
            ZStack {
                switch engine.state {
                case .idle:
                    idlePill
                        .transition(DroppyTransition.element)
                case .listening:
                    listeningPill
                        .transition(DroppyTransition.element)
                case .matched(let song):
                    matchedPill(song: song)
                        .transition(DroppyTransition.element)
                case .noMatch:
                    noMatchPill
                        .transition(DroppyTransition.element)
                case .error(let error):
                    errorPill(error: error)
                        .transition(DroppyTransition.element)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .animation(DroppyAnimation.state, value: engine.state)
        }
    }

    // MARK: - Listening State (Compact Pill)

    private var listeningPill: some View {
        HStack(spacing: DroppySpacing.md) {
            RecognitionBadgeView(diameter: 42, symbolName: "waveform")

            HStack(spacing: DroppySpacing.sm) {
                Text("Listening...")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                    .lineLimit(1)

                sourceDetailControl
            }
            .layoutPriority(1)

            Spacer(minLength: DroppySpacing.xs)

            HStack(spacing: DroppySpacing.md) {
                if engine.provider == .shazamKit {
                    LiveAudioWaveformView(
                        meterState: engine.waveformState,
                        tint: PrestoPalette.blue,
                        barWidth: 3,
                        barSpacing: 2.5,
                        minBarHeight: 3,
                        maxBarHeight: 40
                    )
                } else {
                    AmbientListeningWaveformView(
                        tint: PrestoPalette.blue,
                        barWidth: 3,
                        barSpacing: 2.5,
                        minBarHeight: 3,
                        maxBarHeight: 40
                    )
                }

                cancelCircleButton(tone: .accent(PrestoPalette.blue)) {
                    engine.cancelListening()
                    onDismiss()
                }
            }
        }
        .padding(.horizontal, DroppySpacing.md)
        .padding(.vertical, DroppySpacing.sm)
    }

    // MARK: - Match Found State (Expanded Pill)

    private func matchedPill(song: MatchedSong) -> some View {
        HStack(spacing: DroppySpacing.mdl) {
            AlbumArtworkView(
                url: song.artworkURL,
                side: Self.matchedArtworkSide,
                cornerRadius: matchedArtworkCornerRadius
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: song.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(verbatim: song.artist)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: DroppySpacing.xsm) {
                copyCircleButton(song: song)

                if engine.canOpenSong(song) {
                    openTrackButton(song: song)
                }

                cancelCircleButton(tone: .neutral) {
                    engine.resetToIdle()
                    onDismiss()
                }
            }
        }
        .padding(.leading, Self.matchedArtworkInset)
        .padding(.trailing, DroppySpacing.sm)
        .padding(.vertical, Self.matchedArtworkInset)
    }

    // MARK: - Status Pills (No Match, Error, Idle)

    private var noMatchPill: some View {
        statusPillShell(
            badgeDiameter: 40,
            isMuted: true,
            symbol: "waveform.slash",
            title: "No match found",
            titleFont: .system(size: 14, weight: .medium)
        ) {
            sourceDetailControl
        } trailing: {
            retryAndDismissControls
        }
    }

    private func errorPill(error: RecognitionError) -> some View {
        statusPillShell(
            badgeDiameter: 40,
            isMuted: true,
            symbol: error.symbolName,
            title: error.title,
            titleFont: .system(size: 13.5, weight: .semibold)
        ) {
            HStack(spacing: DroppySpacing.xsm) {
                if error.offersOpenShortcutsApp {
                    compactActionButton(
                        title: engine.isInstallingShortcut ? "Installing…" : "Install shortcut",
                        systemImage: "square.and.arrow.down",
                        tone: .accent(PrestoPalette.blue)
                    ) {
                        engine.installShortcut()
                    }
                    compactActionButton(title: "Setup guide", systemImage: "book", tone: .neutral) {
                        onDismiss()
                        onOpenSettings()
                    }
                } else if error.offersSwitchToShortcuts {
                    compactActionButton(
                        title: "Use Shortcuts",
                        systemImage: "square.2.layers.3d",
                        tone: .accent(PrestoPalette.blue)
                    ) {
                        engine.switchToAppleShortcuts(startListeningIfReady: true)
                    }
                    compactActionButton(title: "Settings", systemImage: "gearshape", tone: .neutral) {
                        onDismiss()
                        onOpenSettings()
                    }
                } else if error.opensDropletSettings {
                    compactActionButton(
                        title: "Open settings",
                        systemImage: "gearshape",
                        tone: .accent(PrestoPalette.blue)
                    ) {
                        onDismiss()
                        onOpenSettings()
                    }
                    if engine.provider == .shazamKit {
                        inputModeToggleButton
                    }
                } else if let permission = error.permissionToOpen {
                    compactActionButton(
                        title: "Open System Settings",
                        systemImage: "gearshape",
                        tone: .accent(PrestoPalette.blue)
                    ) {
                        engine.openSystemSettings(for: permission)
                    }
                    if engine.provider == .shazamKit {
                        inputModeToggleButton
                    }
                } else {
                    Text(verbatim: error.message)
                        .font(.system(size: 11))
                        .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(error.message)
                    if engine.provider == .shazamKit {
                        inputModeToggleButton
                    }
                }
            }
        } trailing: {
            if error.offersSwitchToShortcuts {
                cancelCircleButton(tone: .neutral) {
                    engine.resetToIdle()
                    onDismiss()
                }
            } else {
                retryAndDismissControls
            }
        }
    }

    private var idlePill: some View {
        statusPillShell(
            badgeDiameter: 42,
            isMuted: false,
            symbol: "waveform",
            title: "Identify a song",
            titleFont: .system(size: 15, weight: .medium)
        ) {
            sourceDetailControl
        } trailing: {
            Button {
                engine.startListening()
            } label: {
                Label("Listen", systemImage: "waveform")
            }
            .buttonStyle(DroppyWashPillButtonStyle(height: DroppyWashSize.solo, tone: .accent(PrestoPalette.blue)))

            cancelCircleButton(tone: .neutral, action: onDismiss)
        }
    }

    private func statusPillShell<Detail: View, Trailing: View>(
        badgeDiameter: CGFloat,
        isMuted: Bool,
        symbol: String,
        title: String,
        titleFont: Font,
        @ViewBuilder detail: () -> Detail,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: DroppySpacing.md) {
            RecognitionBadgeView(diameter: badgeDiameter, isMuted: isMuted, symbolName: symbol)

            VStack(alignment: .leading, spacing: DroppySpacing.xs) {
                Text(verbatim: title)
                    .font(titleFont)
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                    .lineLimit(1)
                detail()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: DroppySpacing.sm) {
                trailing()
            }
        }
        .padding(.horizontal, DroppySpacing.md)
        .padding(.vertical, DroppySpacing.sm)
    }

    @ViewBuilder
    private var retryAndDismissControls: some View {
        Button {
            engine.startListening()
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(DroppyWashCircleButtonStyle(diameter: DroppyWashSize.solo, tone: .accent(PrestoPalette.blue)))
        .help("Try again")
        .accessibilityLabel("Retry song recognition")

        cancelCircleButton(tone: .neutral) {
            engine.resetToIdle()
            onDismiss()
        }
    }

    // MARK: - Droppy Wash Controls

    @ViewBuilder
    private var sourceDetailControl: some View {
        if engine.provider == .shazamKit {
            inputModeToggleButton
        } else {
            shortcutsMicPill
        }
    }

    private var shortcutsMicPill: some View {
        Button {} label: {
            HStack(spacing: DroppySpacing.xs) {
                Image(systemName: AudioInputMode.microphone.systemImage)
                Text(verbatim: AudioInputMode.microphone.shortTitle)
            }
        }
        .buttonStyle(DroppyWashPillButtonStyle(height: DroppyWashSize.row, tone: .neutral))
        .disabled(true)
        .help("Apple Shortcuts always listens through your Mac's microphone. Input choice applies to Apple ShazamKit only.")
        .accessibilityLabel("Audio input: Microphone. Input choice applies to Apple ShazamKit only.")
    }

    private var inputModeToggleButton: some View {
        Button {
            withAnimation(DroppyAnimation.state) {
                engine.toggleInputMode(restartIfActive: true)
            }
        } label: {
            HStack(spacing: DroppySpacing.xs) {
                Image(systemName: engine.inputMode.systemImage)
                    .contentTransition(.symbolEffect(.replace))
                Text(verbatim: engine.inputMode.shortTitle)
            }
        }
        .buttonStyle(DroppyWashPillButtonStyle(height: DroppyWashSize.row, tone: .neutral))
        .help("Switch to \(engine.inputMode.toggled.title)")
        .accessibilityLabel("Audio input: \(engine.inputMode.title). Switch to \(engine.inputMode.toggled.title)")
    }

    private func copyCircleButton(song: MatchedSong) -> some View {
        let copied = engine.isCopied(song)
        return Button {
            withAnimation(DroppyAnimation.state) {
                _ = engine.copySong(song)
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(
            DroppyWashCircleButtonStyle(
                diameter: DroppyWashSize.solo,
                tone: copied ? .accent(.green) : .neutral
            )
        )
        .help(copied ? "Copied" : "Copy \"\(song.copyString)\"")
        .accessibilityLabel(copied ? "Copied" : "Copy \(song.copyString)")
    }

    private func openTrackButton(song: MatchedSong) -> some View {
        Button {
            engine.openSong(song)
        } label: {
            HStack(spacing: DroppySpacing.xs) {
                Image(systemName: "arrow.up.right")
                Text("Open")
            }
        }
        .buttonStyle(DroppyWashPillButtonStyle(height: DroppyWashSize.solo, tone: .accent(PrestoPalette.blue)))
        .help("Open \(song.title) in \(engine.musicService.title)")
        .accessibilityLabel("Open \(song.title) by \(song.artist) in \(engine.musicService.title)")
    }

    private func compactActionButton(
        title: String,
        systemImage: String,
        tone: DroppyWashTone,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            withAnimation(DroppyAnimation.state) {
                action()
            }
        } label: {
            HStack(spacing: DroppySpacing.xs) {
                Image(systemName: systemImage)
                    .contentTransition(.symbolEffect(.replace))
                Text(verbatim: title)
            }
        }
        .buttonStyle(DroppyWashPillButtonStyle(height: DroppyWashSize.row, tone: tone))
    }

    private func cancelCircleButton(
        tone: DroppyWashTone,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
        }
        .buttonStyle(DroppyWashCircleButtonStyle(diameter: DroppyWashSize.solo, tone: tone))
        .help("Dismiss")
        .accessibilityLabel("Dismiss song recognition")
    }
}

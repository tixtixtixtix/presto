//
//  RecognitionPillView.swift
//  Presto
//

@_weakLinked import DroppyKit
import SwiftUI

/// Interactive notch / Dynamic Island pill surface presenting Presto's
/// recognition states: compact Listening pill, expanded Match Found pill,
/// and compact No Match / Error pill.
struct RecognitionPillView: View {
    @ObservedObject var engine: SongRecognitionEngine
    let context: ExpandedSurfaceContext
    let onDismiss: () -> Void
    let onOpenSettings: () -> Void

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
            .padding(.horizontal, DroppySpacing.md)
            .padding(.vertical, DroppySpacing.sm)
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

                inputModeToggleButton
            }
            .layoutPriority(1)

            Spacer(minLength: DroppySpacing.xs)

            HStack(spacing: DroppySpacing.md) {
                LiveAudioWaveformView(
                    levels: engine.waveformLevels,
                    tint: PrestoPalette.blue,
                    barWidth: 3,
                    barSpacing: 2.5,
                    minBarHeight: 3,
                    maxBarHeight: 20
                )

                cancelCircleButton(tone: .accent(PrestoPalette.blue)) {
                    engine.cancelListening()
                    onDismiss()
                }
            }
        }
    }

    // MARK: - Match Found State (Expanded Pill)

    private func matchedPill(song: MatchedSong) -> some View {
        HStack(spacing: DroppySpacing.md) {
            AlbumArtworkView(url: song.artworkURL, side: 68, cornerRadius: DroppyRadius.medium)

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
    }

    // MARK: - No Match State (Compact Pill)

    private var noMatchPill: some View {
        HStack(spacing: DroppySpacing.md) {
            RecognitionBadgeView(diameter: 40, isMuted: true, symbolName: "waveform.slash")

            VStack(alignment: .leading, spacing: DroppySpacing.xs) {
                Text("No match found")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                    .lineLimit(1)

                inputModeToggleButton
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: DroppySpacing.sm) {
                retryCircleButton
                cancelCircleButton(tone: .neutral) {
                    engine.resetToIdle()
                    onDismiss()
                }
            }
        }
    }

    // MARK: - Error State (Compact Pill)

    private func errorPill(error: RecognitionError) -> some View {
        HStack(spacing: DroppySpacing.md) {
            RecognitionBadgeView(diameter: 40, isMuted: true, symbolName: error.symbolName)

            VStack(alignment: .leading, spacing: DroppySpacing.xs) {
                Text(verbatim: error.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                    .lineLimit(1)

                HStack(spacing: DroppySpacing.xsm) {
                    if error.offersOpenShortcutsApp {
                        compactActionButton(
                            title: engine.isInstallingShortcut ? "Installing…" : "Install shortcut",
                            systemImage: "square.and.arrow.down",
                            tone: .accent(PrestoPalette.blue)
                        ) {
                            engine.installShortcut()
                        }

                        compactActionButton(
                            title: "Setup guide",
                            systemImage: "book",
                            tone: .neutral
                        ) {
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

                        inputModeToggleButton
                    } else if let permission = error.permissionToOpen {
                        compactActionButton(
                            title: "Open System Settings",
                            systemImage: "gearshape",
                            tone: .accent(PrestoPalette.blue)
                        ) {
                            engine.openSystemSettings(for: permission)
                        }

                        inputModeToggleButton
                    } else {
                        Text(verbatim: error.message)
                            .font(.system(size: 11))
                            .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(error.message)

                        inputModeToggleButton
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: DroppySpacing.sm) {
                retryCircleButton
                cancelCircleButton(tone: .neutral) {
                    engine.resetToIdle()
                    onDismiss()
                }
            }
        }
    }

    // MARK: - Idle Pill

    private var idlePill: some View {
        HStack(spacing: DroppySpacing.md) {
            RecognitionBadgeView(diameter: 42, symbolName: "waveform")

            VStack(alignment: .leading, spacing: DroppySpacing.xs) {
                Text("Identify a song")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                    .lineLimit(1)

                inputModeToggleButton
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: DroppySpacing.sm) {
                Button {
                    engine.startListening()
                } label: {
                    Label("Listen", systemImage: "waveform")
                }
                .buttonStyle(
                    DroppyWashPillButtonStyle(
                        height: DroppyWashSize.solo,
                        tone: .accent(PrestoPalette.blue)
                    )
                )

                cancelCircleButton(tone: .neutral) {
                    onDismiss()
                }
            }
        }
    }

    // MARK: - Droppy Wash Controls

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
        .buttonStyle(
            DroppyWashPillButtonStyle(
                height: DroppyWashSize.row,
                tone: .neutral
            )
        )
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
        .buttonStyle(
            DroppyWashPillButtonStyle(
                height: DroppyWashSize.solo,
                tone: .accent(PrestoPalette.blue)
            )
        )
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
        .buttonStyle(
            DroppyWashPillButtonStyle(
                height: DroppyWashSize.row,
                tone: tone
            )
        )
    }

    private var retryCircleButton: some View {
        Button {
            engine.startListening()
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(
            DroppyWashCircleButtonStyle(
                diameter: DroppyWashSize.solo,
                tone: .accent(PrestoPalette.blue)
            )
        )
        .help("Try again")
        .accessibilityLabel("Retry song recognition")
    }

    private func cancelCircleButton(
        tone: DroppyWashTone,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
        }
        .buttonStyle(
            DroppyWashCircleButtonStyle(
                diameter: DroppyWashSize.solo,
                tone: tone
            )
        )
        .help("Dismiss")
        .accessibilityLabel("Dismiss song recognition")
    }
}

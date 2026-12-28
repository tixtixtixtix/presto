//
//  PrestoMenuBarView.swift
//  Presto
//

import DroppyKit
import SwiftUI

/// Command Center detail content for Presto's menu bar extra tile.
struct PrestoMenuBarView: View {
    @ObservedObject var engine: SongRecognitionEngine
    let onStartInPill: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DroppySpacing.smd) {
            HStack(spacing: DroppySpacing.sm) {
                RecognitionBadgeView(diameter: 28, symbolName: "waveform")

                VStack(alignment: .leading, spacing: 1) {
                    Text(engine.state.isListening ? "Listening..." : "Song recognition")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AdaptiveColors.primaryTextAuto)
                        .lineLimit(1)
                    Text(verbatim: engine.provider == .shazamKit ? engine.inputMode.title : "Apple Shortcuts · Mic")
                        .font(.system(size: 11))
                        .foregroundStyle(AdaptiveColors.secondaryTextAuto)
                        .lineLimit(1)
                }

                Spacer(minLength: DroppySpacing.sm)

                if engine.state.isListening {
                    Button("Stop") {
                        engine.cancelListening()
                    }
                    .controlSize(.small)
                } else if case .error(let error) = engine.state, error.offersSwitchToShortcuts {
                    Button("Use Shortcuts") {
                        engine.switchToAppleShortcuts(startListeningIfReady: false)
                    }
                    .controlSize(.small)
                } else if engine.needsShortcutSetup {
                    Button("Set up") {
                        onOpenSettings()
                    }
                    .controlSize(.small)
                } else {
                    Button("Listen") {
                        onStartInPill()
                    }
                    .controlSize(.small)
                }
            }

            if engine.state.isListening {
                HStack(spacing: DroppySpacing.sm) {
                    if engine.provider == .shazamKit {
                        LiveAudioWaveformView(
                            meterState: engine.waveformState,
                            tint: PrestoPalette.blue,
                            barWidth: 3,
                            barSpacing: 2.5,
                            minBarHeight: 3,
                            maxBarHeight: 32
                        )
                        Spacer(minLength: 0)
                        Button {
                            withAnimation(DroppyAnimation.state) {
                                engine.toggleInputMode(restartIfActive: true)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: engine.inputMode.toggled.systemImage)
                                    .contentTransition(.symbolEffect(.replace))
                                Text(verbatim: engine.inputMode.toggled.shortTitle)
                            }
                            .font(.system(size: 11, weight: .medium))
                        }
                        .controlSize(.mini)
                    } else {
                        AmbientListeningWaveformView(
                            tint: PrestoPalette.blue,
                            barWidth: 3,
                            barSpacing: 2.5,
                            minBarHeight: 3,
                            maxBarHeight: 32
                        )
                        Spacer(minLength: 0)
                        Text("Listening via Apple Shortcuts...")
                            .font(.system(size: 11))
                            .foregroundStyle(AdaptiveColors.secondaryTextAuto)
                            .lineLimit(1)
                    }
                }
            }

            if let song = engine.state.matchedSong ?? engine.lastMatchedSong {
                HStack(spacing: DroppySpacing.sm) {
                    AlbumArtworkView(url: song.artworkURL, side: 38, cornerRadius: DroppyRadius.small)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: song.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(AdaptiveColors.primaryTextAuto)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(verbatim: song.artist)
                            .font(.system(size: 11))
                            .foregroundStyle(AdaptiveColors.secondaryTextAuto)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    let copied = engine.isCopied(song)
                    Button {
                        withAnimation(DroppyAnimation.state) {
                            _ = engine.copySong(song)
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.borderless)
                    .help(copied ? "Copied" : "Copy \"\(song.copyString)\"")

                    if engine.canOpenSong(song) {
                        Button {
                            engine.openSong(song)
                        } label: {
                            Image(systemName: "arrow.up.right")
                        }
                        .buttonStyle(.borderless)
                        .help("Open \(song.title) in \(engine.musicService.title)")
                    }
                }
                .padding(DroppySpacing.sm)
                .background(
                    RoundedRectangle(cornerRadius: DroppyRadius.ms, style: .continuous)
                        .fill(AdaptiveColors.overlayAuto(0.06))
                )
            }

            HStack(spacing: DroppySpacing.xsm) {
                if engine.provider == .shazamKit {
                    ForEach(AudioInputMode.allCases) { mode in
                        Button {
                            engine.setInputMode(mode, restartIfActive: engine.state.isListening)
                        } label: {
                            Label(mode.shortTitle, systemImage: mode.systemImage)
                                .font(.system(size: 11, weight: .medium))
                                .frame(maxWidth: .infinity)
                        }
                        .tint(engine.inputMode == mode ? PrestoPalette.blue : nil)
                        .controlSize(.small)
                    }
                } else {
                    Label("Mic only (ShazamKit for input choice)", systemImage: "mic.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(AdaptiveColors.secondaryTextAuto)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape")
                }
                .controlSize(.small)
                .help("Open Presto settings")
            }
        }
        .padding(.vertical, DroppySpacing.xs)
        .frame(minWidth: 244, maxWidth: .infinity, alignment: .leading)
        .task {
            engine.refreshShortcutStatusIfNeeded()
        }
    }
}

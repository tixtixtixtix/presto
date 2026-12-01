//
//  PrestoHistoryListView.swift
//  Presto
//

@_weakLinked import DroppyKit
import SwiftUI

/// Unified History tab content shared between single and split shelf compositions.
struct PrestoHistoryListView: View {
    @ObservedObject var engine: SongRecognitionEngine
    let compact: Bool
    let badgeDiameter: CGFloat
    let rowSpacing: CGFloat
    let controlSize: CGFloat
    let usesAdaptiveLight: Bool

    var body: some View {
        if engine.songHistory.isEmpty {
            HStack(spacing: compact ? rowSpacing : DroppySpacing.md) {
                RecognitionBadgeView(diameter: badgeDiameter, isMuted: true, symbolName: "music.note")

                VStack(alignment: .leading, spacing: 2) {
                    Text("No songs yet")
                        .droppyWidgetText(.title)
                        .lineLimit(1)
                    Text(compact ? "Recognized songs appear here." : "Songs you recognize will appear here.")
                        .droppyWidgetText(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: compact ? .leading : .center)
        } else {
            let isScrollable = engine.songHistory.count > 3
            let visibleSongs = compact ? Array(engine.songHistory.prefix(20)) : engine.songHistory

            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: compact ? DroppySpacing.xsm : DroppySpacing.sm) {
                    ForEach(visibleSongs) { song in
                        PrestoHistorySongCard(
                            song: song,
                            isCopied: engine.isCopied(song),
                            canOpen: engine.canOpenSong(song),
                            musicServiceTitle: engine.musicService.title,
                            compact: compact,
                            usesAdaptiveLight: usesAdaptiveLight,
                            onCopy: {
                                withAnimation(DroppyAnimation.state) {
                                    _ = engine.copySong(song)
                                }
                            },
                            onOpen: {
                                engine.openSong(song)
                            }
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDisabled(!isScrollable)
            .scrollIndicators(isScrollable ? .visible : .never)
            .droppyScrollEdgeFade(.vertical)
            .environment(\.droppyWashControlSize, controlSize)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private struct PrestoHistorySongCard: View {
    let song: MatchedSong
    let isCopied: Bool
    let canOpen: Bool
    let musicServiceTitle: String
    let compact: Bool
    let usesAdaptiveLight: Bool
    let onCopy: () -> Void
    let onOpen: () -> Void

    private var cardFill: Color {
        usesAdaptiveLight ? Color.black.opacity(0.05) : AdaptiveColors.notchSurfaceCardFill
    }

    var body: some View {
        HStack(spacing: compact ? DroppySpacing.xs : DroppySpacing.sm) {
            AlbumArtworkView(
                url: song.artworkURL,
                side: compact ? 32 : 44,
                cornerRadius: compact ? DroppyRadius.small : DroppyRadius.ms
            )

            VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                Text(verbatim: song.title)
                    .droppyWidgetText(.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(verbatim: song.artist)
                    .droppyWidgetText(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: compact ? DroppySpacing.xs : DroppySpacing.xsm) {
                Button(action: onCopy) {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                }
                .help("Copy \"\(song.copyString)\"")
                .accessibilityLabel(isCopied ? "Copied" : "Copy \(song.copyString)")

                if canOpen {
                    Button(action: onOpen) {
                        Image(systemName: "arrow.up.right")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .help("Open \(song.title) in \(musicServiceTitle)")
                    .accessibilityLabel("Open \(song.title) in \(musicServiceTitle)")
                }
            }
        }
        .padding(.horizontal, compact ? DroppySpacing.sm : DroppySpacing.smd)
        .padding(.vertical, compact ? DroppySpacing.xsm : DroppySpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: compact ? DroppyRadius.ms : DroppyRadius.medium, style: .continuous)
                .fill(cardFill)
        )
    }
}

//
//  SongMetadataEnricher.swift
//  Presto
//

import Foundation

/// Composable metadata enrichment step (e.g. iTunes artwork and Apple Music links).
public protocol SongMetadataEnricher: Sendable {
    func enrich(_ song: MatchedSong) async -> MatchedSong
}

/// Runs catalog metadata enrichment for a matched song.
struct SongEnrichmentPipeline: Sendable {
    let catalogEnricher: any SongMetadataEnricher

    static let live = SongEnrichmentPipeline(
        catalogEnricher: ITunesMetadataLookup()
    )

    /// Enriches a Shortcuts match with catalog artwork and Apple Music links.
    func enrichShortcutsMatch(_ song: MatchedSong) async -> MatchedSong {
        await catalogEnricher.enrich(song)
    }
}

//
//  SongMetadataEnricher.swift
//  Presto
//

import Foundation

/// Composable metadata enrichment step (e.g. iTunes artwork/links, YouTube Music
/// direct track links, or future services like Spotify/Odesli).
public protocol SongMetadataEnricher: Sendable {
    func enrich(_ song: MatchedSong) async -> MatchedSong
}

/// Runs catalog and service-specific metadata enrichers for a matched song.
struct SongEnrichmentPipeline: Sendable {
    let catalogEnricher: any SongMetadataEnricher
    let youtubeEnricher: any SongMetadataEnricher

    static let live = SongEnrichmentPipeline(
        catalogEnricher: ITunesMetadataLookup(),
        youtubeEnricher: YouTubeMusicLookup()
    )

    /// Enriches a Shortcuts match with catalog artwork/links, running YouTube Music
    /// resolution concurrently when YouTube Music is selected and artist is already known.
    func enrichShortcutsMatch(
        _ song: MatchedSong,
        preferredService: MusicService
    ) async -> MatchedSong {
        let wantsYouTube = preferredService == .youtubeMusic && song.youtubeMusicURL == nil
        guard wantsYouTube, song.normalizedArtist != nil else {
            return await catalogEnricher.enrich(song)
        }

        async let catalogTask = catalogEnricher.enrich(song)
        async let youtubeTask = youtubeEnricher.enrich(song)
        var merged = await catalogTask
        if let youtubeURL = await youtubeTask.youtubeMusicURL {
            merged.youtubeMusicURL = youtubeURL
        }
        return merged
    }

    func enrichForYouTubeMusic(_ song: MatchedSong) async -> MatchedSong {
        await youtubeEnricher.enrich(song)
    }
}

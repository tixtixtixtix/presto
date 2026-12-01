//
//  SongHistoryStore.swift
//  Presto
//

import Foundation

/// Pure, testable store for recently matched songs: newest-first ordering,
/// deduplication by Shazam ID or normalized title+artist, capped capacity, and
/// enriched-URL caching.
@MainActor
public final class SongHistoryStore {
    public static let defaultMaxCount = 40

    public private(set) var lastMatchedSong: MatchedSong?
    public private(set) var items: [MatchedSong] = []
    public let maxCount: Int

    public init(maxCount: Int = defaultMaxCount) {
        self.maxCount = max(1, maxCount)
    }

    /// Restores persisted `lastMatchedSong` and `songHistory`, migrating a lone
    /// `lastMatchedSong` into `items` when history was previously empty.
    /// Returns `true` when history was migrated and should be re-persisted.
    @discardableResult
    public func restore(lastMatched: MatchedSong?, history: [MatchedSong]?) -> Bool {
        lastMatchedSong = lastMatched
        if let history, !history.isEmpty {
            items = Array(history.prefix(maxCount))
            return false
        }
        if let lastMatched {
            items = [lastMatched]
            return true
        }
        items = []
        return false
    }

    /// Inserts `song` at the top of history, replacing any existing duplicate and
    /// trimming overflow beyond `maxCount`.
    public func record(_ song: MatchedSong) {
        let normalizedTitle = (song.title.trimmedNonEmpty ?? "").lowercased()
        let normalizedArtist = (song.artist.trimmedNonEmpty ?? "").lowercased()

        items.removeAll { existing in
            if let newID = song.shazamID?.trimmedNonEmpty,
               let existingID = existing.shazamID?.trimmedNonEmpty,
               newID == existingID {
                return true
            }
            return (existing.title.trimmedNonEmpty ?? "").lowercased() == normalizedTitle
                && (existing.artist.trimmedNonEmpty ?? "").lowercased() == normalizedArtist
        }

        items.insert(song, at: 0)
        if items.count > maxCount {
            items.removeLast(items.count - maxCount)
        }
        lastMatchedSong = song
    }

    /// Returns a cached copy of `song` that already carries a resolved YouTube Music URL, if any.
    public func latestCachedSong(matching song: MatchedSong, currentMatch: MatchedSong? = nil) -> MatchedSong {
        if let currentMatch, currentMatch.id == song.id, currentMatch.youtubeMusicURL != nil {
            return currentMatch
        }
        if let last = lastMatchedSong, last.id == song.id, last.youtubeMusicURL != nil {
            return last
        }
        if let saved = items.first(where: { $0.id == song.id && $0.youtubeMusicURL != nil }) {
            return saved
        }
        return song
    }

    /// Updates matching entries in `lastMatchedSong` and `items`.
    /// Returns flags indicating which persisted keys changed.
    @discardableResult
    public func updateCachedSong(_ updated: MatchedSong) -> (updatedLast: Bool, updatedHistory: Bool) {
        var updatedLast = false
        var updatedHistory = false

        if lastMatchedSong?.id == updated.id {
            lastMatchedSong = updated
            updatedLast = true
        }
        if let index = items.firstIndex(where: { $0.id == updated.id }) {
            items[index] = updated
            updatedHistory = true
        }
        return (updatedLast, updatedHistory)
    }

    public func clear() {
        items.removeAll()
        lastMatchedSong = nil
    }
}

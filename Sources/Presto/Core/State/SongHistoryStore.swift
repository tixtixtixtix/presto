//
//  SongHistoryStore.swift
//  Presto
//

import Foundation

/// Pure, testable store for recently matched songs: newest-first ordering,
/// deduplication by Shazam ID or normalized title+artist, and capped capacity.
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

    public func clear() {
        items.removeAll()
        lastMatchedSong = nil
    }
}

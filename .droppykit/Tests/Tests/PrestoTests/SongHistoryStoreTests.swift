import Foundation
@testable import Presto
import Testing

@Suite("SongHistoryStore")
@MainActor
struct SongHistoryStoreTests {
    @Test("Records newest first and deduplicates by Shazam ID or normalized title+artist")
    func recordsAndDeduplicates() {
        let store = SongHistoryStore(maxCount: 40)
        let first = MatchedSong(id: "1", title: "Aerodynamic", artist: "Daft Punk", shazamID: "sz-1")
        let second = MatchedSong(id: "2", title: "Crescendolls", artist: "Daft Punk", shazamID: "sz-2")
        let dupByID = MatchedSong(id: "3", title: "Aerodynamic (Remastered)", artist: "Daft Punk", shazamID: "sz-1")
        let dupByName = MatchedSong(id: "4", title: "  crescendolls ", artist: "DAFT PUNK")

        store.record(first)
        store.record(second)
        store.record(dupByID)
        store.record(dupByName)

        #expect(store.items.count == 2)
        #expect(store.items[0].id == "4")
        #expect(store.items[1].id == "3")
        #expect(store.lastMatchedSong?.id == "4")
    }

    @Test("Enforces maximum history capacity")
    func enforcesCap() {
        let store = SongHistoryStore(maxCount: 3)
        for idx in 1...5 {
            store.record(MatchedSong(id: "\(idx)", title: "Track \(idx)", artist: "Artist"))
        }
        #expect(store.items.map(\.id) == ["5", "4", "3"])
    }

    @Test("Clears history and lastMatchedSong")
    func clearsHistory() {
        let store = SongHistoryStore()
        let song = MatchedSong(id: "song-1", title: "Voyager", artist: "Daft Punk")
        store.record(song)

        #expect(store.items == [song])
        #expect(store.lastMatchedSong == song)

        store.clear()
        #expect(store.items.isEmpty)
        #expect(store.lastMatchedSong == nil)
    }

    @Test("Restores lone lastMatchedSong into history and flags migration")
    func restoresLegacyLastMatchedSong() {
        let store = SongHistoryStore()
        let song = MatchedSong(id: "legacy", title: "Superheroes", artist: "Daft Punk")
        let migrated = store.restore(lastMatched: song, history: nil)
        #expect(migrated)
        #expect(store.items == [song])
        #expect(store.lastMatchedSong == song)
    }
}

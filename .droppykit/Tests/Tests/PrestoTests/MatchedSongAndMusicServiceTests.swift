import Foundation
@testable import Presto
import Testing

@Suite("MatchedSong & MusicService")
struct MatchedSongAndMusicServiceTests {
    @Test("Normalizes artist, copyString, and searchQuery cleanly")
    func normalizesArtistAndQuery() {
        let known = MatchedSong(title: "  One More Time  ", artist: " Daft Punk ")
        #expect(known.normalizedArtist == "Daft Punk")
        #expect(known.searchQuery == "One More Time Daft Punk")
        #expect(known.copyString == "  One More Time   - Daft Punk")

        let unknown = MatchedSong(title: "Mystery Track", artist: "Unknown artist")
        #expect(unknown.normalizedArtist == nil)
        #expect(unknown.searchQuery == "Mystery Track")
        #expect(unknown.copyString == "Mystery Track")
    }

    @Test("Builds service-specific search URLs and escapes Spotify reserved chars")
    func musicServiceSearchURLs() throws {
        let apple = try #require(MusicService.appleMusic.searchURL(title: "Digital Love", artist: "Daft Punk"))
        #expect(apple.host == "music.apple.com")
        #expect(apple.absoluteString.contains("term=Digital"))

        let spotify = try #require(MusicService.spotify.searchURL(title: "A/B?C#D", artist: "Artist"))
        #expect(spotify.host == "open.spotify.com")
        #expect(spotify.absoluteString.contains("A%2FB%3FC%23D"))

        let yt = try #require(MusicService.youtubeMusic.searchURL(title: "Harder", artist: "Unknown artist"))
        #expect(yt.host == "music.youtube.com")
        #expect(yt.absoluteString == "https://music.youtube.com/search?q=Harder")
    }

    @Test("Prefers direct Apple Music URL and uses search URLs for Spotify and YouTube Music")
    func directURLPrecedence() throws {
        let appleURL = try #require(URL(string: "https://music.apple.com/us/song/1"))
        let song = MatchedSong(
            title: "Face to Face",
            artist: "Daft Punk",
            appleMusicURL: appleURL
        )
        #expect(song.launchURL(for: .appleMusic) == appleURL)
        #expect(song.launchURL(for: .youtubeMusic)?.absoluteString == "https://music.youtube.com/search?q=Face%20to%20Face%20Daft%20Punk")
        #expect(song.launchURL(for: .spotify)?.host == "open.spotify.com")
    }

    @Test("Normalizes music:// URLs to https://")
    func urlNormalization() throws {
        let cleaned = try #require(URL.cleanedWebURL(from: "music://music.apple.com/us/album/123"))
        #expect(cleaned.scheme == "https")
        #expect(cleaned.host == "music.apple.com")
        #expect(URL.cleanedWebURL(from: "javascript:alert(1)") == nil)
    }
}

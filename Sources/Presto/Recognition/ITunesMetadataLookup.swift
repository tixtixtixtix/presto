//
//  ITunesMetadataLookup.swift
//  Presto
//
//

import Foundation

/// Free, keyless Apple iTunes Search API enrichment for matched songs that are
/// missing album artwork, Apple Music links, or artist metadata.
enum ITunesMetadataLookup: Sendable {
    private struct SearchResponse: Decodable {
        let results: [Track]
    }

    private struct Track: Decodable {
        let trackId: Int?
        let trackName: String?
        let artistName: String?
        let trackViewUrl: String?
        let artworkUrl100: String?
        let artworkUrl60: String?
        let primaryGenreName: String?
    }

    /// Fills in missing artwork, Apple Music URL, artist, or genre from Apple's
    /// public iTunes Search catalog. Always returns the original song on any failure.
    static func enrich(_ song: MatchedSong) async -> MatchedSong {
        let needsArtwork = song.artworkURL == nil
        let needsAppleMusicURL = song.appleMusicURL == nil
        let needsArtist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || song.artist == "Unknown artist"

        guard needsArtwork || needsAppleMusicURL || needsArtist else {
            return song
        }

        let queryTerm: String
        if needsArtist {
            queryTerm = song.title
        } else {
            queryTerm = "\(song.title) \(song.artist)"
        }

        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: queryTerm),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "3")
        ]
        guard let url = components?.url else { return song }

        var request = URLRequest(url: url)
        request.timeoutInterval = 4.0

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return song
            }

            let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
            guard let track = bestMatch(for: song, in: decoded.results) else {
                return song
            }

            let resolvedArtworkURL = song.artworkURL ?? highResolutionArtworkURL(from: track)
            let resolvedAppleMusicURL = song.appleMusicURL ?? track.trackViewUrl.flatMap(URL.init(string:))
            let resolvedArtist: String
            if needsArtist, let candidate = track.artistName?.trimmingCharacters(in: .whitespacesAndNewlines), !candidate.isEmpty {
                resolvedArtist = candidate
            } else {
                resolvedArtist = song.artist
            }
            let resolvedGenres: [String]
            if song.genres.isEmpty, let genre = track.primaryGenreName, !genre.isEmpty {
                resolvedGenres = [genre]
            } else {
                resolvedGenres = song.genres
            }
            let resolvedShazamID = song.shazamID ?? track.trackId.map(String.init)

            return MatchedSong(
                id: song.id,
                title: song.title,
                artist: resolvedArtist,
                artworkURL: resolvedArtworkURL,
                appleMusicURL: resolvedAppleMusicURL,
                youtubeMusicURL: song.youtubeMusicURL,
                webURL: song.webURL ?? resolvedAppleMusicURL,
                shazamID: resolvedShazamID,
                genres: resolvedGenres,
                matchedAt: song.matchedAt
            )
        } catch {
            return song
        }
    }

    private static func bestMatch(for song: MatchedSong, in tracks: [Track]) -> Track? {
        guard !tracks.isEmpty else { return nil }
        let normalizedTitle = song.title.lowercased()
        let normalizedArtist = song.artist.lowercased()

        if let exact = tracks.first(where: { track in
            let t = (track.trackName ?? "").lowercased()
            let a = (track.artistName ?? "").lowercased()
            return t.contains(normalizedTitle) && (normalizedArtist == "unknown artist" || a.contains(normalizedArtist))
        }) {
            return exact
        }
        return tracks.first
    }

    private static func highResolutionArtworkURL(from track: Track) -> URL? {
        guard let raw = track.artworkUrl100 ?? track.artworkUrl60 else { return nil }
        let upgraded = raw
            .replacingOccurrences(of: "100x100bb", with: "600x600bb")
            .replacingOccurrences(of: "60x60bb", with: "600x600bb")
        return URL(string: upgraded) ?? URL(string: raw)
    }
}

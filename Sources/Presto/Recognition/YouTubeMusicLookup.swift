//
//  YouTubeMusicLookup.swift
//  Presto
//
//

import Foundation

/// Keyless YouTube Music song lookup that resolves a direct track link
/// (`https://music.youtube.com/watch?v=<id>`) for a matched song.
///
/// Only invoked when YouTube Music is selected and `network-client` is granted.
/// Returns the original song unchanged on any network or parsing error so
/// callers cleanly fall back to a YouTube Music search URL.
enum YouTubeMusicLookup: Sendable {
    private struct SearchRequest: Encodable {
        struct Context: Encodable {
            struct Client: Encodable {
                let clientName: String
                let clientVersion: String
                let hl: String
                let gl: String
            }

            let client: Client
        }

        let context: Context
        let query: String
        let params: String
    }

    private struct Candidate {
        let videoID: String
        let title: String
        let subtitle: String
    }

    /// InnerTube Songs-only filter token so top results stay focused on tracks.
    private static let songsFilterParams = "EgWKAQIIAWoKEAkQBRAKEAMQBA=="

    /// Populates `youtubeMusicURL` on `song` when missing.
    static func enrich(_ song: MatchedSong) async -> MatchedSong {
        guard song.youtubeMusicURL == nil else { return song }

        let cleanTitle = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasArtist = !cleanArtist.isEmpty && cleanArtist != "Unknown artist"
        let query = hasArtist ? "\(cleanTitle) \(cleanArtist)" : cleanTitle
        guard !query.isEmpty else { return song }

        guard let endpoint = URL(string: "https://music.youtube.com/youtubei/v1/search?prettyPrint=false") else {
            return song
        }

        let payload = SearchRequest(
            context: .init(
                client: .init(
                    clientName: "WEB_REMIX",
                    clientVersion: "1.20260531.05.00",
                    hl: "en",
                    gl: "US"
                )
            ),
            query: query,
            params: songsFilterParams
        )

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 4.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")

        do {
            request.httpBody = try JSONEncoder().encode(payload)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return song
            }

            let json = try JSONSerialization.jsonObject(with: data)
            var candidates: [Candidate] = []
            collectCandidates(from: json, into: &candidates, limit: 6)

            guard let chosen = bestMatch(for: song, in: candidates),
                  let watchURL = watchURL(for: chosen.videoID) else {
                return song
            }

            return MatchedSong(
                id: song.id,
                title: song.title,
                artist: song.artist,
                artworkURL: song.artworkURL,
                appleMusicURL: song.appleMusicURL,
                youtubeMusicURL: watchURL,
                webURL: song.webURL,
                shazamID: song.shazamID,
                genres: song.genres,
                matchedAt: song.matchedAt
            )
        } catch {
            return song
        }
    }

    private static func bestMatch(for song: MatchedSong, in candidates: [Candidate]) -> Candidate? {
        guard !candidates.isEmpty else { return nil }
        let normalizedTitle = song.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedArtist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let checkArtist = !normalizedArtist.isEmpty && normalizedArtist != "unknown artist"

        if let exact = candidates.first(where: { candidate in
            let titleMatches = candidate.title.lowercased().contains(normalizedTitle)
            let artistMatches = !checkArtist || candidate.subtitle.lowercased().contains(normalizedArtist)
            return titleMatches && artistMatches
        }) {
            return exact
        }
        return candidates.first
    }

    private static func collectCandidates(from node: Any, into results: inout [Candidate], limit: Int) {
        guard results.count < limit else { return }

        if let dict = node as? [String: Any] {
            if let item = dict["musicResponsiveListItemRenderer"] as? [String: Any] {
                if let candidate = parseCandidate(from: item) {
                    results.append(candidate)
                }
                return
            }
            for value in dict.values {
                collectCandidates(from: value, into: &results, limit: limit)
                if results.count >= limit { return }
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectCandidates(from: element, into: &results, limit: limit)
                if results.count >= limit { return }
            }
        }
    }

    private static func parseCandidate(from item: [String: Any]) -> Candidate? {
        let directID = (item["playlistItemData"] as? [String: Any])?["videoId"] as? String
        guard let videoID = directID ?? findWatchVideoID(in: item),
              isValidVideoID(videoID) else {
            return nil
        }

        let columns = (item["flexColumns"] as? [[String: Any]] ?? []).map { column -> String in
            let renderer = column["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any]
            let text = renderer?["text"] as? [String: Any]
            let runs = text?["runs"] as? [[String: Any]] ?? []
            return runs.compactMap { $0["text"] as? String }.joined()
        }

        let title = columns.first ?? ""
        let subtitle = columns.dropFirst().first ?? ""
        return Candidate(videoID: videoID, title: title, subtitle: subtitle)
    }

    private static func findWatchVideoID(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let watch = dict["watchEndpoint"] as? [String: Any],
               let videoID = watch["videoId"] as? String,
               isValidVideoID(videoID) {
                return videoID
            }
            for value in dict.values {
                if let found = findWatchVideoID(in: value) {
                    return found
                }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let found = findWatchVideoID(in: element) {
                    return found
                }
            }
        }
        return nil
    }

    private static func isValidVideoID(_ raw: String) -> Bool {
        let count = raw.count
        guard count >= 6, count <= 24 else { return false }
        return raw.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57)     // 0-9
                || (v >= 65 && v <= 90)     // A-Z
                || (v >= 97 && v <= 122)    // a-z
                || v == 45                  // -
                || v == 95                  // _
        }
    }

    private static func watchURL(for videoID: String) -> URL? {
        var components = URLComponents(string: "https://music.youtube.com/watch")
        components?.queryItems = [URLQueryItem(name: "v", value: videoID)]
        return components?.url
    }
}

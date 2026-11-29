//
//  MusicService.swift
//  Presto
//
//

import Foundation

/// Preferred streaming service used when opening matched songs.
public enum MusicService: String, CaseIterable, Identifiable, Codable, Sendable {
    case appleMusic
    case spotify
    case youtubeMusic

    public static let preferenceKey = "musicService"

    public var id: String { rawValue }

    /// Display name for Settings, tooltips, and accessibility.
    public var title: String {
        switch self {
        case .appleMusic: "Apple Music"
        case .spotify: "Spotify"
        case .youtubeMusic: "YouTube Music"
        }
    }

    /// Short description shown under the Music service picker in Settings.
    public var summary: String {
        switch self {
        case .appleMusic:
            "Opens matched tracks directly in Apple Music."
        case .spotify:
            "Opens matched tracks in Spotify search for quick playback."
        case .youtubeMusic:
            "Finds and opens the top matching track directly in YouTube Music."
        }
    }

    /// Generic native SF Symbol (no third-party brand logos).
    public var systemImage: String {
        switch self {
        case .appleMusic: "music.note"
        case .spotify: "dot.radiowaves.left.and.right"
        case .youtubeMusic: "play.circle"
        }
    }

    /// Fallback HTTPS search URL when a direct track link is unavailable.
    public func searchURL(title: String, artist: String) -> URL? {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: String
        if cleanArtist.isEmpty || cleanArtist == "Unknown artist" {
            query = cleanTitle
        } else {
            query = "\(cleanTitle) \(cleanArtist)"
        }
        guard !query.isEmpty else { return nil }

        switch self {
        case .appleMusic:
            var components = URLComponents(string: "https://music.apple.com/search")
            components?.queryItems = [URLQueryItem(name: "term", value: query)]
            return components?.url

        case .spotify:
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "/?#")
            guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else {
                return nil
            }
            return URL(string: "https://open.spotify.com/search/\(encoded)")

        case .youtubeMusic:
            var components = URLComponents(string: "https://music.youtube.com/search")
            components?.queryItems = [URLQueryItem(name: "q", value: query)]
            return components?.url
        }
    }
}

//
//  RecognitionState.swift
//  Presto
//

@_weakLinked import DroppyKit
import Foundation
@preconcurrency import ShazamKit

/// Snapshot of a matched track from Apple Shortcuts or ShazamKit.
public struct MatchedSong: Equatable, Codable, Sendable, Identifiable {
    public static let unknownTitle = "Unknown track"
    public static let unknownArtist = "Unknown artist"

    public let id: String
    public let title: String
    public var artist: String
    public var artworkURL: URL?
    public var appleMusicURL: URL?
    public var youtubeMusicURL: URL?
    public var webURL: URL?
    public var shazamID: String?
    public var genres: [String]
    public let matchedAt: Date

    public init(
        id: String? = nil,
        title: String,
        artist: String,
        artworkURL: URL? = nil,
        appleMusicURL: URL? = nil,
        youtubeMusicURL: URL? = nil,
        webURL: URL? = nil,
        shazamID: String? = nil,
        genres: [String] = [],
        matchedAt: Date = Date()
    ) {
        self.title = title
        self.artist = artist
        self.artworkURL = artworkURL
        self.appleMusicURL = appleMusicURL
        self.youtubeMusicURL = youtubeMusicURL
        self.webURL = webURL
        self.shazamID = shazamID
        self.genres = genres
        self.matchedAt = matchedAt
        self.id = id ?? shazamID ?? "\(title)-\(artist)-\(Int(matchedAt.timeIntervalSince1970))"
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, artworkURL, appleMusicURL, youtubeMusicURL, webURL, shazamID, genres, matchedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        artist = try container.decode(String.self, forKey: .artist)
        artworkURL = try container.decodeIfPresent(URL.self, forKey: .artworkURL)
        appleMusicURL = try container.decodeIfPresent(URL.self, forKey: .appleMusicURL)
        youtubeMusicURL = try container.decodeIfPresent(URL.self, forKey: .youtubeMusicURL)
        webURL = try container.decodeIfPresent(URL.self, forKey: .webURL)
        shazamID = try container.decodeIfPresent(String.self, forKey: .shazamID)
        genres = try container.decodeIfPresent([String].self, forKey: .genres) ?? []
        matchedAt = try container.decode(Date.self, forKey: .matchedAt)
    }

    public init(item: SHMatchedMediaItem, matchedAt: Date = Date()) {
        self.init(
            id: item.shazamID,
            title: item.title?.trimmedNonEmpty ?? Self.unknownTitle,
            artist: item.artist?.trimmedNonEmpty ?? Self.unknownArtist,
            artworkURL: item.artworkURL,
            appleMusicURL: item.appleMusicURL,
            webURL: item.webURL,
            shazamID: item.shazamID,
            genres: item.genres,
            matchedAt: matchedAt
        )
    }

    /// Trimmed artist name, or `nil` when absent or `"Unknown artist"`.
    public var normalizedArtist: String? {
        Self.normalizedArtistName(artist)
    }

    /// Clean search query combining title and known artist.
    public var searchQuery: String {
        Self.normalizedSearchQuery(title: title, artist: artist)
    }

    /// Preferred launch URL: Apple Music first, falling back to web URL.
    public var primaryURL: URL? {
        appleMusicURL ?? webURL
    }

    /// Direct cached URL for a specific streaming service, if already resolved.
    public func directURL(for service: MusicService) -> URL? {
        switch service {
        case .appleMusic: appleMusicURL ?? webURL
        case .spotify: nil
        case .youtubeMusic: youtubeMusicURL
        }
    }

    /// Best launch URL for `service`: direct track link first, then search URL fallback.
    public func launchURL(for service: MusicService) -> URL? {
        directURL(for: service) ?? service.searchURL(title: title, artist: artist) ?? primaryURL
    }

    /// Formatted `"Title - Artist"` string for clipboard copying.
    public var copyString: String {
        guard let cleanArtist = normalizedArtist else { return title }
        return "\(title) - \(cleanArtist)"
    }

    static func normalizedArtistName(_ raw: String) -> String? {
        guard let trimmed = raw.trimmedNonEmpty,
              trimmed.caseInsensitiveCompare(unknownArtist) != .orderedSame else {
            return nil
        }
        return trimmed
    }

    static func normalizedSearchQuery(title: String, artist: String) -> String {
        let cleanTitle = title.trimmedNonEmpty ?? ""
        guard let cleanArtist = normalizedArtistName(artist) else { return cleanTitle }
        return cleanTitle.isEmpty ? cleanArtist : "\(cleanTitle) \(cleanArtist)"
    }
}

/// Structured error states for song recognition, permissions, and setup.
public enum RecognitionError: Equatable, Sendable {
    case shortcutSetupRequired(String)
    case microphonePermissionDenied
    case microphoneUnavailable
    case systemAudioPermissionDenied
    case systemAudioUnavailable
    case captureFailed(String)
    case shazamKitNotAuthorized
    case catalogFailed(String)

    public var title: String {
        switch self {
        case .shortcutSetupRequired: "Shortcut setup needed"
        case .microphonePermissionDenied: "Microphone access needed"
        case .microphoneUnavailable: "Microphone unavailable"
        case .systemAudioPermissionDenied: "System audio access needed"
        case .systemAudioUnavailable: "System audio unavailable"
        case .captureFailed: "Audio capture failed"
        case .shazamKitNotAuthorized: "ShazamKit not authorized"
        case .catalogFailed: "Recognition failed"
        }
    }

    public var message: String {
        switch self {
        case .shortcutSetupRequired(let name):
            "Create the \"\(name)\" shortcut in Apple Shortcuts to start identifying songs."
        case .microphonePermissionDenied:
            "Allow microphone access in System Settings or switch to System audio."
        case .microphoneUnavailable:
            "No audio input device is available on this Mac."
        case .systemAudioPermissionDenied:
            "Allow screen and system audio recording in System Settings or switch to Microphone."
        case .systemAudioUnavailable:
            "Could not capture internal macOS audio on this output device."
        case .captureFailed(let detail):
            detail
        case .shazamKitNotAuthorized:
            "Host app needs ShazamKit enabled, or switch to Apple Shortcuts in settings."
        case .catalogFailed(let detail):
            detail
        }
    }

    public var symbolName: String {
        switch self {
        case .shortcutSetupRequired:
            "square.2.layers.3d"
        case .microphonePermissionDenied, .microphoneUnavailable:
            "mic.slash.fill"
        case .systemAudioPermissionDenied, .systemAudioUnavailable:
            "speaker.slash.fill"
        case .captureFailed, .shazamKitNotAuthorized, .catalogFailed:
            "waveform.slash"
        }
    }

    public var permissionToOpen: DropletPermission? {
        switch self {
        case .microphonePermissionDenied: .microphone
        case .systemAudioPermissionDenied: .screenCapture
        default: nil
        }
    }

    public var opensDropletSettings: Bool {
        switch self {
        case .shortcutSetupRequired, .shazamKitNotAuthorized: true
        default: false
        }
    }

    public var offersOpenShortcutsApp: Bool {
        if case .shortcutSetupRequired = self { return true }
        return false
    }
}

/// Song recognition state machine: `idle` → `listening` → `matched` / `noMatch` / `error`.
public enum RecognitionState: Equatable, Sendable {
    case idle
    case listening
    case matched(MatchedSong)
    case noMatch
    case error(RecognitionError)

    public var isListening: Bool {
        if case .listening = self { return true }
        return false
    }

    public var matchedSong: MatchedSong? {
        if case .matched(let song) = self { return song }
        return nil
    }
}

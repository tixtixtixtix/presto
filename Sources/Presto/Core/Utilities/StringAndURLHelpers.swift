//
//  StringAndURLHelpers.swift
//  Presto
//

import Foundation

extension String {
    /// Trims surrounding whitespace and returns `nil` if empty.
    var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension URL {
    /// Rewrites `music://` URLs to `https://` so DroppyKit's workspace service
    /// opens them reliably in the user's browser or Apple Music handler.
    var normalizedMusicWebURL: URL {
        guard scheme?.lowercased() == "music",
              var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
            return self
        }
        components.scheme = "https"
        return components.url ?? self
    }

    /// Parses an HTTP, HTTPS, or `music://` URL string, normalizing `music://` to `https://`.
    static func cleanedWebURL(from raw: String) -> URL? {
        guard let trimmed = raw.trimmedNonEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased() else {
            return nil
        }
        switch scheme {
        case "https", "http":
            return url
        case "music":
            return url.normalizedMusicWebURL
        default:
            return nil
        }
    }
}

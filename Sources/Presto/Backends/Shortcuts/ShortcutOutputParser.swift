//
//  ShortcutOutputParser.swift
//  Presto
//

import Foundation

/// Pure, stateless parser for stdout and stderr produced by `/usr/bin/shortcuts run`.
public enum ShortcutOutputParser: Sendable {
    public enum FailureKind: Equatable, Sendable {
        case shortcutNotInstalled
        case noMatch
        case executionFailed(String)
    }

    private static let titleKeys = ["title", "name", "song"]
    private static let artistKeys = ["artist", "artists"]
    private static let artworkKeys = ["artworkurl", "artwork"]
    private static let appleMusicKeys = ["applemusicurl", "apple_music_url"]
    private static let webURLKeys = ["weburl", "shazamurl", "url"]
    private static let idKeys = ["shazamid", "applemusicid", "id"]

    private static let knownKeys: Set<String> = Set(
        titleKeys + artistKeys + artworkKeys + appleMusicKeys + webURLKeys + idKeys
    )

    /// Classifies a non-zero exit from `/usr/bin/shortcuts run`.
    public static func classifyFailure(stderr: String, exitStatus: Int32) -> FailureKind {
        let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .lowercased()

        let notFoundPatterns = ["couldn't find", "not found", "doesn't exist", "no shortcut"]
        if notFoundPatterns.contains(where: { normalized.contains($0) }) {
            return .shortcutNotInstalled
        }

        let noMatchPatterns = ["didn't recognize", "didn't recognise", "no match", "no media"]
        if noMatchPatterns.contains(where: { normalized.contains($0) }) {
            return .noMatch
        }

        let detail = trimmed.isEmpty
            ? "Shortcuts exited with status \(exitStatus)."
            : trimmed
        return .executionFailed(detail)
    }

    /// Parses stdout bytes (JSON dictionary, binary/XML plist, labeled lines, or plain text).
    public static func parse(_ data: Data) -> MatchedSong? {
        guard !data.isEmpty else { return nil }

        // 1. JSON dictionary (native output of Dictionary shortcuts).
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let song = parseDictionary(object) {
            return song
        }

        // 2. Property list dictionary (XML or binary plist fallback).
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let song = parseDictionary(plist) {
            return song
        }

        // 3. UTF-8 text (labeled key: value lines or plain text from 1-action shortcuts).
        return parseText(String(decoding: data, as: UTF8.self))
    }

    private static func parseDictionary(_ object: [String: Any]) -> MatchedSong? {
        var normalized: [String: String] = [:]
        for (key, value) in object {
            if let resolved = stringValue(value) {
                normalized[key.lowercased()] = resolved
            }
        }
        return makeSong(from: normalized)
    }

    private static func parseText(_ rawText: String) -> MatchedSong? {
        guard let trimmed = rawText.trimmedNonEmpty else { return nil }

        // Check JSON embedded inside UTF-8 text (e.g. with BOM or leading whitespace).
        if trimmed.hasPrefix("{"),
           let jsonData = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
           let song = parseDictionary(object) {
            return song
        }

        let lines = trimmed
            .components(separatedBy: .newlines)
            .compactMap(\.trimmedNonEmpty)

        guard let firstLine = lines.first else { return nil }

        // 3a. Labeled lines ("title: ...", "artist: ...", "appleMusicURL: ...", etc.).
        var labeled: [String: String] = [:]
        var recognizedKnownKeyLineCount = 0
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let rawKey = String(line[..<colon])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if knownKeys.contains(rawKey) {
                recognizedKnownKeyLineCount += 1
                if let rawValue = String(line[line.index(after: colon)...]).trimmedNonEmpty {
                    labeled[rawKey] = rawValue
                }
            }
        }
        if let song = makeSong(from: labeled) {
            return song
        }
        // If every line was a structured key header with empty values (e.g. "title:"),
        // treat it as no match instead of falling through and using "title:" as a song name.
        if recognizedKnownKeyLineCount > 0, recognizedKnownKeyLineCount == lines.count {
            return nil
        }

        // 3b. Plain text returned by a simple 1-action "Recognize Music" shortcut.
        let lowerFirst = firstLine.lowercased()
        if lowerFirst == "null" || lowerFirst == "(null)" || lowerFirst == "none" {
            return nil
        }

        let foundURL = lines.compactMap(URL.cleanedWebURL(from:)).first
        let appleURL = (foundURL?.host?.contains("music.apple.com") == true) ? foundURL : nil

        if lines.count >= 2, URL.cleanedWebURL(from: lines[1]) == nil {
            return MatchedSong(
                title: firstLine,
                artist: lines[1],
                appleMusicURL: appleURL,
                webURL: foundURL
            )
        }

        for separator in [" - ", " — ", " – ", " by "] {
            if let range = firstLine.range(of: separator),
               let left = String(firstLine[..<range.lowerBound]).trimmedNonEmpty,
               let right = String(firstLine[range.upperBound...]).trimmedNonEmpty {
                return MatchedSong(
                    title: left,
                    artist: right,
                    appleMusicURL: appleURL,
                    webURL: foundURL
                )
            }
        }

        return MatchedSong(
            title: firstLine,
            artist: MatchedSong.unknownArtist,
            appleMusicURL: appleURL,
            webURL: foundURL
        )
    }

    private static func makeSong(from normalized: [String: String]) -> MatchedSong? {
        guard let title = firstValue(for: titleKeys, in: normalized) else {
            return nil
        }
        let artist = firstValue(for: artistKeys, in: normalized) ?? MatchedSong.unknownArtist
        let artworkURL = firstValue(for: artworkKeys, in: normalized).flatMap(URL.cleanedWebURL(from:))
        let appleMusicURL = firstValue(for: appleMusicKeys, in: normalized).flatMap(URL.cleanedWebURL(from:))
        let webURL = firstValue(for: webURLKeys, in: normalized).flatMap(URL.cleanedWebURL(from:))
        let shazamID = firstValue(for: idKeys, in: normalized)

        return MatchedSong(
            id: shazamID,
            title: title,
            artist: artist,
            artworkURL: artworkURL,
            appleMusicURL: appleMusicURL,
            webURL: webURL ?? appleMusicURL,
            shazamID: shazamID
        )
    }

    private static func firstValue(for keys: [String], in dict: [String: String]) -> String? {
        for key in keys {
            if let trimmed = dict[key]?.trimmedNonEmpty {
                return trimmed
            }
        }
        return nil
    }

    private static func stringValue(_ raw: Any) -> String? {
        if let string = raw as? String {
            return string.trimmedNonEmpty
        }
        if let number = raw as? NSNumber {
            return number.stringValue
        }
        return nil
    }
}

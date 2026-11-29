//
//  ShortcutsRecognitionBridge.swift
//  Presto
//
//

import Darwin
import Foundation

/// Runs macOS's built-in Shortcuts CLI (`/usr/bin/shortcuts`) with a strict
/// deadline, asynchronous pipe reading, and full process-group cleanup.
enum ShortcutsRecognitionBridge: Sendable {
    enum BridgeResult: Sendable {
        case matched(MatchedSong)
        case noMatch(stdoutBytes: Int)
    }

    enum BridgeError: Error, LocalizedError, Sendable {
        case shortcutsCLIUnavailable
        case shortcutNotInstalled(String)
        case cancelled
        case timedOut
        case executionFailed(String)

        var errorDescription: String? {
            switch self {
            case .shortcutsCLIUnavailable:
                "macOS Shortcuts CLI (/usr/bin/shortcuts) is not available."
            case .shortcutNotInstalled(let name):
                "Install the \"\(name)\" shortcut to recognize songs for free."
            case .cancelled:
                "Song recognition was cancelled."
            case .timedOut:
                "Shortcut timed out before returning a match."
            case .executionFailed(let message):
                message
            }
        }
    }

    private struct ProcessOutput: Sendable {
        let stdout: Data
        let stderr: Data
        let exitStatus: Int32
    }

    private static let shortcutsExecutable = URL(fileURLWithPath: "/usr/bin/shortcuts")

    /// Checks whether a Shortcut with the given name exists in the user's Shortcuts library.
    static func isShortcutInstalled(named name: String) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, FileManager.default.isExecutableFile(atPath: shortcutsExecutable.path) else {
            return false
        }
        do {
            let output = try await runProcess(arguments: ["list"], timeout: .seconds(6))
            guard output.exitStatus == 0 else { return false }
            let listing = String(decoding: output.stdout, as: UTF8.self)
            let target = trimmed.lowercased()
            return listing
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .contains(target)
        } catch {
            return false
        }
    }

    /// Runs the named macOS Shortcut and parses the recognized song metadata.
    ///
    /// Omits `--output-type` so macOS emits each shortcut's native representation
    /// directly (`public.json` for Dictionary shortcuts, UTF-8 text for Text or
    /// 1-action Recognize Music shortcuts) without triggering ContentGraph HTML/PDF coercion.
    static func recognize(
        shortcutName: String,
        timeout: Duration = .seconds(25)
    ) async throws -> BridgeResult {
        let trimmedName = shortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw BridgeError.shortcutNotInstalled(RecognitionProvider.defaultShortcutName)
        }
        guard FileManager.default.isExecutableFile(atPath: shortcutsExecutable.path) else {
            throw BridgeError.shortcutsCLIUnavailable
        }

        let output = try await runProcess(
            arguments: [
                "run",
                trimmedName,
                "--output-path",
                "-"
            ],
            timeout: timeout
        )

        let stderrText = String(decoding: output.stderr, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if output.exitStatus != 0 {
            let lower = stderrText.lowercased()
            if lower.contains("couldn’t find")
                || lower.contains("couldn't find")
                || lower.contains("not found")
                || lower.contains("doesn’t exist")
                || lower.contains("doesn't exist")
                || lower.contains("no shortcut") {
                throw BridgeError.shortcutNotInstalled(trimmedName)
            }
            if lower.contains("didn’t recognize")
                || lower.contains("didn't recognize")
                || lower.contains("didn’t recognise")
                || lower.contains("didn't recognise")
                || lower.contains("no match")
                || lower.contains("no media") {
                return .noMatch(stdoutBytes: output.stdout.count)
            }
            let detail = stderrText.isEmpty
                ? "Shortcuts exited with status \(output.exitStatus)."
                : stderrText
            throw BridgeError.executionFailed(detail)
        }

        guard !output.stdout.isEmpty else {
            return .noMatch(stdoutBytes: 0)
        }

        guard let song = parseOutputData(output.stdout) else {
            return .noMatch(stdoutBytes: output.stdout.count)
        }
        return .matched(song)
    }

    // MARK: - Output Parsing

    static func parseOutputData(_ data: Data) -> MatchedSong? {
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
        let text = String(decoding: data, as: UTF8.self)
        return parseTextOutput(text)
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

    private static func parseTextOutput(_ rawText: String) -> MatchedSong? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Check JSON embedded inside UTF-8 text (e.g. with BOM or leading whitespace).
        if trimmed.hasPrefix("{"),
           let jsonData = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
           let song = parseDictionary(object) {
            return song
        }

        let lines = trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard let firstLine = lines.first else { return nil }

        // 3a. Labeled lines ("title: ...", "artist: ...", "artworkURL: ...", etc.).
        var labeled: [String: String] = [:]
        let knownKeys: Set<String> = [
            "title", "name", "song", "artist", "artists",
            "artworkurl", "artwork", "applemusicurl", "apple_music_url",
            "weburl", "shazamurl", "url", "shazamid", "applemusicid", "id"
        ]
        for line in lines {
            if let colon = line.firstIndex(of: ":") {
                let rawKey = String(line[..<colon])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let rawValue = String(line[line.index(after: colon)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if knownKeys.contains(rawKey), !rawValue.isEmpty {
                    labeled[rawKey] = rawValue
                }
            }
        }
        if let song = makeSong(from: labeled) {
            return song
        }

        // 3b. Plain text returned by a simple 1-action "Recognize Music" shortcut.
        let lowerFirst = firstLine.lowercased()
        if lowerFirst == "null" || lowerFirst == "(null)" || lowerFirst == "none" {
            return nil
        }

        let foundURL = lines.compactMap(cleanURL(from:)).first
        let appleURL = (foundURL?.host?.contains("music.apple.com") == true) ? foundURL : nil

        if lines.count >= 2, cleanURL(from: lines[1]) == nil {
            return MatchedSong(
                title: firstLine,
                artist: lines[1],
                appleMusicURL: appleURL,
                webURL: foundURL
            )
        }

        for separator in [" - ", " — ", " – ", " by "] {
            if let range = firstLine.range(of: separator) {
                let left = String(firstLine[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(firstLine[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty, !right.isEmpty {
                    return MatchedSong(
                        title: left,
                        artist: right,
                        appleMusicURL: appleURL,
                        webURL: foundURL
                    )
                }
            }
        }

        return MatchedSong(
            title: firstLine,
            artist: "Unknown artist",
            appleMusicURL: appleURL,
            webURL: foundURL
        )
    }

    private static func makeSong(from normalized: [String: String]) -> MatchedSong? {
        let title = firstNonEmpty(normalized["title"], normalized["name"], normalized["song"])
        let artist = firstNonEmpty(normalized["artist"], normalized["artists"])
        let artworkURL = firstNonEmpty(normalized["artworkurl"], normalized["artwork"])
            .flatMap(cleanURL(from:))
        let appleMusicURL = firstNonEmpty(normalized["applemusicurl"], normalized["apple_music_url"])
            .flatMap(cleanURL(from:))
        let webURL = firstNonEmpty(normalized["weburl"], normalized["shazamurl"], normalized["url"])
            .flatMap(cleanURL(from:))
        let shazamID = firstNonEmpty(normalized["shazamid"], normalized["applemusicid"], normalized["id"])

        guard let resolvedTitle = title else {
            return nil
        }
        return MatchedSong(
            id: shazamID,
            title: resolvedTitle,
            artist: artist ?? "Unknown artist",
            artworkURL: artworkURL,
            appleMusicURL: appleMusicURL,
            webURL: webURL ?? appleMusicURL,
            shazamID: shazamID
        )
    }

    private static func stringValue(_ raw: Any) -> String? {
        if let string = raw as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = raw as? NSNumber {
            return number.stringValue
        }
        return nil
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private static func cleanURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased() else {
            return nil
        }
        if scheme == "https" || scheme == "http" {
            return url
        }
        if scheme == "music", var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.scheme = "https"
            return components.url
        }
        return nil
    }

    // MARK: - Subprocess Execution (DroppyKit GoodCitizen pattern)

    private static func runProcess(
        arguments: [String],
        timeout: Duration
    ) async throws -> ProcessOutput {
        let process = Process()
        process.executableURL = shortcutsExecutable
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let (exits, exitContinuation) = AsyncStream.makeStream(of: Process.TerminationReason.self)
        process.terminationHandler = makeShortcutsTerminationHandler(continuation: exitContinuation)

        try process.run()

        // Negative pid signals the entire process group started by `Process`, never Droppy.
        let group = -process.processIdentifier
        let timedOutFlag = LockedFlag()

        let deadline = Task {
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            timedOutFlag.setTrue()
            kill(group, SIGTERM)
            try? await Task.sleep(for: .seconds(2))
            kill(group, SIGKILL)
        }
        defer { deadline.cancel() }

        return try await withTaskCancellationHandler {
            async let stdoutData: Data = readPipeToEnd(stdoutPipe)
            async let stderrData: Data = readPipeToEnd(stderrPipe)

            var terminatedBySignal = false
            for await reason in exits {
                if reason == .uncaughtSignal {
                    terminatedBySignal = true
                }
            }

            let out = await stdoutData
            let err = await stderrData

            if Task.isCancelled {
                throw BridgeError.cancelled
            }
            if timedOutFlag.value {
                throw BridgeError.timedOut
            }
            if terminatedBySignal {
                throw BridgeError.cancelled
            }

            return ProcessOutput(stdout: out, stderr: err, exitStatus: process.terminationStatus)
        } onCancel: {
            kill(group, SIGTERM)
        }
    }

    private static func readPipeToEnd(_ pipe: Pipe) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: data)
            }
        }
    }
}

/// Built outside any actor so Foundation's background queue callback never
/// traps on `@MainActor` isolation on macOS 27.
private nonisolated func makeShortcutsTerminationHandler(
    continuation: AsyncStream<Process.TerminationReason>.Continuation
) -> @Sendable (Process) -> Void {
    { finished in
        finished.terminationHandler = nil
        continuation.yield(finished.terminationReason)
        continuation.finish()
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var value: Bool {
        lock.withLock { flag }
    }

    func setTrue() {
        lock.withLock { flag = true }
    }
}

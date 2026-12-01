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
    private static let installerDirectoryName = "presto-shortcut-install"

    /// Generates and signs a ready-to-import `.shortcut` file containing macOS's
    /// built-in Recognize Music action (`is.workflow.actions.shazamMedia`) wrapped
    /// in a match check that emits structured track metadata for Presto.
    static func buildSignedShortcutFile(named name: String) async throws -> URL {
        guard FileManager.default.isExecutableFile(atPath: shortcutsExecutable.path) else {
            throw BridgeError.shortcutsCLIUnavailable
        }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? RecognitionProvider.defaultShortcutName : trimmed
        let safeFileStem = sanitizedShortcutFileStem(from: resolvedName)

        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent(installerDirectoryName, isDirectory: true)
        try? fileManager.removeItem(at: directory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let unsignedURL = directory.appendingPathComponent(".\(UUID().uuidString)-unsigned.shortcut")
        let signedURL = directory.appendingPathComponent("\(safeFileStem).shortcut")

        let plistData = try makeRecognizeMusicShortcutPlist()
        try plistData.write(to: unsignedURL, options: .atomic)
        defer { try? fileManager.removeItem(at: unsignedURL) }

        // Prefer universal Apple notarization (`anyone`) so Shortcuts opens straight
        // into "Add Shortcut" with zero contact-trust prompts; fall back to local
        // signing (`people-who-know-me`) when offline.
        let attempts: [(mode: String, timeout: Duration)] = [
            ("anyone", .seconds(15)),
            ("people-who-know-me", .seconds(10))
        ]

        var lastErrorDetail: String?
        for attempt in attempts {
            try? fileManager.removeItem(at: signedURL)
            let output = try await runProcess(
                arguments: [
                    "sign",
                    "--mode", attempt.mode,
                    "--input", unsignedURL.path,
                    "--output", signedURL.path
                ],
                timeout: attempt.timeout
            )

            if output.exitStatus == 0,
               let attrs = try? fileManager.attributesOfItem(atPath: signedURL.path),
               let size = attrs[.size] as? NSNumber,
               size.intValue > 0 {
                return signedURL
            }

            let stderrText = String(decoding: output.stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stderrText.isEmpty {
                lastErrorDetail = stderrText
            }
        }

        throw BridgeError.executionFailed(
            lastErrorDetail ?? "Could not sign the shortcut file with macOS Shortcuts."
        )
    }

    /// Removes temporary signed shortcut files created by the installer.
    static func cleanupInstallerArtifacts() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(installerDirectoryName, isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
    }

    private static func sanitizedShortcutFileStem(from name: String) -> String {
        let disallowed = CharacterSet(charactersIn: "/:\\\n\r\t")
        let cleaned = name
            .components(separatedBy: disallowed)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? RecognitionProvider.defaultShortcutName : cleaned
    }

    private static func makeRecognizeMusicShortcutPlist() throws -> Data {
        let shazamUUID = UUID().uuidString
        let groupUUID = UUID().uuidString

        let fields: [(label: String, propertyName: String)] = [
            ("title", "Title"),
            ("artist", "Artist"),
            ("appleMusicURL", "Apple Music URL"),
            ("webURL", "Shazam URL"),
            ("shazamID", "Apple Music ID")
        ]

        var tokenString = ""
        var attachmentsByRange: [String: Any] = [:]
        for (index, field) in fields.enumerated() {
            if index > 0 {
                tokenString += "\n"
            }
            tokenString += "\(field.label): "
            let utf16Offset = tokenString.utf16.count
            tokenString += "\u{FFFC}"
            attachmentsByRange["{\(utf16Offset), 1}"] = [
                "Type": "ActionOutput",
                "OutputUUID": shazamUUID,
                "OutputName": "Shazam Media",
                "Aggrandizements": [
                    [
                        "Type": "WFPropertyVariableAggrandizement",
                        "PropertyName": field.propertyName
                    ]
                ]
            ] as [String: Any]
        }

        let actions: [[String: Any]] = [
            [
                "WFWorkflowActionIdentifier": "is.workflow.actions.shazamMedia",
                "WFWorkflowActionParameters": [
                    "UUID": shazamUUID,
                    "WFShazamMediaActionShowWhenRun": false,
                    "WFShazamMediaActionErrorIfNotRecognized": false
                ] as [String: Any]
            ],
            [
                "WFWorkflowActionIdentifier": "is.workflow.actions.conditional",
                "WFWorkflowActionParameters": [
                    "GroupingIdentifier": groupUUID,
                    "WFControlFlowMode": 0,
                    "WFCondition": 100,
                    "WFInput": [
                        "Type": "Variable",
                        "Variable": [
                            "Value": [
                                "Type": "ActionOutput",
                                "OutputUUID": shazamUUID,
                                "OutputName": "Shazam Media"
                            ] as [String: Any],
                            "WFSerializationType": "WFTextTokenAttachment"
                        ] as [String: Any]
                    ] as [String: Any]
                ] as [String: Any]
            ],
            [
                "WFWorkflowActionIdentifier": "is.workflow.actions.gettext",
                "WFWorkflowActionParameters": [
                    "WFTextActionText": [
                        "WFSerializationType": "WFTextTokenString",
                        "Value": [
                            "string": tokenString,
                            "attachmentsByRange": attachmentsByRange
                        ] as [String: Any]
                    ] as [String: Any]
                ] as [String: Any]
            ],
            [
                "WFWorkflowActionIdentifier": "is.workflow.actions.conditional",
                "WFWorkflowActionParameters": [
                    "GroupingIdentifier": groupUUID,
                    "WFControlFlowMode": 2
                ] as [String: Any]
            ]
        ]

        let shortcut: [String: Any] = [
            "WFWorkflowMinimumClientVersionString": "900",
            "WFWorkflowMinimumClientVersion": 900,
            "WFWorkflowIcon": [
                "WFWorkflowIconStartColor": 463140863,
                "WFWorkflowIconGlyphNumber": 59842
            ] as [String: Any],
            "WFWorkflowClientVersion": "2605.0.5",
            "WFWorkflowHasOutputFallback": false,
            "WFWorkflowHasShortcutInputVariables": false,
            "WFWorkflowImportQuestions": [] as [Any],
            "WFWorkflowInputContentItemClasses": [] as [String],
            "WFWorkflowOutputContentItemClasses": [] as [String],
            "WFWorkflowTypes": [] as [String],
            "WFQuickActionSurfaces": [] as [String],
            "WFWorkflowActions": actions
        ]

        return try PropertyListSerialization.data(
            fromPropertyList: shortcut,
            format: .binary,
            options: 0
        )
    }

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
        var recognizedKnownKeyLineCount = 0
        for line in lines {
            if let colon = line.firstIndex(of: ":") {
                let rawKey = String(line[..<colon])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let rawValue = String(line[line.index(after: colon)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if knownKeys.contains(rawKey) {
                    recognizedKnownKeyLineCount += 1
                    if !rawValue.isEmpty {
                        labeled[rawKey] = rawValue
                    }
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

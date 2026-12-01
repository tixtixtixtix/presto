//
//  ShortcutInstaller.swift
//  Presto
//

import Foundation

/// Checks Apple Shortcuts installation status and generates + signs the
/// ready-to-import `Presto Recognize.shortcut` installer file.
enum ShortcutInstaller: Sendable {
    enum InstallError: Error, LocalizedError, Sendable {
        case signingFailed(String)

        var errorDescription: String? {
            switch self {
            case .signingFailed(let detail): detail
            }
        }
    }

    private static let installerDirectoryName = "presto-shortcut-install"

    /// Checks whether a Shortcut with `name` exists in the user's Shortcuts library.
    static func isShortcutInstalled(named name: String) async -> Bool {
        guard let trimmed = name.trimmedNonEmpty, ShortcutsProcessRunner.isCLIAvailable else {
            return false
        }
        do {
            let output = try await ShortcutsProcessRunner.run(arguments: ["list"], timeout: .seconds(6))
            guard output.exitStatus == 0 else { return false }
            let listing = String(decoding: output.stdout, as: UTF8.self)
            let target = trimmed.lowercased()
            return listing
                .components(separatedBy: .newlines)
                .contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target }
        } catch {
            return false
        }
    }

    /// Generates and signs a `.shortcut` file containing macOS's built-in
    /// Recognize Music action (`is.workflow.actions.shazamMedia`) wrapped in a
    /// match check that emits structured track metadata for Presto.
    static func buildSignedShortcutFile(named name: String) async throws -> URL {
        guard ShortcutsProcessRunner.isCLIAvailable else {
            throw ShortcutsProcessRunner.RunnerError.cliUnavailable
        }

        let resolvedName = name.trimmedNonEmpty ?? RecognitionProvider.defaultShortcutName
        let safeFileStem = sanitizedFileStem(from: resolvedName)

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
            let output = try await ShortcutsProcessRunner.run(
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

            if let stderrText = String(decoding: output.stderr, as: UTF8.self).trimmedNonEmpty {
                lastErrorDetail = stderrText
            }
        }

        throw InstallError.signingFailed(
            lastErrorDetail ?? "Could not sign the shortcut file with macOS Shortcuts."
        )
    }

    /// Removes temporary signed shortcut files created by the installer.
    static func cleanupArtifacts() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(installerDirectoryName, isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
    }

    static func sanitizedFileStem(from name: String) -> String {
        let disallowed = CharacterSet(charactersIn: "/:\\\n\r\t")
        let cleaned = name
            .components(separatedBy: disallowed)
            .joined(separator: " ")
            .trimmedNonEmpty
        return cleaned ?? RecognitionProvider.defaultShortcutName
    }

    static func makeRecognizeMusicShortcutPlist() throws -> Data {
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
            if index > 0 { tokenString += "\n" }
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
}

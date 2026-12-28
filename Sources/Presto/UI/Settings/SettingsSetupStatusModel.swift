//
//  SettingsSetupStatusModel.swift
//  Presto
//

import Foundation

/// Shared 2-step setup progress used by both the main Settings overview row
/// and the Setup sub-page (Add shortcut + Test). Droppy's own "What it can do"
/// section displays Microphone and Screen Recording permissions natively.
@MainActor
enum SettingsSetupStatusModel {
    static let totalStepCount = 2

    static func isShortcutStepComplete(for engine: SongRecognitionEngine) -> Bool {
        engine.provider == .shazamKit || engine.isShortcutInstalled
    }

    static func completedStepCount(for engine: SongRecognitionEngine) -> Int {
        var count = 0
        if isShortcutStepComplete(for: engine) { count += 1 }
        if engine.lastMatchedSong != nil { count += 1 }
        return count
    }
}

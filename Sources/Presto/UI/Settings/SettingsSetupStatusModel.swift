//
//  SettingsSetupStatusModel.swift
//  Presto
//

import DroppyKit
import Observation

/// Shared setup-progress and audio-permission status used by both the main
/// Settings overview row and the Setup sub-page.
@Observable
@MainActor
final class SettingsSetupStatusModel {
    private(set) var microphoneStatus: DropletPermissionStatus = .notDetermined
    private(set) var systemAudioStatus: DropletPermissionStatus = .notDetermined

    var isAudioPermissionReady: Bool {
        microphoneStatus == .granted || systemAudioStatus == .granted
    }

    func isShortcutStepComplete(for engine: SongRecognitionEngine) -> Bool {
        engine.provider == .shazamKit || engine.isShortcutInstalled
    }

    func isAudioPermissionStepComplete(for engine: SongRecognitionEngine) -> Bool {
        engine.provider == .appleShortcuts || isAudioPermissionReady
    }

    func completedStepCount(for engine: SongRecognitionEngine) -> Int {
        var count = 0
        if isShortcutStepComplete(for: engine) { count += 1 }
        if isAudioPermissionStepComplete(for: engine) { count += 1 }
        if engine.lastMatchedSong != nil { count += 1 }
        return count
    }

    func refreshPermissions(from engine: SongRecognitionEngine) {
        microphoneStatus = engine.permissionStatus(for: .microphone)
        systemAudioStatus = engine.permissionStatus(for: .systemAudio)
    }

    func updateStatus(_ status: DropletPermissionStatus, for mode: AudioInputMode) {
        switch mode {
        case .microphone: microphoneStatus = status
        case .systemAudio: systemAudioStatus = status
        }
    }
}

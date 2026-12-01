//
//  RecognizeRowModel.swift
//  Presto
//

@_weakLinked import DroppyKit
import Foundation

/// Unified presentation model for the shelf widget's Recognize tab across both
/// solo (single) and paired (split) compositions so state mapping never drifts.
struct RecognizeRowModel: Equatable {
    enum Leading: Equatable {
        case artwork(URL?)
        case badge(symbol: String, isMuted: Bool)
    }

    enum Action: Equatable {
        case startListening
        case stopListening
        case openSettings
        case openSystemSettings(DropletPermission)

        var isAccent: Bool {
            self != .stopListening
        }
    }

    let leading: Leading
    let title: String
    let subtitle: String
    let showsWaveform: Bool
    let actionTitle: String
    let action: Action

    init(
        state: RecognitionState,
        inputMode: AudioInputMode,
        needsShortcutSetup: Bool,
        isSplit: Bool
    ) {
        switch state {
        case .listening:
            leading = .badge(symbol: "waveform", isMuted: false)
            title = "Listening..."
            subtitle = inputMode.title
            showsWaveform = true
            actionTitle = "Stop"
            action = .stopListening

        case .matched(let song):
            leading = .artwork(song.artworkURL)
            title = song.title
            subtitle = song.artist
            showsWaveform = false
            actionTitle = "Listen"
            action = .startListening

        case .noMatch:
            leading = .badge(symbol: "waveform.slash", isMuted: true)
            title = "No match found"
            subtitle = isSplit ? inputMode.title : "Source: \(inputMode.title)"
            showsWaveform = false
            actionTitle = "Try again"
            action = .startListening

        case .error(let error):
            leading = .badge(symbol: error.symbolName, isMuted: true)
            title = error.title
            subtitle = error.message
            showsWaveform = false
            if error.opensDropletSettings {
                actionTitle = "Set up"
                action = .openSettings
            } else if let permission = error.permissionToOpen {
                actionTitle = "Settings"
                action = .openSystemSettings(permission)
            } else {
                actionTitle = "Retry"
                action = .startListening
            }

        case .idle:
            if needsShortcutSetup {
                leading = .badge(symbol: "square.2.layers.3d", isMuted: false)
                title = isSplit ? "Setup needed" : "Quick setup needed"
                subtitle = isSplit ? "Recognize Music shortcut" : "Add the free macOS Recognize Music shortcut"
                showsWaveform = false
                actionTitle = "Set up"
                action = .openSettings
            } else {
                leading = .badge(symbol: "waveform", isMuted: isSplit)
                title = "Identify a song"
                subtitle = isSplit ? inputMode.title : "Listening via \(inputMode.title)"
                showsWaveform = false
                actionTitle = "Listen"
                action = .startListening
            }
        }
    }
}

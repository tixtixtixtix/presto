//
//  RecognizeRowModel.swift
//  Presto
//

import DroppyKit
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
        case switchToShortcuts
        case openSettings
        case openSystemSettings(DropletPermission)

        var isAccent: Bool {
            self != .stopListening
        }
    }

    let leading: Leading
    let title: String
    let subtitle: String
    let showsLiveWaveform: Bool
    let showsAmbientWaveform: Bool
    let actionTitle: String
    let action: Action
    let secondaryAction: Action?

    var showsAnyWaveform: Bool {
        showsLiveWaveform || showsAmbientWaveform
    }

    init(
        state: RecognitionState,
        provider: RecognitionProvider,
        inputMode: AudioInputMode,
        needsShortcutSetup: Bool,
        isSplit: Bool
    ) {
        let sourceTitle = provider == .appleShortcuts ? "Microphone" : inputMode.title

        switch state {
        case .listening:
            leading = .badge(symbol: "waveform", isMuted: false)
            title = "Listening..."
            subtitle = provider == .appleShortcuts
                ? (isSplit ? "Microphone" : "Apple Shortcuts · Mic")
                : inputMode.title
            showsLiveWaveform = provider == .shazamKit
            showsAmbientWaveform = provider == .appleShortcuts
            actionTitle = "Stop"
            action = .stopListening
            secondaryAction = nil

        case .matched(let song):
            leading = .artwork(song.artworkURL)
            title = song.title
            subtitle = song.artist
            showsLiveWaveform = false
            showsAmbientWaveform = false
            actionTitle = "Listen"
            action = .startListening
            secondaryAction = nil

        case .noMatch:
            leading = .badge(symbol: "waveform.slash", isMuted: true)
            title = "No match found"
            subtitle = isSplit ? sourceTitle : "Source: \(sourceTitle)"
            showsLiveWaveform = false
            showsAmbientWaveform = false
            actionTitle = "Try again"
            action = .startListening
            secondaryAction = nil

        case .error(let error):
            leading = .badge(symbol: error.symbolName, isMuted: true)
            title = error.title
            subtitle = error.message
            showsLiveWaveform = false
            showsAmbientWaveform = false
            if error.offersSwitchToShortcuts {
                actionTitle = "Use Shortcuts"
                action = .switchToShortcuts
                secondaryAction = .openSettings
            } else if error.opensDropletSettings {
                actionTitle = "Set up"
                action = .openSettings
                secondaryAction = nil
            } else if let permission = error.permissionToOpen {
                actionTitle = "Settings"
                action = .openSystemSettings(permission)
                secondaryAction = nil
            } else {
                actionTitle = "Retry"
                action = .startListening
                secondaryAction = nil
            }

        case .idle:
            if needsShortcutSetup {
                leading = .badge(symbol: "square.2.layers.3d", isMuted: false)
                title = isSplit ? "Setup needed" : "Quick setup needed"
                subtitle = isSplit ? "Recognize Music shortcut" : "Add the free macOS Recognize Music shortcut"
                showsLiveWaveform = false
                showsAmbientWaveform = false
                actionTitle = "Set up"
                action = .openSettings
                secondaryAction = nil
            } else {
                leading = .badge(symbol: "waveform", isMuted: isSplit)
                title = "Identify a song"
                subtitle = isSplit ? sourceTitle : "Listening via \(sourceTitle)"
                showsLiveWaveform = false
                showsAmbientWaveform = false
                actionTitle = "Listen"
                action = .startListening
                secondaryAction = nil
            }
        }
    }
}

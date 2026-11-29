//
//  RecognitionProvider.swift
//  Presto
//
//

import Foundation

/// Selectable song recognition backend for Presto.
public enum RecognitionProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case appleShortcuts
    case shazamKit

    public static let preferenceKey = "recognitionProvider"
    public static let shortcutNamePreferenceKey = "shortcutName"
    public static let defaultShortcutName = "Presto Recognize"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .appleShortcuts: "Apple Shortcuts (free)"
        case .shazamKit: "Apple ShazamKit"
        }
    }

    public var shortTitle: String {
        switch self {
        case .appleShortcuts: "Shortcuts"
        case .shazamKit: "ShazamKit"
        }
    }

    public var systemImage: String {
        switch self {
        case .appleShortcuts: "square.2.layers.3d"
        case .shazamKit: "waveform"
        }
    }

    public var summary: String {
        switch self {
        case .appleShortcuts:
            "Uses macOS's built-in Recognize Music shortcut — free, with no API keys required."
        case .shazamKit:
            "Direct native ShazamKit streaming — requires the ShazamKit service enabled on the host app."
        }
    }
}

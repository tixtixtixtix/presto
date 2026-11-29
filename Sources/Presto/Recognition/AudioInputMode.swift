//
//  AudioInputMode.swift
//  Presto
//

import Foundation

/// Selectable audio source for song recognition.
public enum AudioInputMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case microphone
    case systemAudio

    public static let preferenceKey = "audioInputMode"

    public var id: String { rawValue }

    /// Full sentence-case label for Settings and accessibility.
    public var title: String {
        switch self {
        case .microphone: "Microphone"
        case .systemAudio: "System audio"
        }
    }

    /// Compact label for the in-notch toggle pill.
    public var shortTitle: String {
        switch self {
        case .microphone: "Mic"
        case .systemAudio: "System"
        }
    }

    /// Generic native SF Symbol representing this input source.
    public var systemImage: String {
        switch self {
        case .microphone: "mic.fill"
        case .systemAudio: "speaker.wave.2.fill"
        }
    }

    /// The alternate input mode for one-tap switching.
    public var toggled: AudioInputMode {
        switch self {
        case .microphone: .systemAudio
        case .systemAudio: .microphone
        }
    }
}

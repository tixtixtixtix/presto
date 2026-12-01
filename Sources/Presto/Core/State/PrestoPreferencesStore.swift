//
//  PrestoPreferencesStore.swift
//  Presto
//

import Combine
@_weakLinked import DroppyKit
import Foundation

/// Typed preference keys and read/write/sync helpers backed by `DropletPreferencesService`.
@MainActor
final class PrestoPreferencesStore {
    enum Key {
        static let inputMode = AudioInputMode.preferenceKey
        static let provider = RecognitionProvider.preferenceKey
        static let musicService = MusicService.preferenceKey
        static let shortcutName = RecognitionProvider.shortcutNamePreferenceKey
        static let selectedMicrophoneUID = AudioInputDevice.preferenceKey
        static let selectedMicrophoneName = AudioInputDevice.preferenceNameKey
        static let lastMatchedSong = "lastMatchedSong"
        static let songHistory = "songHistory"
    }

    private var host: DropletHost?
    private var changeCancellable: AnyCancellable?

    func attach(host: DropletHost, onKeyChanged: @escaping @MainActor (String) -> Void) {
        self.host = host
        changeCancellable?.cancel()
        changeCancellable = host.preferences.didChange.sink { key in
            Task { @MainActor in
                onKeyChanged(key)
            }
        }
    }

    func detach() {
        changeCancellable?.cancel()
        changeCancellable = nil
        host = nil
    }

    func readEnum<T: RawRepresentable>(_ key: String, default fallback: T) -> T where T.RawValue == String {
        guard let raw = host?.preferences.value(forKey: key, as: String.self),
              let parsed = T(rawValue: raw) else {
            return fallback
        }
        return parsed
    }

    func readTrimmedString(_ key: String) -> String? {
        host?.preferences.value(forKey: key, as: String.self)?.trimmedNonEmpty
    }

    func readValue<T: Codable>(_ key: String, as type: T.Type) -> T? {
        host?.preferences.value(forKey: key, as: type)
    }

    func write<T: Codable>(_ value: T?, forKey key: String) {
        host?.preferences.setValue(value, forKey: key)
    }

    func writeEnum<T: RawRepresentable>(_ value: T, forKey key: String) where T.RawValue == String {
        host?.preferences.setValue(value.rawValue, forKey: key)
    }
}

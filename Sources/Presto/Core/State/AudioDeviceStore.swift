//
//  AudioDeviceStore.swift
//  Presto
//

import CoreAudio
import Foundation

/// Manages connected macOS microphone discovery, Core Audio hot-plug observation,
/// persisted microphone selection, and cached-first `AudioDeviceID` resolution.
@MainActor
final class AudioDeviceStore {
    private(set) var availableMicrophones: [AudioInputDevice] = []
    private(set) var selectedMicrophoneUID: String?
    private(set) var selectedMicrophoneName: String?

    var onChange: (() -> Void)?
    var onPersistSelection: ((String?, String?) -> Void)?

    var isSelectedMicrophoneOffline: Bool {
        guard let uid = selectedMicrophoneUID, !uid.isEmpty else { return false }
        return !availableMicrophones.contains(where: { $0.uid == uid })
    }

    private let deviceManager = AudioInputDeviceManager()
    private var refreshTask: Task<Void, Never>?

    func restore(uid: String?, name: String?) {
        selectedMicrophoneUID = uid?.trimmedNonEmpty
        selectedMicrophoneName = name?.trimmedNonEmpty
    }

    func startObserving() {
        refresh()
        deviceManager.startObserving { [weak self] in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    func stopObserving() {
        deviceManager.stopObserving()
        refreshTask?.cancel()
        refreshTask = nil
    }

    func refresh() {
        refreshTask?.cancel()
        let manager = deviceManager
        refreshTask = Task { @MainActor [weak self] in
            let updated = await manager.fetchAvailableInputDevices()
            guard let self, !Task.isCancelled else { return }
            var changed = false
            if updated != self.availableMicrophones {
                self.availableMicrophones = updated
                changed = true
            }
            if let uid = self.selectedMicrophoneUID,
               let matched = updated.first(where: { $0.uid == uid }),
               self.selectedMicrophoneName != matched.name {
                self.selectedMicrophoneName = matched.name
                self.onPersistSelection?(uid, matched.name)
                changed = true
            }
            if changed {
                self.onChange?()
            }
        }
    }

    func select(uid: String?, name: String? = nil) {
        let resolvedUID = uid?.trimmedNonEmpty
        let resolvedName: String?
        if let resolvedUID {
            resolvedName = name
                ?? availableMicrophones.first(where: { $0.uid == resolvedUID })?.name
                ?? selectedMicrophoneName
        } else {
            resolvedName = nil
        }

        selectedMicrophoneUID = resolvedUID
        selectedMicrophoneName = resolvedName
        onPersistSelection?(resolvedUID, resolvedName)
        onChange?()
    }

    func syncFromPreferences(uid: String?, name: String?) {
        let resolvedUID = uid?.trimmedNonEmpty
        let resolvedName = name?.trimmedNonEmpty
        guard resolvedUID != selectedMicrophoneUID || resolvedName != selectedMicrophoneName else { return }
        selectedMicrophoneUID = resolvedUID
        selectedMicrophoneName = resolvedName
        onChange?()
    }

    /// Resolves the selected microphone's live `AudioDeviceID` from the cached list first,
    /// falling back to a direct O(1) Core Audio UID lookup.
    func resolvedSelectedDeviceID() -> AudioDeviceID? {
        guard let uid = selectedMicrophoneUID, !uid.isEmpty else { return nil }
        return availableMicrophones.first(where: { $0.uid == uid })?.deviceID
            ?? AudioInputDeviceManager.deviceID(forUID: uid)
    }
}

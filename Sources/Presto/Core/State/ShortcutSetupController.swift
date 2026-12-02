//
//  ShortcutSetupController.swift
//  Presto
//

import DroppyKit
import Foundation

/// Owns Apple Shortcuts availability checks, one-click `.shortcut` generation/signing,
/// and install-completion polling.
@MainActor
final class ShortcutSetupController {
    private(set) var isShortcutInstalled = false
    private(set) var isCheckingShortcut = false
    private(set) var hasCheckedShortcut = false
    private(set) var isInstallingShortcut = false
    private(set) var shortcutInstallError: String?

    var onChange: (() -> Void)?
    var onBecameInstalled: (() -> Void)?

    private var checkTask: Task<Void, Never>?
    private var inFlightCheckName: String?
    private var installTask: Task<Void, Never>?
    private var installWatchTask: Task<Void, Never>?

    func markVerified(installed: Bool) {
        let changed = isShortcutInstalled != installed
            || !hasCheckedShortcut
            || (installed && shortcutInstallError != nil)
        isShortcutInstalled = installed
        hasCheckedShortcut = true
        if installed {
            shortcutInstallError = nil
            onBecameInstalled?()
        }
        if changed {
            onChange?()
        }
    }

    func refreshStatus(shortcutName: String) {
        if isCheckingShortcut, inFlightCheckName == shortcutName {
            return
        }
        checkTask?.cancel()
        isCheckingShortcut = true
        inFlightCheckName = shortcutName
        onChange?()

        checkTask = Task { @MainActor [weak self] in
            let installed = await ShortcutInstaller.isShortcutInstalled(named: shortcutName)
            guard let self, !Task.isCancelled else { return }
            self.isShortcutInstalled = installed
            self.hasCheckedShortcut = true
            self.isCheckingShortcut = false
            self.inFlightCheckName = nil
            if installed {
                self.shortcutInstallError = nil
                self.onBecameInstalled?()
            }
            self.onChange?()
        }
    }

    func refreshStatusIfNeeded(provider: RecognitionProvider, shortcutName: String) {
        guard provider == .appleShortcuts, !hasCheckedShortcut, !isCheckingShortcut else { return }
        refreshStatus(shortcutName: shortcutName)
    }

    func installShortcut(named targetName: String, host: DropletHost?) {
        guard !isInstallingShortcut else { return }

        installTask?.cancel()
        isInstallingShortcut = true
        shortcutInstallError = nil
        host?.feedback.play(.tick)
        onChange?()

        installTask = Task { @MainActor [weak self] in
            do {
                let signedURL = try await ShortcutInstaller.buildSignedShortcutFile(named: targetName)
                guard let self, !Task.isCancelled else { return }

                let opened = host?.workspace.open(signedURL) ?? false
                self.isInstallingShortcut = false

                if opened {
                    host?.log.info("Opened signed shortcut installer for \"\(targetName)\"")
                    self.startWatchingForInstall(expectedName: targetName, host: host)
                } else {
                    self.shortcutInstallError = "Could not open Apple Shortcuts to add \"\(targetName)\"."
                    host?.feedback.play(.failure)
                }
                self.onChange?()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.isInstallingShortcut = false
                self.shortcutInstallError = "Couldn't sign the shortcut automatically. Add it in Apple Shortcuts below."
                host?.log.error("Shortcut auto-install failed: \(error.localizedDescription)")
                host?.feedback.play(.failure)
                _ = self.openShortcutsApp(provider: .appleShortcuts, expectedName: targetName, host: host)
                self.onChange?()
            }
        }
    }

    @discardableResult
    func openShortcutsApp(
        provider: RecognitionProvider,
        expectedName: String,
        host: DropletHost?
    ) -> Bool {
        let shortcutsApp = URL(fileURLWithPath: "/System/Applications/Shortcuts.app")
        let opened = host?.workspace.open(shortcutsApp) ?? false
        host?.feedback.play(opened ? .tick : .failure)
        if opened, provider == .appleShortcuts, !isShortcutInstalled {
            startWatchingForInstall(expectedName: expectedName, host: host)
        }
        return opened
    }

    func cancelPendingChecks() {
        let wasChecking = isCheckingShortcut
        checkTask?.cancel()
        checkTask = nil
        inFlightCheckName = nil
        isCheckingShortcut = false
        installWatchTask?.cancel()
        installWatchTask = nil
        if wasChecking {
            onChange?()
        }
    }

    func detach() {
        checkTask?.cancel()
        checkTask = nil
        inFlightCheckName = nil
        installTask?.cancel()
        installTask = nil
        installWatchTask?.cancel()
        installWatchTask = nil
        isInstallingShortcut = false
        shortcutInstallError = nil
        ShortcutInstaller.cleanupArtifacts()
        onChange?()
    }

    private func startWatchingForInstall(expectedName: String, host: DropletHost?) {
        installWatchTask?.cancel()

        installWatchTask = Task { @MainActor [weak self] in
            for _ in 0..<30 {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                let installed = await ShortcutInstaller.isShortcutInstalled(named: expectedName)
                guard !Task.isCancelled else { return }
                self.isShortcutInstalled = installed
                self.hasCheckedShortcut = true
                if installed {
                    self.shortcutInstallError = nil
                    host?.feedback.play(.success)
                    self.onBecameInstalled?()
                    self.onChange?()
                    return
                }
                self.onChange?()
            }
        }
    }
}

//
//  ShazamKitRecognitionBackend.swift
//  Presto
//

@preconcurrency import AVFoundation
import CoreAudio
import DroppyKit
import Foundation
@preconcurrency import ShazamKit

/// Direct native Apple ShazamKit streaming recognition backend.
@MainActor
final class ShazamKitRecognitionBackend: RecognitionBackend {
    let provider: RecognitionProvider = .shazamKit

    private static let listeningTimeout: Duration = .seconds(18)
    private static let maxNoMatchAttempts = 3

    private let audioCapture: AudioCaptureController
    private var shazamSession: SHSession?
    private var shazamDelegate: ShazamDelegateBridge?
    private var timeoutTask: Task<Void, Never>?
    private var activeContinuation: CheckedContinuation<RecognitionOutcome, any Error>?
    private var activeToken: UUID?
    private var noMatchAttemptCount = 0

    init(audioCapture: AudioCaptureController) {
        self.audioCapture = audioCapture
    }

    func recognize(
        context: RecognitionRunContext,
        onWaveformLevels: @escaping @MainActor ([CGFloat]) -> Void
    ) async throws -> RecognitionOutcome {
        stop()
        try await validatePermissions(for: context.inputMode, host: context.host)
        try Task.checkCancellation()

        let token = UUID()
        activeToken = token
        noMatchAttemptCount = 0

        let session = SHSession()
        let bridge = ShazamDelegateBridge(
            onMatch: { [weak self] item in
                Task { @MainActor [weak self] in
                    guard let self, self.activeToken == token else { return }
                    self.complete(with: .success(.matched(MatchedSong(item: item))))
                }
            },
            onNoMatch: { [weak self] error in
                Task { @MainActor [weak self] in
                    self?.handleNoMatch(error: error, token: token, host: context.host)
                }
            }
        )
        session.delegate = bridge
        shazamSession = session
        shazamDelegate = bridge

        let meter = audioCapture.levelMeter
        let sessionBox = SendableSessionBox(session)
        let bufferHandler: @Sendable (AVAudioPCMBuffer, AVAudioTime?) -> Void = { [weak self] buffer, time in
            sessionBox.matchStreamingBuffer(buffer, at: time)
            if let levels = meter.process(buffer: buffer) {
                Task { @MainActor [weak self] in
                    guard let self, self.activeToken == token else { return }
                    onWaveformLevels(levels)
                }
            }
        }

        do {
            try await audioCapture.startCapture(
                mode: context.inputMode,
                preferredDeviceID: context.preferredMicrophoneDeviceID,
                host: context.host,
                onBuffer: bufferHandler
            )
        } catch is CancellationError {
            stop()
            throw RecognitionBackendFailure.cancelled
        } catch let error as SystemAudioCapturer.CaptureError {
            stop()
            switch error {
            case .permissionDenied:
                throw RecognitionBackendFailure.error(.systemAudioPermissionDenied)
            case .noDisplayAvailable, .invalidAudioFormat, .coreAudioFailed:
                throw RecognitionBackendFailure.error(.systemAudioUnavailable)
            }
        } catch is MicrophoneAudioCapturer.CaptureError {
            stop()
            throw RecognitionBackendFailure.error(.microphoneUnavailable)
        } catch {
            stop()
            throw RecognitionBackendFailure.error(.captureFailed(error.localizedDescription))
        }

        if Task.isCancelled {
            stop()
            throw RecognitionBackendFailure.cancelled
        }

        timeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.listeningTimeout)
            } catch {
                return
            }
            guard let self, self.activeToken == token else { return }
            self.complete(with: .success(.noMatch))
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard self.activeToken == token else {
                    continuation.resume(throwing: RecognitionBackendFailure.cancelled)
                    return
                }
                self.activeContinuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.activeToken == token else { return }
                self.complete(with: .failure(RecognitionBackendFailure.cancelled))
            }
        }
    }

    func stop() {
        activeToken = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        audioCapture.stop()
        shazamSession?.delegate = nil
        shazamSession = nil
        shazamDelegate = nil
        if let continuation = activeContinuation {
            activeContinuation = nil
            continuation.resume(throwing: RecognitionBackendFailure.cancelled)
        }
    }

    private func complete(with result: Result<RecognitionOutcome, any Error>) {
        activeToken = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        audioCapture.stop()
        shazamSession?.delegate = nil
        shazamSession = nil
        shazamDelegate = nil

        guard let continuation = activeContinuation else { return }
        activeContinuation = nil
        continuation.resume(with: result)
    }

    private func handleNoMatch(error: (any Error)?, token: UUID, host: DropletHost?) {
        guard activeToken == token else { return }

        if let error {
            let nsError = error as NSError
            host?.log.error(
                "ShazamKit match error (\(nsError.domain) \(nsError.code)): \(nsError.localizedDescription)"
            )

            if Self.isAuthorizationError(nsError) {
                complete(with: .failure(RecognitionBackendFailure.error(.shazamKitNotAuthorized)))
                return
            }

            if let shError = error as? SHError {
                switch shError.code {
                case .signatureDurationInvalid:
                    noMatchAttemptCount += 1
                    if noMatchAttemptCount >= Self.maxNoMatchAttempts {
                        complete(with: .success(.noMatch))
                    }
                default:
                    complete(with: .failure(RecognitionBackendFailure.error(.catalogFailed(shError.localizedDescription))))
                }
                return
            }

            complete(with: .failure(RecognitionBackendFailure.error(.catalogFailed(error.localizedDescription))))
            return
        }

        noMatchAttemptCount += 1
        if noMatchAttemptCount >= Self.maxNoMatchAttempts {
            complete(with: .success(.noMatch))
        }
    }

    private func validatePermissions(for mode: AudioInputMode, host: DropletHost?) async throws {
        guard let host else { return }
        switch mode {
        case .microphone:
            guard host.isGranted(.microphone) else {
                throw RecognitionBackendFailure.error(.microphonePermissionDenied)
            }
            let status = await resolvePermission(.microphone, host: host)
            switch status {
            case .granted:
                break
            case .denied, .notDetermined:
                throw RecognitionBackendFailure.error(.microphonePermissionDenied)
            case .unavailable:
                throw RecognitionBackendFailure.error(.microphoneUnavailable)
            @unknown default:
                throw RecognitionBackendFailure.error(.microphoneUnavailable)
            }

        case .systemAudio:
            guard host.isGranted(.screenCapture) else {
                throw RecognitionBackendFailure.error(.systemAudioPermissionDenied)
            }
            if #unavailable(macOS 14.2) {
                let status = await resolvePermission(.screenCapture, host: host)
                guard status == .granted else {
                    throw RecognitionBackendFailure.error(.systemAudioPermissionDenied)
                }
            }
        }
    }

    private func resolvePermission(
        _ permission: DropletPermission,
        host: DropletHost
    ) async -> DropletPermissionStatus {
        let current = host.permissions.status(for: permission)
        return current == .notDetermined ? await host.permissions.request(permission) : current
    }

    static func isAuthorizationError(_ error: NSError) -> Bool {
        if let debug = error.userInfo[NSDebugDescriptionErrorKey] as? String,
           debug.localizedCaseInsensitiveContains("entitlement") {
            return true
        }
        if error.localizedDescription.localizedCaseInsensitiveContains("entitlement") {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            if let statusCode = underlying.userInfo["AMSStatusCode"] as? Int,
               statusCode == 401 || statusCode == 404 {
                return true
            }
            if underlying.domain == "AMSErrorDomain",
               underlying.code == 306 || underlying.code == 301 {
                return true
            }
        }
        return false
    }
}

private final class SendableSessionBox: @unchecked Sendable {
    private weak var session: SHSession?

    init(_ session: SHSession) {
        self.session = session
    }

    func matchStreamingBuffer(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime?) {
        session?.matchStreamingBuffer(buffer, at: time)
    }
}

private final class ShazamDelegateBridge: NSObject, SHSessionDelegate, @unchecked Sendable {
    private let onMatch: @Sendable (SHMatchedMediaItem) -> Void
    private let onNoMatch: @Sendable ((any Error)?) -> Void

    init(
        onMatch: @escaping @Sendable (SHMatchedMediaItem) -> Void,
        onNoMatch: @escaping @Sendable ((any Error)?) -> Void
    ) {
        self.onMatch = onMatch
        self.onNoMatch = onNoMatch
    }

    func session(_ session: SHSession, didFind match: SHMatch) {
        guard let item = match.mediaItems.first else {
            onNoMatch(nil)
            return
        }
        onMatch(item)
    }

    func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature, error: (any Error)?) {
        onNoMatch(error)
    }
}

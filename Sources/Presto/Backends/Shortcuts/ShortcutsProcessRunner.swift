//
//  ShortcutsProcessRunner.swift
//  Presto
//

import Darwin
import Foundation
import os

/// Runs macOS's `/usr/bin/shortcuts` CLI with a strict deadline, asynchronous
/// pipe draining, and full process-group teardown (DroppyKit GoodCitizen pattern).
enum ShortcutsProcessRunner: Sendable {
    struct Output: Sendable {
        let stdout: Data
        let stderr: Data
        let exitStatus: Int32
    }

    enum RunnerError: Error, LocalizedError, Sendable {
        case cliUnavailable
        case cancelled
        case timedOut

        var errorDescription: String? {
            switch self {
            case .cliUnavailable:
                "macOS Shortcuts CLI (/usr/bin/shortcuts) is not available."
            case .cancelled:
                "Song recognition was cancelled."
            case .timedOut:
                "Shortcut timed out before returning a match."
            }
        }
    }

    static let executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")

    static var isCLIAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: executableURL.path)
    }

    static func run(arguments: [String], timeout: Duration) async throws -> Output {
        guard isCLIAvailable else {
            throw RunnerError.cliUnavailable
        }

        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let (exits, exitContinuation) = AsyncStream.makeStream(of: Process.TerminationReason.self)
        process.terminationHandler = makeShortcutsTerminationHandler(continuation: exitContinuation)

        try process.run()

        // Negative pid signals the entire process group started by `Process`, never Droppy.
        let group = -process.processIdentifier
        let timedOutFlag = OSAllocatedUnfairLock(initialState: false)

        let deadline = Task {
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            timedOutFlag.withLock { $0 = true }
            kill(group, SIGTERM)
            try? await Task.sleep(for: .seconds(2))
            kill(group, SIGKILL)
        }
        defer { deadline.cancel() }

        return try await withTaskCancellationHandler {
            async let stdoutData: Data = readPipeToEnd(stdoutPipe)
            async let stderrData: Data = readPipeToEnd(stderrPipe)

            var terminatedBySignal = false
            for await reason in exits {
                if reason == .uncaughtSignal {
                    terminatedBySignal = true
                }
            }

            let out = await stdoutData
            let err = await stderrData

            if Task.isCancelled {
                throw RunnerError.cancelled
            }
            if timedOutFlag.withLock({ $0 }) {
                throw RunnerError.timedOut
            }
            if terminatedBySignal {
                throw RunnerError.cancelled
            }

            return Output(stdout: out, stderr: err, exitStatus: process.terminationStatus)
        } onCancel: {
            kill(group, SIGTERM)
        }
    }

    private static func readPipeToEnd(_ pipe: Pipe) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: data)
            }
        }
    }
}

/// Built outside any actor so Foundation's background queue callback never
/// traps on `@MainActor` isolation on macOS 27.
private nonisolated func makeShortcutsTerminationHandler(
    continuation: AsyncStream<Process.TerminationReason>.Continuation
) -> @Sendable (Process) -> Void {
    { finished in
        finished.terminationHandler = nil
        continuation.yield(finished.terminationReason)
        continuation.finish()
    }
}

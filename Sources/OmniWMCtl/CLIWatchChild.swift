// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
import OmniWMIPC

final class CLIWatchProcessState: @unchecked Sendable {
    private let lock = NSLock()
    private var currentProcess: Process?
    private var terminated = false

    var isTerminated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return terminated
    }

    func set(_ process: Process) {
        lock.lock()
        currentProcess = process
        let shouldTerminate = terminated
        lock.unlock()

        if shouldTerminate, process.isRunning {
            process.terminate()
        }
    }

    func clear(_ process: Process) {
        lock.lock()
        if currentProcess === process {
            currentProcess = nil
        }
        lock.unlock()
    }

    func terminateCurrent() {
        lock.lock()
        terminated = true
        let process = currentProcess
        lock.unlock()

        guard let process, process.isRunning else { return }
        process.terminate()
    }
}

enum CLIWatchChild {
    enum Failure: Error {
        case childLaunch(Error)
    }

    enum WatchTerminationReason: Sendable, Equatable {
        case exit
        case uncaughtSignal
        case unknown
    }

    struct WatchChildResult: Sendable, Equatable {
        let terminationReason: WatchTerminationReason
        let terminationStatus: Int32
    }

    static func run(
        event: IPCEventEnvelope,
        childArguments: [String],
        processState: CLIWatchProcessState
    ) async throws -> WatchChildResult {
        guard let executableName = childArguments.first else {
            throw POSIXError(.EINVAL)
        }

        let process = Process()
        let stdinPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError
        process.executableURL = URL(fileURLWithPath: try resolveExecutablePath(named: executableName))
        process.arguments = Array(childArguments.dropFirst())
        process.environment = childEnvironment(for: event)

        let payload = try IPCWire.encodeEventLine(event)
        try Task.checkCancellation()
        if processState.isTerminated {
            try? stdinPipe.fileHandleForReading.close()
            try? stdinPipe.fileHandleForWriting.close()
            throw CancellationError()
        }
        do {
            try process.run()
        } catch {
            try? stdinPipe.fileHandleForReading.close()
            try? stdinPipe.fileHandleForWriting.close()
            throw error
        }
        try? stdinPipe.fileHandleForReading.close()
        processState.set(process)
        defer {
            processState.clear(process)
        }

        async let writeError = writePayload(payload, to: stdinPipe.fileHandleForWriting)
        let result = await waitForTermination(of: process)
        process.terminationHandler = nil
        processState.clear(process)

        if let error = await writeError, !isBrokenPipeError(error) {
            throw error
        }

        return result
    }

    private static func writePayload(_ payload: Data, to handle: FileHandle) async -> Error? {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.barut.OmniWM.cli.watch.stdin", qos: .userInitiated)
            queue.async {
                let fd = handle.fileDescriptor
                _ = fcntl(fd, F_SETNOSIGPIPE, 1)
                var failure: Error?
                payload.withUnsafeBytes { bytes in
                    var offset = 0
                    while offset < bytes.count {
                        let written = Darwin.write(
                            fd,
                            bytes.baseAddress?.advanced(by: offset),
                            bytes.count - offset
                        )
                        if written > 0 {
                            offset += written
                        } else if written < 0, errno == EINTR {
                            continue
                        } else {
                            let code = written < 0 ? (POSIXErrorCode(rawValue: errno) ?? .EIO) : .EIO
                            failure = POSIXError(code)
                            break
                        }
                    }
                }
                try? handle.close()
                continuation.resume(returning: failure)
            }
        }
    }

    private static func isBrokenPipeError(_ error: Error) -> Bool {
        if let posix = error as? POSIXError, posix.code == .EPIPE {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EPIPE)
    }

    private static func waitForTermination(of process: Process) async -> WatchChildResult {
        await withCheckedContinuation { continuation in
            final class ResumeState: @unchecked Sendable {
                private let lock = NSLock()
                private var didResume = false
                private let continuation: CheckedContinuation<WatchChildResult, Never>

                init(continuation: CheckedContinuation<WatchChildResult, Never>) {
                    self.continuation = continuation
                }

                func resumeIfNeeded(with result: WatchChildResult) {
                    lock.lock()
                    let shouldResume = !didResume
                    didResume = true
                    lock.unlock()

                    guard shouldResume else { return }
                    continuation.resume(returning: result)
                }
            }

            let state = ResumeState(continuation: continuation)

            process.terminationHandler = { terminatedProcess in
                state.resumeIfNeeded(
                    with: WatchChildResult(
                        terminationReason: terminationReason(for: terminatedProcess.terminationReason),
                        terminationStatus: terminatedProcess.terminationStatus
                    )
                )
            }

            if !process.isRunning {
                state.resumeIfNeeded(
                    with: WatchChildResult(
                        terminationReason: terminationReason(for: process.terminationReason),
                        terminationStatus: process.terminationStatus
                    )
                )
            }
        }
    }

    private static func terminationReason(for reason: Process.TerminationReason) -> WatchTerminationReason {
        switch reason {
        case .exit:
            return .exit
        case .uncaughtSignal:
            return .uncaughtSignal
        @unknown default:
            return .unknown
        }
    }

    private static func childEnvironment(for event: IPCEventEnvelope) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["OMNIWM_EVENT_CHANNEL"] = event.channel.rawValue
        environment["OMNIWM_EVENT_KIND"] = event.result.kind.rawValue
        environment["OMNIWM_EVENT_ID"] = event.id
        return environment
    }

    static func resolveExecutablePath(
        named executableName: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> String {
        if executableName.contains("/") {
            return executableName
        }

        let pathValue = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        for directory in pathValue.split(separator: ":", omittingEmptySubsequences: false) {
            let candidate = URL(fileURLWithPath: String(directory))
                .appendingPathComponent(executableName)
                .path
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
               !isDirectory.boolValue,
               FileManager.default.isExecutableFile(atPath: candidate)
            {
                return candidate
            }
        }

        throw POSIXError(.ENOENT)
    }

    static func reportFailure(result: WatchChildResult, command: [String]) {
        let commandText = command.joined(separator: " ")
        let message: String

        switch result.terminationReason {
        case .exit:
            message = "omniwmctl watch: child exited with status \(result.terminationStatus): \(commandText)\n"
        case .uncaughtSignal:
            message = "omniwmctl watch: child terminated by signal \(result.terminationStatus): \(commandText)\n"
        case .unknown:
            message = "omniwmctl watch: child terminated unexpectedly: \(commandText)\n"
        }

        try? FileHandle.standardError.write(contentsOf: Data(message.utf8))
    }
}

// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
import Synchronization

struct LauncherProcessResult: Sendable {
    let status: Int32
    let output: Data
    let truncated: Bool
}

final class LauncherExpiry: Sendable {
    private let state = Mutex<(fired: Bool, expire: (@Sendable () -> Void)?)>((false, nil))

    func fire() {
        let expire = state.withLock { state in
            state.fired = true
            return state.expire.take()
        }
        expire?()
    }

    func registerIfPending(_ expire: @escaping @Sendable () -> Void) -> Bool {
        state.withLock { state in
            guard !state.fired else { return false }
            state.expire = expire
            return true
        }
    }

    fileprivate func register(_ expire: @escaping @Sendable () -> Void) {
        if !registerIfPending(expire) { expire() }
    }
}

enum LauncherProcess {
    static let outputReadChunkSize = 8_192
    static let outputReadsPerEvent = 32

    static func configure(_ process: Process, for request: borrowing LauncherLaunchRequest) {
        process.executableURL = URL(fileURLWithPath: request.executable)
        process.arguments = request.arguments
        process.environment = request.environment
        process.currentDirectoryURL = URL(fileURLWithPath: request.directory)
    }

    static func makeNonblocking(_ descriptor: Int32) -> Bool {
        let flags = fcntl(descriptor, F_GETFL)
        guard flags != -1 else { return false }
        return fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) != -1
    }

    static func killDirectChild(_ pid: pid_t) -> Bool {
        pid > 0 && (kill(pid, SIGKILL) == 0 || errno == ESRCH)
    }

    @concurrent
    static func start(_ argv: [String], environment: [String: String]? = nil) async throws {
        let request = try resolve(argv, environment: environment)
        try Task.checkCancellation()
        let process = Process()
        configure(process, for: request)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    static func resolve(
        _ argv: [String],
        environment: [String: String]? = nil
    ) throws(LauncherFailure) -> LauncherLaunchRequest {
        let environment = environment ?? ProcessInfo.processInfo.environment
        let directory = FileManager.default.currentDirectoryPath
        guard let program = argv.first, !program.isEmpty else { throw LauncherFailure("Missing executable.") }
        let executable: String
        if program.hasPrefix("/") {
            executable = program
        } else {
            guard !program.contains("/"), let path = environment["PATH"] else {
                throw LauncherFailure("No executable for '\(program)' on OmniWM's PATH.")
            }
            let workingDirectory = URL(fileURLWithPath: directory, isDirectory: true)
            let folders = path.components(separatedBy: ":")
            guard let match = folders.lazy.map({ folder in
                let base = folder.isEmpty ? workingDirectory : URL(
                    fileURLWithPath: folder,
                    relativeTo: workingDirectory
                )
                return base.appendingPathComponent(program).standardizedFileURL.path
            }).first(where: { candidate in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory)
                    && !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: candidate)
            }) else { throw LauncherFailure("No executable for '\(program)' on OmniWM's PATH.") }
            executable = match
        }
        return LauncherLaunchRequest(
            executable: executable, arguments: Array(argv.dropFirst()), directory: directory, environment: environment
        )
    }

    static func run(
        executable: String,
        arguments: [String],
        environment: [String: String],
        directory: String? = nil,
        deadline: TimeInterval? = nil,
        expiry: LauncherExpiry? = nil,
        outputLimit: Int = 65_536,
        captureStandardError: Bool = true
    ) async throws -> LauncherProcessResult {
        let request = LauncherLaunchRequest(
            executable: executable, arguments: arguments,
            directory: directory ?? FileManager.default.currentDirectoryPath, environment: environment
        )
        try Task.checkCancellation()
        let operation = try Operation(request: request, outputLimit: outputLimit)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                operation.start(
                    deadline: deadline,
                    expiry: expiry,
                    captureStandardError: captureStandardError,
                    continuation: continuation
                )
            }
        } onCancel: {
            operation.cancel()
        }
    }

    private struct State {
        var output = Data()
        var truncated = false
        var reachedEOF = false
        var started = false
        var finished = false
        var cancelled = false
        var failure: Error?
        var continuation: CheckedContinuation<LauncherProcessResult, Error>?
    }

    final class Operation: Sendable {
        private let state = Mutex(State())
        private let process = Process()
        private let pipe: Pipe
        private let queue: DispatchQueue
        private let descriptor: Int32
        private let outputLimit: Int
        private nonisolated(unsafe) var reader: DispatchSourceRead?
        private nonisolated(unsafe) var timer: DispatchSourceTimer?

        init(request: LauncherLaunchRequest, outputLimit: Int) throws {
            let pipe = Pipe()
            let queue = DispatchQueue(label: "com.omniwm.launcher.process", qos: .userInitiated)
            descriptor = pipe.fileHandleForReading.fileDescriptor
            guard LauncherProcess.makeNonblocking(descriptor) else {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
                throw LauncherFailure("The command output pipe could not be configured.")
            }
            self.pipe = pipe
            self.queue = queue
            self.outputLimit = outputLimit
            LauncherProcess.configure(process, for: request)
        }

        deinit {
            if !state.withLock({ $0.started }) {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
            }
        }

        func start(
            deadline: TimeInterval?, expiry: LauncherExpiry? = nil, captureStandardError: Bool,
            continuation: CheckedContinuation<LauncherProcessResult, Error>
        ) {
            queue.async { [self] in
                guard prepareStart(
                    deadline: deadline,
                    captureStandardError: captureStandardError,
                    continuation: continuation
                ) else { return }
                do {
                    try process.run()
                } catch {
                    try? pipe.fileHandleForWriting.close()
                    finish(failure: LauncherFailure(error.localizedDescription))
                    return
                }
                expiry?.register { [weak self] in
                    guard let self else { return }
                    queue.async { self.expire() }
                }
                do {
                    try pipe.fileHandleForWriting.close()
                } catch {
                    if process.isRunning {
                        _ = LauncherProcess.killDirectChild(process.processIdentifier)
                    }
                    finish(failure: LauncherFailure(error.localizedDescription))
                }
            }
        }

        private func prepareStart(
            deadline: TimeInterval?,
            captureStandardError: Bool,
            continuation: CheckedContinuation<LauncherProcessResult, Error>
        ) -> Bool {
            let cancelledBeforeStart = state.withLock { state in
                state.started = true
                state.continuation = continuation
                return state.cancelled
            }
            guard !cancelledBeforeStart else {
                try? pipe.fileHandleForWriting.close()
                try? pipe.fileHandleForReading.close()
                finish(failure: CancellationError())
                return false
            }
            let reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            self.reader = reader
            self.timer = timer
            reader.setCancelHandler { [pipe] in try? pipe.fileHandleForReading.close() }
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = captureStandardError ? pipe : FileHandle.nullDevice
            reader.setEventHandler { self.drain(final: false) }
            process.terminationHandler = { process in
                self.queue.async { self.finish(status: process.terminationStatus) }
            }
            timer.setEventHandler { self.expire() }
            if let deadline { timer.schedule(deadline: .now() + deadline) }
            reader.resume()
            timer.resume()
            return true
        }

        func cancel() {
            queue.async { [self] in
                let shouldKill = state.withLock { state -> Bool in
                    state.cancelled = true
                    guard !state.finished else { return false }
                    if state.failure == nil {
                        state.failure = CancellationError()
                    }
                    return true
                }
                guard shouldKill, process.isRunning else { return }
                _ = LauncherProcess.killDirectChild(process.processIdentifier)
            }
        }

        private func drain(final: Bool) {
            let shouldDrain = state.withLock { !$0.reachedEOF && !$0.finished }
            guard shouldDrain else { return }
            let collectsOutput = state.withLock { $0.continuation != nil }
            let maxReads = final
                ? max(LauncherProcess.outputReadsPerEvent, outputLimit / LauncherProcess.outputReadChunkSize + 2)
                : LauncherProcess.outputReadsPerEvent
            var buffer = [UInt8](repeating: 0, count: LauncherProcess.outputReadChunkSize)
            for _ in 0 ..< maxReads {
                let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
                if count > 0 {
                    guard collectsOutput else { continue }
                    let stopEarly = state.withLock { state -> Bool in
                        let remaining = max(0, outputLimit - state.output.count)
                        state.output.append(contentsOf: buffer.prefix(min(remaining, count)))
                        if count > remaining { state.truncated = true }
                        return final && state.truncated
                    }
                    if stopEarly { return }
                } else if count == 0 {
                    state.withLock { $0.reachedEOF = true }
                    reader?.cancel()
                    return
                } else if errno == EINTR {
                    continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                } else {
                    state
                        .withLock {
                            $0.failure = LauncherFailure("The command output could not be read.")
                        }
                    return
                }
            }
        }

        private func expire() {
            guard process.isRunning else { return }
            state
                .withLock {
                    $0
                        .failure =
                        LauncherFailure("The shell did not finish loading its environment in time.")
                }
            if !LauncherProcess.killDirectChild(process.processIdentifier) {
                let failure = LauncherFailure("The timed-out shell could not be stopped.")
                state.withLock { $0.failure = failure }
                finish(failure: failure)
            }
        }

        private func finish(status: Int32? = nil, failure: Error? = nil) {
            if reader != nil {
                drain(final: true)
            }
            let completion: (
                CheckedContinuation<LauncherProcessResult, Error>?,
                Result<LauncherProcessResult, Error>
            )? =
                state.withLock { state in
                    guard !state.finished else { return nil }
                    state.finished = true
                    let continuation = state.continuation.take()
                    if let failure = failure ?? state.failure {
                        return (continuation, .failure(failure))
                    }
                    return (continuation, .success(LauncherProcessResult(
                        status: status ?? -1,
                        output: state.output,
                        truncated: state.truncated
                    )))
                }
            guard let (continuation, result) = completion else { return }
            timer?.cancel()
            timer?.setEventHandler(handler: nil)
            timer = nil
            reader?.setEventHandler(handler: nil)
            reader?.cancel()
            reader = nil
            process.terminationHandler = nil
            continuation?.resume(with: result)
        }
    }
}

struct LauncherEnvironment: Sendable {
    let shell: LauncherShell
    let executable: String
    let values: [String: String]

    static func load(configuration: LauncherConfiguration, helperExecutable: URL? = nil) async throws -> Self {
        let inherited = ProcessInfo.processInfo.environment
        let resolved = try LauncherPaths.shell(
            configuration.shell, executable: configuration.shellExecutable, environment: inherited
        )
        let marker = "OMNIWM_ENV_" + UUID().uuidString
        let helper = try LauncherHelperExecutable(executable: helperExecutable)
        defer { helper.remove() }
        let command = helper.executable.path + " __environment " + marker
        let result = try await LauncherProcess.run(
            executable: resolved.path,
            arguments: resolved.kind.commandArguments(command, interactive: true),
            environment: inherited,
            directory: FileManager.default.homeDirectoryForCurrentUser.path,
            deadline: 10,
            outputLimit: 1_048_576,
            captureStandardError: false
        )
        let prefix = Data((marker + "\0").utf8)
        guard result.status == 0, !result.truncated, let range = result.output.range(of: prefix) else {
            throw LauncherFailure("The selected shell could not provide its environment.")
        }
        var values: [String: String] = [:]
        for item in result.output[range.upperBound...].split(separator: 0) {
            guard let separator = item.firstIndex(of: 61) else { continue }
            let key = String(decoding: item[..<separator], as: UTF8.self)
            values[key] = String(decoding: item[item.index(after: separator)...], as: UTF8.self)
        }
        guard let path = values["PATH"], !path.isEmpty else {
            throw LauncherFailure("The selected shell did not provide PATH.")
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var seen: Set<String> = []
        let folders = path.split(separator: ":").map(String.init)
            + LauncherPaths.binFolders(home: home, environment: values) + configuration.cliFolders
            .map(LauncherPaths.expanded)
        values["PATH"] = folders.filter { $0.hasPrefix("/") && seen.insert($0).inserted }.joined(separator: ":")
        values["SHELL"] = resolved.path
        return Self(shell: resolved.kind, executable: resolved.path, values: values)
    }
}

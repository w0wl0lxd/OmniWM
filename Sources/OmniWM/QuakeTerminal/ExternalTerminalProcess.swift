// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
import OmniWMIPC
import Synchronization

enum ExternalTerminalProcess {
    struct Output: Sendable, Equatable {
        let status: Int32
        let data: Data
    }

    static let maximumSocketPathLength = 103
    static let maximumOutputLength: UInt64 = 4096

    static func bundledExecutable(_ name: String, in application: URL?) -> URL? {
        guard let executable = application?.appendingPathComponent("Contents/MacOS/\(name)", isDirectory: false),
              FileManager.default.isExecutableFile(atPath: executable.path)
        else { return nil }
        return executable
    }

    static func socketPath(directory: String) -> String {
        URL(fileURLWithPath: IPCSocketPath.resolvedPath())
            .deletingLastPathComponent()
            .appendingPathComponent(directory, isDirectory: true)
            .appendingPathComponent("control.sock", isDirectory: false)
            .path
    }

    static func make(_ executable: URL, _ arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    static func capture(_ executable: URL, _ arguments: [String], deadline: Duration? = nil) async -> Output? {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("omniwm-terminal-\(UUID().uuidString).out")
        guard FileManager.default.createFile(
            atPath: outputURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        ) else {
            return nil
        }
        let output: FileHandle
        do {
            output = try FileHandle(forWritingTo: outputURL)
        } catch {
            CommandCapture.remove(outputURL)
            return nil
        }
        let process = make(executable, arguments)
        process.standardOutput = output
        let capture = CommandCapture(destination: .init(handle: output, url: outputURL))
        return await withCheckedContinuation { continuation in
            capture.run(process, deadline: deadline, continuation)
        }
    }

    static func status(_ executable: URL, _ arguments: [String], deadline: Duration) async -> Int32? {
        let process = make(executable, arguments)
        let capture = CommandCapture(destination: nil)
        let output = await withCheckedContinuation { continuation in
            capture.run(process, deadline: deadline, continuation)
        }
        return output?.status
    }
}

private final class CommandCapture: Sendable {
    private static let forceKillGracePeriod: Duration = .milliseconds(250)

    struct Destination: Sendable {
        let handle: FileHandle
        let url: URL
    }

    private struct State {
        var continuation: CheckedContinuation<ExternalTerminalProcess.Output?, Never>?
        var process: Process?
        var deadline: Task<Void, Never>?
        var destination: Destination?
    }

    private let state: Mutex<State>

    init(destination: Destination?) {
        state = Mutex(State(destination: destination))
    }

    func run(
        _ process: Process,
        deadline: Duration?,
        _ continuation: CheckedContinuation<ExternalTerminalProcess.Output?, Never>
    ) {
        state.withLock {
            $0.continuation = continuation
            $0.process = process
        }
        process.terminationHandler = { [self] finished in
            finish(status: finished.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            finish(status: nil)
            return
        }
        guard let deadline else { return }
        let timer = Task { [weak self] in
            do {
                try await Task.sleep(for: deadline)
            } catch {
                return
            }
            self?.expire()
        }
        let armed = state.withLock { state in
            guard state.process != nil else { return false }
            state.deadline = timer
            return true
        }
        if !armed {
            timer.cancel()
        }
    }

    private func finish(status: Int32?) {
        let (continuation, process, destination) = state.withLock { state in
            state.deadline?.cancel()
            state.deadline = nil
            let claimed = (state.continuation, state.process, state.destination)
            state.continuation = nil
            state.process = nil
            state.destination = nil
            return claimed
        }
        process?.terminationHandler = nil
        guard let continuation else {
            if let destination {
                cleanup(destination)
            }
            return
        }
        let result = collect(status: status, destination: destination)
        continuation.resume(returning: result)
    }

    private func expire() {
        let (continuation, process, destination) = state.withLock { state in
            let claimed = (state.continuation, state.process, state.destination)
            state.continuation = nil
            state.deadline = nil
            state.process = nil
            state.destination = nil
            return claimed
        }
        guard let continuation else { return }
        if let destination {
            cleanup(destination)
        }
        if let process {
            process.terminationHandler = nil
            terminateWithEscalation(process)
        }
        continuation.resume(returning: nil)
    }

    private func terminateWithEscalation(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        guard process.isRunning else { return }
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: Self.forceKillGracePeriod)
            guard process.isRunning else { return }
            let pid = process.processIdentifier
            if pid > 0 {
                _ = Darwin.kill(pid, SIGKILL)
            }
        }
    }

    private func cleanup(_ destination: Destination) {
        defer { Self.remove(destination.url) }
        do {
            try destination.handle.close()
        } catch {
            Log.terminal.error("Could not close terminal control output: \(error.localizedDescription)")
        }
    }

    private func collect(status: Int32?, destination: Destination?) -> ExternalTerminalProcess.Output? {
        guard let destination else {
            return status.map { ExternalTerminalProcess.Output(status: $0, data: Data()) }
        }
        defer { Self.remove(destination.url) }
        do {
            try destination.handle.close()
            guard let status else { return nil }
            let attributes = try FileManager.default.attributesOfItem(atPath: destination.url.path)
            guard let size = attributes[.size] as? NSNumber,
                  size.uint64Value <= ExternalTerminalProcess.maximumOutputLength
            else { return nil }
            return try ExternalTerminalProcess.Output(status: status, data: Data(contentsOf: destination.url))
        } catch {
            Log.terminal.error("Could not read terminal control output: \(error.localizedDescription)")
            return nil
        }
    }

    static func remove(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Log.terminal.error("Could not remove terminal control output: \(error.localizedDescription)")
        }
    }
}

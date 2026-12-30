// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
import OmniWMIPC

struct OwnedFileDescriptor: ~Copyable {
    let rawValue: Int32

    deinit {
        Darwin.close(rawValue)
    }

    consuming func relinquish() -> Int32 {
        let descriptor = rawValue
        discard self
        return descriptor
    }
}

protocol IPCServerLifecycle: AnyObject {
    @MainActor func start() throws
    @MainActor func stop()
}

actor IPCConnectionRegistry {
    private var connections: [UUID: IPCConnection] = [:]
    private var isStopped = false

    func insert(_ connection: IPCConnection) -> Bool {
        guard !isStopped else { return false }
        connections[connection.id] = connection
        return true
    }

    func remove(id: UUID) {
        connections.removeValue(forKey: id)
    }

    func stopAll() async {
        isStopped = true
        let currentConnections = Array(connections.values)
        connections.removeAll()
        for connection in currentConnections {
            await connection.stop()
        }
    }
}

final class IPCServer: IPCServerLifecycle {
    let socketPath: String

    private let controller: WMController
    private let bridge: IPCApplicationBridge
    private let authorizationToken: String
    private let connectionRegistry = IPCConnectionRegistry()
    private let queue = DispatchQueue(label: "com.barut.OmniWM.ipc.server")
    private let fileManager: FileManager
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var acceptCancelGroup: DispatchGroup?
    private var acceptSourceResumed = false
    private var ownsSocketFile = false
    private var ownsSecretFile = false

    @MainActor
    init(
        controller: WMController,
        socketPath: String = IPCSocketPath.resolvedPath(),
        fileManager: FileManager = .default,
        versionProvider: @escaping () -> String? = { Bundle.main.appVersion },
        sessionToken: String = UUID().uuidString,
        authorizationToken: String = UUID().uuidString
    ) {
        self.controller = controller
        self.socketPath = socketPath
        self.fileManager = fileManager
        self.authorizationToken = authorizationToken
        bridge = IPCApplicationBridge(
            controller: controller,
            appVersion: versionProvider(),
            sessionToken: sessionToken,
            authorizationToken: authorizationToken
        )
    }

    @MainActor
    func start() throws {
        try ensureSocketDirectoryExists()
        try Self.removeExistingSocketIfNeeded(at: socketPath)

        do {
            try bindAndPrepareAcceptSource()
        } catch {
            Log.ipc.error("Failed to bind IPC socket at \(socketPath): \(error.localizedDescription)")
            stop()
            throw error
        }

        do {
            try writeAuthorizationToken()
            queue.sync {
                ownsSecretFile = true
            }
        } catch {
            Log.ipc.errorPrivate(
                "Failed to write IPC authorization token",
                detail: "\(secretPath): \(error.localizedDescription)"
            )
            stop()
            throw error
        }

        resumeAcceptSource()

        controller.ipcApplicationBridge = bridge
        Log.ipc.notice("IPC server listening on \(self.socketPath)")
    }

    @MainActor
    func stop() {
        if controller.ipcApplicationBridge === bridge {
            controller.ipcApplicationBridge = nil
        }
        let bridge = self.bridge
        let connectionRegistry = self.connectionRegistry
        Task {
            await bridge.shutdown()
            await connectionRegistry.stopAll()
        }

        stopAcceptSourceAndCleanup()
    }

    private func bindAndPrepareAcceptSource() throws {
        var bindError: Error?
        queue.sync {
            do {
                let listeningSocket = try Self.makeListeningSocket(at: socketPath)
                let fd = listeningSocket.relinquish()
                listenFD = fd
                ownsSocketFile = true

                let cancelGroup = DispatchGroup()
                cancelGroup.enter()
                let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
                source.setEventHandler(handler: makeAcceptSourceHandler())
                source.setCancelHandler(handler: Self.makeCancelSourceHandler(fd: fd, cancelGroup: cancelGroup))
                acceptCancelGroup = cancelGroup
                acceptSource = source
                acceptSourceResumed = false
            } catch {
                bindError = error
            }
        }
        if let bindError {
            throw bindError
        }
    }

    private func resumeAcceptSource() {
        queue.sync {
            guard let source = acceptSource, !acceptSourceResumed else { return }
            acceptSourceResumed = true
            source.resume()
        }
    }

    private func stopAcceptSourceAndCleanup() {
        let cancelGroup: DispatchGroup? = queue.sync {
            listenFD = -1
            let source = acceptSource
            acceptSource = nil
            let group = acceptCancelGroup
            acceptCancelGroup = nil
            let wasResumed = acceptSourceResumed
            acceptSourceResumed = false
            let shouldUnlinkSocket = ownsSocketFile
            ownsSocketFile = false
            let shouldUnlinkSecret = ownsSecretFile
            ownsSecretFile = false

            if shouldUnlinkSocket {
                _ = unlink(socketPath)
            }
            if shouldUnlinkSecret {
                _ = unlink(secretPath)
            }

            guard let source else { return nil }
            source.cancel()
            if !wasResumed {
                source.resume()
            }
            return group
        }
        cancelGroup?.wait()
    }

    private static func makeCancelSourceHandler(
        fd: Int32,
        cancelGroup: DispatchGroup
    ) -> () -> Void {
        {
            if fd >= 0 {
                _ = Darwin.close(fd)
            }
            cancelGroup.leave()
        }
    }

    private func makeAcceptSourceHandler() -> () -> Void {
        { [weak self] in
            self?.acceptConnections()
        }
    }

    private func acceptConnections() {
        guard listenFD >= 0 else { return }

        while true {
            let clientFD = accept(listenFD, nil, nil)
            if clientFD < 0 {
                let code = errno
                if code == EINTR || code == ECONNABORTED {
                    continue
                }
                if code == EAGAIN || code == EWOULDBLOCK {
                    break
                }
                Log.ipc.error("IPC accept failed on \(socketPath): errno=\(code)")
                return
            }

            let clientSocket = OwnedFileDescriptor(rawValue: clientFD)
            let authorized = Self.isCurrentUser(clientSocket.rawValue)
            if !authorized {
                Log.ipc.notice("Rejected IPC connection from unauthorized peer on \(self.socketPath)")
            }
            guard let handle = Self.makeConnectionHandle(
                from: clientSocket,
                authorized: authorized
            ) else { continue }
            let connectionRegistry = self.connectionRegistry
            let bridge = self.bridge
            Task {
                let connection = IPCConnection(
                    handle: handle,
                    bridge: bridge,
                    onClose: { id in
                        Task {
                            await connectionRegistry.remove(id: id)
                        }
                    }
                )

                guard await connectionRegistry.insert(connection) else {
                    await connection.stop()
                    return
                }
                await connection.start()
            }
        }
    }

    @MainActor
    private func ensureSocketDirectoryExists() throws {
        let directory = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    @MainActor
    private func writeAuthorizationToken() throws {
        let data = Data((authorizationToken + "\n").utf8)
        try SettingsFileAccess.replacePrivately(data, at: URL(fileURLWithPath: secretPath))
    }

    private var secretPath: String {
        IPCSocketPath.secretPath(forSocketPath: socketPath)
    }
}

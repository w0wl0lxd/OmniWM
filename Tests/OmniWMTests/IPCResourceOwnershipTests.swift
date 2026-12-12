// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
@testable import OmniWM
@testable import OmniWMCtl
import OmniWMIPC
import XCTest

final class IPCResourceOwnershipTests: XCTestCase {
    func testOwnedFileDescriptorClosesAtEndOfScope() throws {
        let descriptor = try makeHighDescriptor()

        do {
            let owned = OwnedFileDescriptor(rawValue: descriptor)
            XCTAssertNotEqual(fcntl(owned.rawValue, F_GETFD), -1)
        }

        errno = 0
        XCTAssertEqual(fcntl(descriptor, F_GETFD), -1)
        XCTAssertEqual(errno, EBADF)
    }

    func testRelinquishedDescriptorStaysOpenUntilFileHandleCloses() throws {
        let descriptor = try makeHighDescriptor()
        let handle: FileHandle

        do {
            let owned = OwnedFileDescriptor(rawValue: descriptor)
            handle = FileHandle(
                fileDescriptor: owned.relinquish(),
                closeOnDealloc: true
            )
        }

        XCTAssertNotEqual(fcntl(descriptor, F_GETFD), -1)
        try handle.close()
        errno = 0
        XCTAssertEqual(fcntl(descriptor, F_GETFD), -1)
        XCTAssertEqual(errno, EBADF)
    }

    func testOverlongListeningSocketPathDoesNotLeakDescriptors() throws {
        let baseline = try openDescriptorCount()
        let path = String(repeating: "x", count: MemoryLayout<sockaddr_un>.size)

        for _ in 0 ..< 32 {
            do {
                let socket = try IPCServer.makeListeningSocket(at: path)
                XCTFail("Expected overlong socket path to fail, opened \(socket.rawValue)")
            } catch {
                XCTAssertEqual(error as? POSIXError, POSIXError(.ENAMETOOLONG))
            }
        }

        XCTAssertEqual(try openDescriptorCount(), baseline)
    }

    func testOverlongActiveSocketProbeDoesNotLeakDescriptors() throws {
        let baseline = try openDescriptorCount()
        let path = String(repeating: "x", count: MemoryLayout<sockaddr_un>.size)

        for _ in 0 ..< 32 {
            XCTAssertThrowsError(try IPCServer.isActiveSocket(at: path)) { error in
                XCTAssertEqual(error as? POSIXError, POSIXError(.ENAMETOOLONG))
            }
        }

        XCTAssertEqual(try openDescriptorCount(), baseline)
    }

    func testBindFailureDoesNotLeakDescriptors() throws {
        let path = "/tmp/omniwm-ipc-\(UUID().uuidString.prefix(12))"
        let listener = try IPCServer.makeListeningSocket(at: path)
        defer { unlink(path) }
        XCTAssertNotEqual(fcntl(listener.rawValue, F_GETFD), -1)
        let baseline = try openDescriptorCount()

        for _ in 0 ..< 32 {
            do {
                let socket = try IPCServer.makeListeningSocket(at: path)
                XCTFail("Expected duplicate bind to fail, opened \(socket.rawValue)")
            } catch {
                XCTAssertEqual(error as? POSIXError, POSIXError(.EADDRINUSE))
            }
        }

        XCTAssertEqual(try openDescriptorCount(), baseline)
    }

    func testRejectedConnectionClosesDescriptorWithoutTransfer() throws {
        let descriptors = try makeSocketPair()
        defer { close(descriptors.peer) }
        let descriptor = descriptors.connection

        let handle = IPCServer.makeConnectionHandle(
            from: OwnedFileDescriptor(rawValue: descriptor),
            authorized: false
        )

        XCTAssertNil(handle)
        errno = 0
        XCTAssertEqual(fcntl(descriptor, F_GETFD), -1)
        XCTAssertEqual(errno, EBADF)
        XCTAssertNotEqual(fcntl(descriptors.peer, F_GETFD), -1)
    }

    func testAcceptedConnectionTransfersDescriptorToFileHandle() throws {
        let descriptors = try makeSocketPair()
        defer { close(descriptors.peer) }
        let descriptor = descriptors.connection

        let handle = try XCTUnwrap(
            IPCServer.makeConnectionHandle(
                from: OwnedFileDescriptor(rawValue: descriptor),
                authorized: true
            )
        )

        XCTAssertNotEqual(fcntl(descriptor, F_GETFD), -1)
        try handle.close()
        errno = 0
        XCTAssertEqual(fcntl(descriptor, F_GETFD), -1)
        XCTAssertEqual(errno, EBADF)
    }

    func testListeningSocketUsesOwnerOnlyPermissions() throws {
        let path = "/tmp/omniwm-ipc-perm-\(UUID().uuidString.prefix(12))"
        let listener = try IPCServer.makeListeningSocket(at: path)
        defer {
            _ = listener
            unlink(path)
        }
        var status = stat()
        XCTAssertEqual(lstat(path, &status), 0)
        XCTAssertEqual(status.st_mode & 0o777, 0o600)
    }

    func testClientReadResponseTimesOutWhenServerDoesNotReply() async throws {
        let descriptors = try makeSocketPair()
        defer { close(descriptors.peer) }
        let connection = IPCClientConnection(
            handle: FileHandle(fileDescriptor: descriptors.connection, closeOnDealloc: true),
            authorizationToken: nil
        )
        do {
            _ = try await connection.readResponse(timeout: .milliseconds(50))
            XCTFail("Expected readResponse to time out")
        } catch let error as POSIXError {
            XCTAssertEqual(error.code, .ETIMEDOUT)
        }
        await connection.close()
    }

    func testClientReadResponseHandlesFragmentedLineAndEOFWithoutNewline() async throws {
        let descriptors = try makeSocketPair()
        let peerDescriptor = descriptors.peer
        let connection = IPCClientConnection(
            handle: FileHandle(fileDescriptor: descriptors.connection, closeOnDealloc: true),
            authorizationToken: nil
        )
        let response = IPCResponse.success(id: "frag", kind: .ping, result: IPCResult(pong: IPCPingResult()))
        var payload = try IPCWire.encodeResponseLine(response)
        payload.removeLast()
        let split = payload.index(payload.startIndex, offsetBy: payload.count / 2)
        let firstHalf = Data(payload[..<split])
        let secondHalf = Data(payload[split...])

        DispatchQueue.global(qos: .userInitiated).async {
            firstHalf.withUnsafeBytes { raw in
                _ = Darwin.write(peerDescriptor, raw.baseAddress, raw.count)
            }
            usleep(20_000)
            secondHalf.withUnsafeBytes { raw in
                _ = Darwin.write(peerDescriptor, raw.baseAddress, raw.count)
            }
            close(peerDescriptor)
        }

        let decoded = try await connection.readResponse(timeout: .seconds(2))
        XCTAssertEqual(decoded, response)
        await connection.close()
    }

    func testClientTruncatedFrameAtEOFReportsTransportError() async throws {
        let descriptors = try makeSocketPair()
        let peerDescriptor = descriptors.peer
        let connection = IPCClientConnection(
            handle: FileHandle(fileDescriptor: descriptors.connection, closeOnDealloc: true),
            authorizationToken: nil
        )
        let partial = Data(#"{"version":20,"id":"trunc""#.utf8)
        DispatchQueue.global(qos: .userInitiated).async {
            partial.withUnsafeBytes { raw in
                _ = Darwin.write(peerDescriptor, raw.baseAddress, raw.count)
            }
            close(peerDescriptor)
        }

        do {
            _ = try await connection.readResponse(timeout: .seconds(2))
            XCTFail("Expected truncated EOF frame to throw connectionClosedUnexpectedly")
        } catch let error as IPCClientError {
            XCTAssertEqual(error, .connectionClosedUnexpectedly)
            XCTAssertTrue(CLIRuntimeOutput.isTransportError(error))
        }
        await connection.close()
    }

    func testClientReadEventRejectsOversizedFrameAndReportsTransportError() async throws {
        let descriptors = try makeSocketPair()
        let peerDescriptor = descriptors.peer
        let limit = 128
        let connection = IPCClientConnection(
            handle: FileHandle(fileDescriptor: descriptors.connection, closeOnDealloc: true),
            authorizationToken: nil,
            maxFrameBytes: limit
        )
        let oversized = Data(repeating: UInt8(ascii: "x"), count: limit + 16)
        DispatchQueue.global(qos: .userInitiated).async {
            oversized.withUnsafeBytes { raw in
                _ = Darwin.write(peerDescriptor, raw.baseAddress, raw.count)
            }
            close(peerDescriptor)
        }

        do {
            _ = try await connection.readEvent()
            XCTFail("Expected oversized frame to throw frameTooLarge")
        } catch let error as IPCClientError {
            XCTAssertEqual(error, .frameTooLarge(limit))
            XCTAssertTrue(CLIRuntimeOutput.isTransportError(error))
        }
        await connection.close()
    }

    func testClientInterruptAfterCloseDoesNotShutdownRecycledDescriptor() async throws {
        let descriptors = try makeSocketPair()
        defer { close(descriptors.peer) }
        let recycledCandidate = descriptors.connection
        let connection = IPCClientConnection(
            handle: FileHandle(fileDescriptor: recycledCandidate, closeOnDealloc: true),
            authorizationToken: nil
        )

        await connection.close()

        let replacement = try makeSocketPair()
        defer {
            close(replacement.connection)
            close(replacement.peer)
        }

        connection.interrupt()

        let probe = Data("ok".utf8)
        let written = probe.withUnsafeBytes { raw in
            Darwin.write(replacement.connection, raw.baseAddress, raw.count)
        }
        XCTAssertEqual(written, probe.count)
        var received = [UInt8](repeating: 0, count: probe.count)
        let readCount = received.withUnsafeMutableBytes { raw in
            Darwin.read(replacement.peer, raw.baseAddress, raw.count)
        }
        XCTAssertEqual(readCount, probe.count)
        XCTAssertEqual(Data(received), probe)
    }

    func testLauncherHelperRejectsOversizedRequestPayload() throws {
        let path = "/tmp/omniwm-launcher-cap-\(UUID().uuidString.prefix(12)).sock"
        let listener = try IPCServer.makeListeningSocket(at: path)
        defer { unlink(path) }
        let listenFD = listener.relinquish()
        defer { close(listenFD) }
        let limit = 64

        DispatchQueue.global(qos: .userInitiated).async {
            var descriptor = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            guard Darwin.poll(&descriptor, 1, 2_000) > 0 else { return }
            let client = accept(listenFD, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            let oversized = Data(repeating: UInt8(ascii: "a"), count: limit + 16)
            oversized.withUnsafeBytes { raw in
                _ = Darwin.write(client, raw.baseAddress, raw.count)
            }
        }

        XCTAssertThrowsError(try CLILauncherHelper.readRequest(from: path, maxBytes: limit)) { error in
            XCTAssertEqual((error as? POSIXError)?.code, .EMSGSIZE)
        }
    }

    @MainActor
    func testIPCServerWritesSecretBeforeListeningAndCleansUpOnStop() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMIPCServerStart-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let socketPath = "/tmp/omniwm-srv-\(UUID().uuidString.prefix(12)).sock"
        let secretPath = IPCSocketPath.secretPath(forSocketPath: socketPath)
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: false
        )
        let controller = WMController(
            settings: settings,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        let token = "token-\(UUID().uuidString)"
        let server = IPCServer(
            controller: controller,
            socketPath: socketPath,
            authorizationToken: token
        )
        try server.start()
        defer { server.stop() }

        XCTAssertTrue(try IPCServer.isActiveSocket(at: socketPath))
        let storedToken = try String(contentsOfFile: secretPath, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(storedToken, token)

        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: secretPath))
    }

    func testActiveSocketProbeReturnsTrueWithoutBlockingWhenBacklogIsFull() throws {
        let path = "/tmp/omniwm-backlog-\(UUID().uuidString.prefix(12)).sock"
        let rawFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard rawFD >= 0 else { throw POSIXError(.EIO) }
        let listener = OwnedFileDescriptor(rawValue: rawFD)
        IPCServer.configureSocket(listener.rawValue, nonBlocking: true)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let utf8Path = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in utf8Path.enumerated() {
                buffer[index] = byte
            }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener.rawValue, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        defer { unlink(path) }
        XCTAssertEqual(listen(listener.rawValue, 1), 0)

        var pendingClients: [Int32] = []
        defer { pendingClients.forEach { close($0) } }
        for _ in 0 ..< 4 {
            let clientFD = socket(AF_UNIX, SOCK_STREAM, 0)
            guard clientFD >= 0 else { break }
            IPCServer.configureSocket(clientFD, nonBlocking: true)
            _ = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(clientFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            pendingClients.append(clientFD)
        }

        XCTAssertTrue(try IPCServer.isActiveSocket(at: path))
    }

    private func makeHighDescriptor() throws -> Int32 {
        let source = socket(AF_UNIX, SOCK_STREAM, 0)
        guard source >= 0 else { throw POSIXError(.EIO) }
        defer { close(source) }
        let descriptor = fcntl(source, F_DUPFD_CLOEXEC, 1024)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        return descriptor
    }

    private func makeSocketPair() throws -> (connection: Int32, peer: Int32) {
        var descriptors: [Int32] = [-1, -1]
        let result = descriptors.withUnsafeMutableBufferPointer { buffer in
            socketpair(AF_UNIX, SOCK_STREAM, 0, buffer.baseAddress)
        }
        guard result == 0 else { throw POSIXError(.EIO) }
        return (descriptors[0], descriptors[1])
    }

    private func openDescriptorCount() throws -> Int {
        let byteCount = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)
        guard byteCount >= 0 else { throw POSIXError(.EIO) }
        return Int(byteCount) / MemoryLayout<proc_fdinfo>.stride
    }
}

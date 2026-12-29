// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
import OmniWMIPC
import Synchronization

enum IPCClientError: LocalizedError, Equatable, Sendable {
    case socketCreationFailed(POSIXErrorCode)
    case socketPathTooLong(String)
    case connectFailed(socketPath: String, code: POSIXErrorCode)
    case readFailed(POSIXErrorCode)
    case connectionClosedUnexpectedly
    case invalidUTF8Frame
    case frameTooLarge(Int)

    var errorDescription: String? {
        switch self {
        case let .socketCreationFailed(code):
            "failed to create IPC socket: \(Self.describe(code))"
        case let .socketPathTooLong(path):
            "IPC socket path is too long: \(path)"
        case let .connectFailed(socketPath, code):
            switch code {
            case .ENOENT,
                 .ECONNREFUSED:
                "cannot connect to OmniWM at \(socketPath) "
                    + "(\(Self.describe(code)); ensure OmniWM is running with IPC enabled)"
            default:
                "cannot connect to OmniWM at \(socketPath): \(Self.describe(code))"
            }
        case let .readFailed(code):
            "failed to read from OmniWM IPC socket: \(Self.describe(code))"
        case .connectionClosedUnexpectedly:
            "OmniWM closed the IPC connection before completing the response"
        case .invalidUTF8Frame:
            "received invalid UTF-8 data on the OmniWM IPC socket"
        case let .frameTooLarge(limit):
            "received IPC frame exceeding \(limit) bytes"
        }
    }

    private static func describe(_ code: POSIXErrorCode) -> String {
        guard let message = strerror(code.rawValue) else {
            return "errno \(code.rawValue)"
        }
        return String(cString: message)
    }
}

struct IPCClient {
    let socketPath: String
    let authorizationToken: String?
    let fileManager: FileManager

    init(
        socketPath: String = IPCSocketPath.resolvedPath(),
        authorizationToken: String? = nil,
        fileManager: FileManager = .default
    ) {
        self.socketPath = socketPath
        self.authorizationToken = authorizationToken
        self.fileManager = fileManager
    }

    func openConnection() throws -> IPCClientConnection {
        let utf8Path = Array(socketPath.utf8)
        guard !utf8Path.contains(0) else {
            throw IPCClientError.connectFailed(socketPath: socketPath, code: .EINVAL)
        }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)

        let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
        guard utf8Path.count < pathCapacity else {
            throw IPCClientError.socketPathTooLong(socketPath)
        }

        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in utf8Path.enumerated() {
                buffer[index] = byte
            }
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCClientError.socketCreationFailed(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        do {
            configureSocket(fd)
            try connectSocket(fd, address: &address)
            try verifyPeerMatchesCurrentUser(fd)
        } catch {
            close(fd)
            throw error
        }

        return IPCClientConnection(
            handle: FileHandle(fileDescriptor: fd, closeOnDealloc: true),
            authorizationToken: resolvedAuthorizationToken()
        )
    }

    private func connectSocket(_ fd: Int32, address: inout sockaddr_un) throws {
        let addressLength = socklen_t(MemoryLayout<sockaddr_un>.size)
        while true {
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                    connect(fd, pointer, addressLength)
                }
            }
            if result == 0 || errno == EISCONN {
                return
            }
            if errno == EINTR {
                continue
            }
            let error = POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED
            throw IPCClientError.connectFailed(socketPath: socketPath, code: error)
        }
    }

    private func verifyPeerMatchesCurrentUser(_ fd: Int32) throws {
        var peerUserID: uid_t = 0
        var peerGroupID: gid_t = 0
        guard getpeereid(fd, &peerUserID, &peerGroupID) == 0 else {
            let error = POSIXErrorCode(rawValue: errno) ?? .EACCES
            throw IPCClientError.connectFailed(socketPath: socketPath, code: error)
        }
        guard peerUserID == geteuid() else {
            throw IPCClientError.connectFailed(socketPath: socketPath, code: .EACCES)
        }
    }

    private func configureSocket(_ fd: Int32) {
        let descriptorFlags = fcntl(fd, F_GETFD, 0)
        if descriptorFlags >= 0 {
            _ = fcntl(fd, F_SETFD, descriptorFlags | FD_CLOEXEC)
        }

        var noSigPipe: Int32 = 1
        _ = withUnsafePointer(to: &noSigPipe) { pointer in
            setsockopt(
                fd,
                SOL_SOCKET,
                SO_NOSIGPIPE,
                pointer,
                socklen_t(MemoryLayout<Int32>.size)
            )
        }
    }

    private func resolvedAuthorizationToken() -> String? {
        if let authorizationToken {
            return authorizationToken
        }

        let secretPath = IPCSocketPath.secretPath(forSocketPath: socketPath)
        guard let data = fileManager.contents(atPath: secretPath),
              let token = String(data: data, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            return nil
        }
        return token
    }
}

actor IPCClientConnection {
    static let defaultMaxFrameBytes = 16 * 1024 * 1024

    private struct LineFrame {
        let data: Data
        let isTerminated: Bool
    }

    private let handle: FileHandle
    private let activeDescriptor: Mutex<Int32?>
    private let authorizationToken: String?
    private let maxFrameBytes: Int
    private var readBuffer = Data()
    private var readScratch = InlineArray<4096, UInt8>(repeating: 0)

    init(
        handle: FileHandle,
        authorizationToken: String?,
        maxFrameBytes: Int = IPCClientConnection.defaultMaxFrameBytes
    ) {
        self.handle = handle
        activeDescriptor = Mutex(handle.fileDescriptor)
        self.authorizationToken = authorizationToken
        self.maxFrameBytes = maxFrameBytes
    }

    func send(_ request: IPCRequest, timeout: Duration? = .seconds(15)) throws {
        let fileDescriptor = try openDescriptor()
        let data = try IPCWire.encodeRequestLine(request.authorizing(with: authorizationToken))
        let deadlineNanoseconds = timeout.map { Self.deadlineNanoseconds(for: $0) }
        try data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                if let deadlineNanoseconds {
                    try waitForEvent(Int16(POLLOUT), fileDescriptor: fileDescriptor, until: deadlineNanoseconds)
                }
                let count = Self.writeChunk(
                    to: fileDescriptor,
                    pointer: baseAddress.advanced(by: offset),
                    count: bytes.count - offset,
                    nonBlocking: deadlineNanoseconds != nil
                )
                if count > 0 {
                    offset += count
                } else if count < 0, errno == EINTR {
                    continue
                } else if count < 0, deadlineNanoseconds != nil, errno == EAGAIN || errno == EWOULDBLOCK {
                    continue
                } else {
                    let error: POSIXErrorCode = count == 0 ? .EIO : (POSIXErrorCode(rawValue: errno) ?? .EIO)
                    throw POSIXError(error)
                }
            }
        }
    }

    private static func writeChunk(
        to fileDescriptor: Int32,
        pointer: UnsafeRawPointer,
        count: Int,
        nonBlocking: Bool
    ) -> Int {
        if nonBlocking {
            return Darwin.send(fileDescriptor, pointer, count, MSG_DONTWAIT)
        }
        return Darwin.write(fileDescriptor, pointer, count)
    }

    func readResponse(timeout: Duration? = .seconds(15)) throws -> IPCResponse {
        guard let frame = try readNextLine(timeout: timeout) else {
            throw IPCClientError.connectionClosedUnexpectedly
        }
        do {
            return try IPCWire.decodeResponse(from: frame.data)
        } catch {
            if !frame.isTerminated {
                throw IPCClientError.connectionClosedUnexpectedly
            }
            throw error
        }
    }

    func readEvent() throws -> IPCEventEnvelope? {
        guard let frame = try readNextLine(timeout: nil) else {
            return nil
        }
        do {
            return try IPCWire.decodeEvent(from: frame.data)
        } catch {
            if !frame.isTerminated {
                throw IPCClientError.connectionClosedUnexpectedly
            }
            throw error
        }
    }

    func close() {
        let shouldClose = activeDescriptor.withLock { descriptor -> Bool in
            guard let current = descriptor else { return false }
            _ = Darwin.shutdown(current, SHUT_RDWR)
            descriptor = nil
            return true
        }
        if shouldClose {
            try? handle.close()
        }
    }

    nonisolated func interrupt() {
        activeDescriptor.withLock { descriptor in
            if let descriptor {
                _ = Darwin.shutdown(descriptor, SHUT_RDWR)
            }
        }
    }

    private func openDescriptor() throws -> Int32 {
        guard let descriptor = activeDescriptor.withLock({ $0 }) else {
            throw POSIXError(.EBADF)
        }
        return descriptor
    }

    private func readNextLine(timeout: Duration?) throws -> LineFrame? {
        let deadlineNanoseconds = timeout.map { Self.deadlineNanoseconds(for: $0) }

        while true {
            if let newlineIndex = readBuffer.firstIndex(of: 0x0A) {
                let lineByteCount = readBuffer.distance(from: readBuffer.startIndex, to: newlineIndex)
                guard lineByteCount <= maxFrameBytes else {
                    readBuffer.removeAll(keepingCapacity: false)
                    throw IPCClientError.frameTooLarge(maxFrameBytes)
                }
                try Self.validateUTF8(readBuffer.span.extracting(first: lineByteCount))
                let line = lineByteCount == 0 ? Data() : readBuffer.withUnsafeBytes { bytes in
                    guard let base = bytes.baseAddress else { return Data() }
                    return Data(bytes: base, count: lineByteCount)
                }
                readBuffer.removeSubrange(...newlineIndex)
                return LineFrame(data: line, isTerminated: true)
            }

            if readBuffer.count > maxFrameBytes {
                readBuffer.removeAll(keepingCapacity: false)
                throw IPCClientError.frameTooLarge(maxFrameBytes)
            }

            guard try appendChunk(deadlineNanoseconds: deadlineNanoseconds) else {
                guard !readBuffer.isEmpty else { return nil }
                let remaining = readBuffer
                readBuffer = Data()
                do {
                    try Self.validateUTF8(remaining.span)
                } catch {
                    throw IPCClientError.connectionClosedUnexpectedly
                }
                return LineFrame(data: remaining, isTerminated: false)
            }
        }
    }

    private func appendChunk(deadlineNanoseconds: UInt64?) throws -> Bool {
        let fileDescriptor = try openDescriptor()
        if let deadlineNanoseconds {
            try waitForEvent(Int16(POLLIN), fileDescriptor: fileDescriptor, until: deadlineNanoseconds)
        }

        return try withUnsafeMutableBytes(of: &readScratch) { bytes in
            let buffer = bytes.bindMemory(to: UInt8.self)
            while true {
                let count = Darwin.read(fileDescriptor, buffer.baseAddress!, buffer.count)
                if count > 0 {
                    readBuffer.append(buffer.baseAddress!, count: count)
                    return true
                }
                if count == 0 {
                    return false
                }
                if errno == EINTR {
                    continue
                }
                let error = POSIXErrorCode(rawValue: errno) ?? .EIO
                throw IPCClientError.readFailed(error)
            }
        }
    }

    private func waitForEvent(
        _ events: Int16,
        fileDescriptor: Int32,
        until deadlineNanoseconds: UInt64
    ) throws {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadlineNanoseconds else {
                throw POSIXError(.ETIMEDOUT)
            }
            let remainingMilliseconds = min(
                UInt64(Int32.max),
                (deadlineNanoseconds - now + 999_999) / 1_000_000
            )
            var descriptor = pollfd(fd: fileDescriptor, events: events, revents: 0)
            let result = Darwin.poll(&descriptor, 1, Int32(remainingMilliseconds))
            if result > 0 {
                if (descriptor.revents & Int16(POLLNVAL)) != 0 {
                    throw POSIXError(.EBADF)
                }
                return
            }
            if result == 0 {
                throw POSIXError(.ETIMEDOUT)
            }
            if errno == EINTR {
                continue
            }
            let error = POSIXErrorCode(rawValue: errno) ?? .EIO
            throw POSIXError(error)
        }
    }

    private static func deadlineNanoseconds(for duration: Duration) -> UInt64 {
        let (seconds, attoseconds) = duration.components
        let (secNanos, secOverflow) = UInt64(max(0, seconds)).multipliedReportingOverflow(by: 1_000_000_000)
        let subsecNanos = UInt64(max(0, attoseconds)) / 1_000_000_000
        let (totalNanos, totalOverflow) = secNanos.addingReportingOverflow(subsecNanos)
        if secOverflow || totalOverflow {
            return UInt64.max
        }
        let (deadline, deadlineOverflow) = DispatchTime.now().uptimeNanoseconds.addingReportingOverflow(totalNanos)
        return deadlineOverflow ? UInt64.max : deadline
    }

    private static func validateUTF8(_ bytes: Span<UInt8>) throws {
        do {
            _ = try UTF8Span(validating: bytes)
        } catch {
            throw IPCClientError.invalidUTF8Frame
        }
    }
}

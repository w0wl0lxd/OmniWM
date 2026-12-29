// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation

extension IPCServer {
    static func removeExistingSocketIfNeeded(at path: String) throws {
        var fileStatus = stat()
        if lstat(path, &fileStatus) != 0 {
            if errno == ENOENT {
                return
            }
            let error = POSIXErrorCode(rawValue: errno) ?? .EIO
            throw POSIXError(error)
        }

        let fileType = fileStatus.st_mode & S_IFMT
        guard fileType == S_IFSOCK else {
            throw POSIXError(.EEXIST)
        }

        if try isActiveSocket(at: path) {
            throw POSIXError(.EADDRINUSE)
        }

        guard unlink(path) == 0 else {
            let error = POSIXErrorCode(rawValue: errno) ?? .EIO
            throw POSIXError(error)
        }
    }

    static func isActiveSocket(at path: String) throws -> Bool {
        let rawDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard rawDescriptor >= 0 else {
            throw POSIXError(.EIO)
        }
        let socket = OwnedFileDescriptor(rawValue: rawDescriptor)
        configureSocket(socket.rawValue, nonBlocking: true)

        var address = try socketAddress(for: path)
        while true {
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                    connect(socket.rawValue, pointer, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }

            if result == 0 {
                return true
            }

            let code = errno
            if code == EINTR {
                continue
            }

            let error = POSIXErrorCode(rawValue: code) ?? .EIO
            switch error {
            case .ECONNREFUSED,
                 .ENOENT:
                return false
            case .EINPROGRESS,
                 .EAGAIN:
                return true
            default:
                throw POSIXError(error)
            }
        }
    }

    static func makeListeningSocket(at path: String) throws -> OwnedFileDescriptor {
        let rawDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard rawDescriptor >= 0 else {
            throw POSIXError(.EIO)
        }
        let socket = OwnedFileDescriptor(rawValue: rawDescriptor)

        configureSocket(socket.rawValue, nonBlocking: true)

        var address = try socketAddress(for: path)
        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                bind(socket.rawValue, pointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let error = POSIXErrorCode(rawValue: errno) ?? .EADDRINUSE
            throw POSIXError(error)
        }

        if chmod(path, 0o600) != 0 {
            let error = POSIXErrorCode(rawValue: errno) ?? .EPERM
            _ = unlink(path)
            throw POSIXError(error)
        }

        guard listen(socket.rawValue, SOMAXCONN) == 0 else {
            let error = POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED
            _ = unlink(path)
            throw POSIXError(error)
        }

        return socket
    }

    static func makeConnectionHandle(
        from socket: consuming OwnedFileDescriptor,
        authorized: Bool
    ) -> FileHandle? {
        guard authorized else { return nil }
        configureSocket(socket.rawValue, nonBlocking: true)
        return FileHandle(
            fileDescriptor: socket.relinquish(),
            closeOnDealloc: true
        )
    }

    static func configureSocket(_ fd: Int32, nonBlocking: Bool) {
        let existingFlags = fcntl(fd, F_GETFL, 0)
        if existingFlags >= 0 {
            let updatedFlags = nonBlocking ? (existingFlags | O_NONBLOCK) : (existingFlags & ~O_NONBLOCK)
            _ = fcntl(fd, F_SETFL, updatedFlags)
        }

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

    static func isCurrentUser(_ fd: Int32) -> Bool {
        var effectiveUserID: uid_t = 0
        var groupID: gid_t = 0
        guard getpeereid(fd, &effectiveUserID, &groupID) == 0 else {
            return false
        }
        return effectiveUserID == geteuid()
    }

    private static func socketAddress(for path: String) throws -> sockaddr_un {
        let utf8Path = Array(path.utf8)
        guard !utf8Path.contains(0) else {
            throw POSIXError(.EINVAL)
        }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)

        let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
        guard utf8Path.count < pathCapacity else {
            throw POSIXError(.ENAMETOOLONG)
        }

        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in utf8Path.enumerated() {
                buffer[index] = byte
            }
        }

        return address
    }
}

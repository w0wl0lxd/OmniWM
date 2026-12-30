// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
import OmniWMIPC
import Synchronization

private enum PeerCloseRegistration {
    case armed(Int32)
    case peerClosed
    case failed
}

private struct PeerCloseMonitor: @unchecked Sendable {
    let kqueueDescriptor: Int32
    let source: DispatchSourceRead
}

private enum PeerCloseMonitorStore {
    private static let monitors = Mutex<[UUID: PeerCloseMonitor]>([:])

    static func contains(_ id: UUID) -> Bool {
        monitors.withLock { $0[id] != nil }
    }

    static func kqueueDescriptor(for id: UUID) -> Int32? {
        monitors.withLock { $0[id]?.kqueueDescriptor }
    }

    static func insert(_ monitor: PeerCloseMonitor, for id: UUID) {
        monitors.withLock { $0[id] = monitor }
    }

    static func remove(for id: UUID) -> PeerCloseMonitor? {
        monitors.withLock { $0.removeValue(forKey: id) }
    }
}

extension IPCConnection {
    func handleReadable() {
        guard !isClosed else { return }

        withUnsafeMutableBytes(of: &readScratch) { bytes in
            let chunk = bytes.bindMemory(to: UInt8.self)
            var consumed = 0
            while consumed < Self.readBudgetPerFiring {
                let count = Darwin.read(fileDescriptor, chunk.baseAddress!, chunk.count)
                if count > 0 {
                    readBuffer.append(chunk.baseAddress!, count: count)
                    consumed += count
                    continue
                }
                if count == 0 {
                    inputFinished = true
                    cancelReadSource()
                    break
                }
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { break }
                closeImmediately()
                return
            }
        }

        drainRequests()
    }

    func drainRequests() {
        guard !isProcessing, !isClosed else { return }

        let line: Data?
        do {
            line = try takeNextLine()
        } catch {
            handleFramingError(error)
            return
        }

        guard let line else {
            if inputFinished {
                if eventTasks.isEmpty {
                    beginGracefulClose()
                } else {
                    ensurePeerCloseMonitor()
                }
            }
            return
        }

        isProcessing = true
        suspendReads()
        Task { [weak self] in
            guard let self else { return }
            await process(line)
            await finishProcessing()
        }
    }

    func finishProcessing() {
        isProcessing = false
        if !eventTasks.isEmpty {
            ensurePeerCloseMonitor()
        }
        resumeReads()
        drainRequests()
    }

    func takeNextLine() throws -> Data? {
        if let newlineIndex = readBuffer.firstIndex(of: 0x0A) {
            let lineByteCount = readBuffer.distance(from: readBuffer.startIndex, to: newlineIndex)
            guard lineByteCount <= Self.maxRequestLineBytes else {
                throw ReadLoopError.requestTooLarge
            }
            try Self.validateUTF8(readBuffer.span.extracting(first: lineByteCount))
            let line = lineByteCount == 0 ? Data() : readBuffer.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return Data() }
                return Data(bytes: base, count: lineByteCount)
            }
            readBuffer.removeSubrange(...newlineIndex)
            return line
        }

        if readBuffer.count > Self.maxRequestLineBytes {
            throw ReadLoopError.requestTooLarge
        }

        guard inputFinished, !readBuffer.isEmpty else { return nil }
        try Self.validateUTF8(readBuffer.span)
        let line = readBuffer
        readBuffer = Data()
        return line
    }

    func handleFramingError(_ error: Error) {
        guard let readLoopError = error as? ReadLoopError else {
            Log.ipc.notice("Closing IPC connection after framing error: \(error.localizedDescription)")
            closeImmediately()
            return
        }

        switch readLoopError {
        case .requestTooLarge:
            Log.ipc.notice("Rejecting oversized IPC request line (> \(Self.maxRequestLineBytes) bytes)")
            try? send(IPCResponse.failure(id: "", kind: .error, code: .invalidRequest))
            beginGracefulClose()
        }
    }

    func enqueue(_ data: Data) {
        guard !isClosed, !isClosing, !data.isEmpty else { return }
        pendingWrites.append(data)
        pendingWriteBytes += data.count

        switch flushOutbox() {
        case .drained:
            backlogStartedAt = nil
        case .failed:
            closeImmediately()
        case .wouldBlock:
            guard pendingWriteBytes <= limits.maxPendingWriteBytes else {
                Log.ipc.error(
                    "Closing IPC connection after pending write buffer exceeded \(limits.maxPendingWriteBytes) bytes"
                )
                closeImmediately()
                return
            }
            resumeWrites()
            if backlogStartedAt == nil {
                backlogStartedAt = .now()
            }
            scheduleStallWatchdog()
        }
    }

    func handleWritable() {
        guard !isClosed else { return }

        switch flushOutbox() {
        case .drained:
            backlogStartedAt = nil
            suspendWrites()
            if isClosing { finalizeClose() }
        case .wouldBlock:
            break
        case .failed:
            closeImmediately()
        }
    }

    func flushOutbox() -> FlushOutcome {
        while let head = pendingWrites.first {
            let remaining = head.count - pendingWriteOffset
            let written = head.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(fileDescriptor, base.advanced(by: pendingWriteOffset), remaining)
            }

            if written > 0 {
                pendingWriteOffset += written
                pendingWriteBytes -= written
                if pendingWriteOffset >= head.count {
                    pendingWrites.removeFirst()
                    pendingWriteOffset = 0
                }
                if !pendingWrites.isEmpty {
                    backlogStartedAt = .now()
                }
                continue
            }
            if written < 0, errno == EINTR { continue }
            if written < 0, errno == EAGAIN || errno == EWOULDBLOCK { return .wouldBlock }
            return .failed
        }
        return .drained
    }

    func scheduleStallWatchdog() {
        guard !stallWatchdogScheduled, let backlogStartedAt else { return }
        stallWatchdogScheduled = true
        ioQueue.asyncAfter(deadline: backlogStartedAt + limits.writeStallTimeout) { [weak self] in
            self?.assumeIsolated { $0.checkWriteStall() }
        }
    }

    func checkWriteStall() {
        stallWatchdogScheduled = false
        guard !isClosed, let backlogStartedAt else { return }

        if DispatchTime.now() >= backlogStartedAt + limits.writeStallTimeout {
            Log.ipc.error("Closing stalled IPC connection (\(pendingWriteBytes) buffered bytes)")
            closeImmediately()
        } else {
            scheduleStallWatchdog()
        }
    }

    func beginGracefulClose() {
        guard !isClosed, !isClosing else { return }
        isClosing = true
        stopEventSubscriptions()
        cancelReadSource()
        cancelPeerCloseMonitor()
        if pendingWrites.isEmpty {
            finalizeClose()
        } else {
            resumeWrites()
        }
    }

    func closeImmediately() {
        guard !isClosed else { return }
        isClosing = true
        pendingWrites.removeAll()
        pendingWriteOffset = 0
        pendingWriteBytes = 0
        backlogStartedAt = nil
        finalizeClose()
    }

    func finalizeClose() {
        guard !isClosed else { return }
        isClosed = true

        stopEventSubscriptions()
        cancelReadSource()
        cancelPeerCloseMonitor()
        cancelWriteSource()

        if pendingSourceCancellations == 0 {
            try? handle.close()
        }
        notifyClosed()
    }

    private func stopEventSubscriptions() {
        for registration in eventRegistrations.values {
            bridge.releaseStreamDemand(registration)
        }
        eventRegistrations.removeAll()

        let tasks = Array(eventTasks.values)
        eventTasks.removeAll()
        for task in tasks { task.cancel() }
    }

    func ensurePeerCloseMonitor() {
        guard !isClosed, !isClosing, !eventTasks.isEmpty, fileDescriptor >= 0 else { return }
        guard !PeerCloseMonitorStore.contains(id) else { return }

        switch Self.registerPeerCloseKqueue(for: fileDescriptor) {
        case .failed:
            return
        case .peerClosed:
            closeImmediately()
        case let .armed(kq):
            let source = DispatchSource.makeReadSource(fileDescriptor: kq, queue: ioQueue)
            source.setEventHandler { [weak self] in
                self?.assumeIsolated { $0.handlePeerCloseEvent() }
            }
            source.setCancelHandler { [self] in
                _ = Darwin.close(kq)
                assumeIsolated { $0.sourceDidCancel() }
            }
            PeerCloseMonitorStore.insert(PeerCloseMonitor(kqueueDescriptor: kq, source: source), for: id)
            pendingSourceCancellations += 1
            source.resume()
        }
    }

    private nonisolated static func registerPeerCloseKqueue(for fileDescriptor: Int32) -> PeerCloseRegistration {
        let kq = Darwin.kqueue()
        guard kq >= 0 else { return .failed }

        let descriptorFlags = fcntl(kq, F_GETFD, 0)
        if descriptorFlags >= 0 {
            _ = fcntl(kq, F_SETFD, descriptorFlags | FD_CLOEXEC)
        }

        var change = kevent(
            ident: UInt(fileDescriptor),
            filter: Int16(EVFILT_WRITE),
            flags: UInt16(EV_ADD | EV_CLEAR),
            fflags: 0,
            data: 0,
            udata: nil
        )
        var event = kevent()
        var zeroTimeout = timespec(tv_sec: 0, tv_nsec: 0)
        var count: Int32 = 0
        while true {
            count = kevent(kq, &change, 1, &event, 1, &zeroTimeout)
            if count < 0, errno == EINTR { continue }
            break
        }
        guard count >= 0, count == 0 || (event.flags & UInt16(EV_ERROR)) == 0 else {
            _ = Darwin.close(kq)
            return .failed
        }
        if count > 0, (event.flags & UInt16(EV_EOF)) != 0 {
            _ = Darwin.close(kq)
            return .peerClosed
        }
        return .armed(kq)
    }

    func handlePeerCloseEvent() {
        guard !isClosed, let kq = PeerCloseMonitorStore.kqueueDescriptor(for: id) else { return }

        var event = kevent()
        var zeroTimeout = timespec(tv_sec: 0, tv_nsec: 0)
        while true {
            let count = kevent(kq, nil, 0, &event, 1, &zeroTimeout)
            if count < 0 {
                if errno == EINTR { continue }
                return
            }
            if count == 0 {
                return
            }
            if (event.flags & UInt16(EV_EOF)) != 0 {
                closeImmediately()
                return
            }
        }
    }

    func cancelPeerCloseMonitor() {
        guard let monitor = PeerCloseMonitorStore.remove(for: id) else { return }
        monitor.source.cancel()
    }

    func sourceDidCancel() {
        pendingSourceCancellations -= 1
        guard pendingSourceCancellations == 0, isClosed else { return }
        try? handle.close()
    }

    func suspendReads() {
        guard let readSource, !readsSuspended else { return }
        readsSuspended = true
        readSource.suspend()
    }

    func resumeReads() {
        guard let readSource, readsSuspended, !isClosed, !isClosing else { return }
        readsSuspended = false
        readSource.resume()
    }

    func cancelReadSource() {
        guard let source = readSource else { return }
        readSource = nil
        if readsSuspended {
            readsSuspended = false
            source.resume()
        }
        source.cancel()
    }

    func resumeWrites() {
        guard let writeSource, writesSuspended, !isClosed else { return }
        writesSuspended = false
        writeSource.resume()
    }

    func suspendWrites() {
        guard let writeSource, !writesSuspended else { return }
        writesSuspended = true
        writeSource.suspend()
    }

    func cancelWriteSource() {
        guard let source = writeSource else { return }
        writeSource = nil
        if writesSuspended {
            writesSuspended = false
            source.resume()
        }
        source.cancel()
    }
}

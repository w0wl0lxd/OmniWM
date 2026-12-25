// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
import OmniWMIPC

actor IPCConnection {
    enum ReadLoopError: Error {
        case requestTooLarge
    }

    struct Limits: Sendable {
        var maxPendingWriteBytes: Int
        var writeStallTimeout: DispatchTimeInterval

        init(maxPendingWriteBytes: Int = 1 << 20, writeStallTimeout: DispatchTimeInterval = .seconds(5)) {
            self.maxPendingWriteBytes = maxPendingWriteBytes
            self.writeStallTimeout = writeStallTimeout
        }

        static let `default` = Limits()
    }

    enum FlushOutcome {
        case drained
        case wouldBlock
        case failed
    }

    static let maxRequestLineBytes = 64 * 1024
    static let readBudgetPerFiring = 64 * 1024

    nonisolated let id = UUID()

    let ioQueue = DispatchSerialQueue(
        label: "com.barut.OmniWM.ipc.connection",
        qos: .userInitiated
    )

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        ioQueue.asUnownedSerialExecutor()
    }

    let handle: FileHandle
    let fileDescriptor: Int32
    let limits: Limits
    let bridge: IPCApplicationBridge
    private let onClose: @Sendable (UUID) -> Void

    var readSource: DispatchSourceRead?
    var writeSource: DispatchSourceWrite?
    var readsSuspended = false
    var writesSuspended = true
    var pendingSourceCancellations = 0

    var readBuffer = Data()
    var readScratch = InlineArray<4096, UInt8>(repeating: 0)
    var pendingWrites: [Data] = []
    var pendingWriteOffset = 0
    var pendingWriteBytes = 0
    var backlogStartedAt: DispatchTime?
    var stallWatchdogScheduled = false

    var eventRegistrations: [IPCSubscriptionChannel: IPCEventStreamRegistration] = [:]
    var eventTasks: [IPCSubscriptionChannel: Task<Void, Never>] = [:]
    var isProcessing = false
    var inputFinished = false
    var isClosing = false
    var isClosed = false

    init(
        handle: FileHandle,
        bridge: IPCApplicationBridge,
        limits: Limits = .default,
        onClose: @escaping @Sendable (UUID) -> Void
    ) {
        self.handle = handle
        fileDescriptor = handle.fileDescriptor
        self.bridge = bridge
        self.limits = limits
        self.onClose = onClose
        IPCServer.configureSocket(fileDescriptor, nonBlocking: true)
    }

    func start() {
        guard readSource == nil, !isClosed else { return }

        let read = DispatchSource.makeReadSource(fileDescriptor: fileDescriptor, queue: ioQueue)
        read.setEventHandler { [weak self] in
            self?.assumeIsolated { $0.handleReadable() }
        }
        read.setCancelHandler { [self] in
            assumeIsolated { $0.sourceDidCancel() }
        }

        let write = DispatchSource.makeWriteSource(fileDescriptor: fileDescriptor, queue: ioQueue)
        write.setEventHandler { [weak self] in
            self?.assumeIsolated { $0.handleWritable() }
        }
        write.setCancelHandler { [self] in
            assumeIsolated { $0.sourceDidCancel() }
        }

        readSource = read
        writeSource = write
        pendingSourceCancellations = 2
        readsSuspended = false
        writesSuspended = true
        read.resume()

        drainRequests()
    }

    func stop() {
        closeImmediately()
    }

    func notifyClosed() {
        onClose(id)
    }

    func process(_ data: Data) async {
        guard let envelope = IPCWire.decodeRequestEnvelope(from: data) else {
            sendFailureOrClose(IPCResponse.failure(id: "", kind: .error, code: .invalidRequest))
            return
        }

        if envelope.version != OmniWMIPCProtocol.version {
            let response = await bridge.mismatchResponse(for: envelope)
            sendFailureOrClose(response)
            return
        }

        if let unauthorized = await bridge.unauthorizedResponse(for: envelope) {
            sendFailureOrClose(unauthorized)
            return
        }
        guard !isClosed else { return }

        guard let request = decodeAuthorizedRequest(from: data, envelope: envelope) else {
            return
        }

        await dispatchRequest(request)
    }

    private func decodeAuthorizedRequest(from data: Data, envelope: IPCRequestEnvelope) -> IPCRequest? {
        do {
            return try IPCWire.decodeRequest(from: data)
        } catch {
            let id = envelope.id ?? ""
            let responseKind = envelope.kind
                .flatMap(IPCRequestKind.init(rawValue:))
                .map(IPCResponseKind.init(requestKind:)) ?? .error
            sendFailureOrClose(IPCResponse.failure(id: id, kind: responseKind, code: .invalidRequest))
            return nil
        }
    }

    private func dispatchRequest(_ request: IPCRequest) async {
        let response = await bridge.response(for: request)
        guard !isClosed else { return }

        guard response.ok,
              case let .subscribe(subscribeRequest) = request.payload
        else {
            sendFailureOrClose(response)
            return
        }

        await processSubscription(subscribeRequest, response: response)
    }

    private func processSubscription(_ subscribeRequest: IPCSubscribeRequest, response: IPCResponse) async {
        var pendingRegistrations: [IPCEventStreamRegistration] = []
        do {
            let channels = IPCAutomationManifest.expandedChannels(for: subscribeRequest)
            let newChannels = channels.filter { eventTasks[$0] == nil }

            pendingRegistrations.reserveCapacity(newChannels.count)
            for channel in newChannels {
                let registration = await bridge.registerStream(for: channel)
                pendingRegistrations.append(registration)
                guard !isClosed else { throw POSIXError(.ECANCELED) }
            }

            let initialEvents = subscribeRequest.sendInitial
                ? await bridge.initialEvents(for: channels)
                : []
            guard !isClosed else { throw POSIXError(.ECANCELED) }

            try send(response)
            for event in initialEvents {
                try send(event)
            }
            startEventTasks(for: pendingRegistrations)
        } catch {
            for registration in pendingRegistrations {
                await bridge.unregisterStream(registration)
            }
            if !isClosed {
                closeImmediately()
            }
        }
    }

    private func sendFailureOrClose(_ response: IPCResponse) {
        guard !isClosed else { return }
        do {
            try send(response)
        } catch {
            closeImmediately()
        }
    }

    private func startEventTasks(for registrations: [IPCEventStreamRegistration]) {
        for registration in registrations {
            let task = Task(priority: .userInitiated) {
                for await event in registration.stream {
                    do {
                        try self.send(event)
                    } catch {
                        self.stop()
                        return
                    }
                }
                guard !self.isClosed else { return }
                self.eventRegistrations.removeValue(forKey: registration.channel)
                self.eventTasks.removeValue(forKey: registration.channel)
                if self.inputFinished, !self.isProcessing, self.readBuffer.isEmpty, self.eventTasks.isEmpty {
                    self.beginGracefulClose()
                }
            }
            eventRegistrations[registration.channel] = registration
            eventTasks[registration.channel] = task
        }
    }

    func send(_ response: IPCResponse) throws {
        guard !isClosed else { throw POSIXError(.ECANCELED) }
        enqueue(try IPCWire.encodeResponseLine(response))
        guard !isClosed else { throw POSIXError(.ECANCELED) }
    }

    func send(_ event: IPCEventEnvelope) throws {
        guard !isClosed else { throw POSIXError(.ECANCELED) }
        enqueue(try IPCWire.encodeEventLine(event))
        guard !isClosed else { throw POSIXError(.ECANCELED) }
    }

    nonisolated static func validateUTF8(_ bytes: Span<UInt8>) throws {
        do {
            _ = try UTF8Span(validating: bytes)
        } catch {
            throw POSIXError(.EINVAL)
        }
    }
}

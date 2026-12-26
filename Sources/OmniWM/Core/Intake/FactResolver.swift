// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Dispatch
import Foundation

struct FocusedWindowFact: Sendable {
    let axRef: AXWindowRef
    let isFullscreen: Bool
    let isSystemModalSurface: Bool
}

struct SameAppFocusCausality: Equatable, Sendable {
    let focusedToken: WindowToken
    let workspaceId: WorkspaceDescriptor.ID
}

struct ActivationFacts: Sendable {
    let pid: pid_t
    let source: ActivationEventSource
    let origin: ActivationCallOrigin
    let observationGeneration: UInt64
    let requestedAtSeq: UInt64
    let focusedWindow: FocusedWindowFact?
    let sameAppFocusCausality: SameAppFocusCausality?
    let callbackGeneration: UInt64?
    let appVisibilityGeneration: UInt64
    let focusedAdmissionRetryExecution: AdmissionRetryExecution?

    init(
        pid: pid_t,
        source: ActivationEventSource,
        origin: ActivationCallOrigin,
        observationGeneration: UInt64,
        requestedAtSeq: UInt64,
        focusedWindow: FocusedWindowFact?,
        sameAppFocusCausality: SameAppFocusCausality? = nil,
        callbackGeneration: UInt64? = nil,
        appVisibilityGeneration: UInt64 = 0,
        focusedAdmissionRetryExecution: AdmissionRetryExecution? = nil
    ) {
        self.pid = pid
        self.source = source
        self.origin = origin
        self.observationGeneration = observationGeneration
        self.requestedAtSeq = requestedAtSeq
        self.focusedWindow = focusedWindow
        self.sameAppFocusCausality = sameAppFocusCausality
        self.callbackGeneration = callbackGeneration
        self.appVisibilityGeneration = appVisibilityGeneration
        self.focusedAdmissionRetryExecution = focusedAdmissionRetryExecution
    }
}

struct WindowConstraintsFact: Sendable {
    let token: WindowToken
    let constraints: WindowSizeConstraints?
}

@MainActor
final class FactResolver {
    private struct ActivationFactRequest {
        let pid: pid_t
        let source: ActivationEventSource
        let origin: ActivationCallOrigin
        let observationGeneration: UInt64
        let requestedAtSeq: UInt64
        let sameAppFocusCausality: SameAppFocusCausality?
        let callbackGeneration: UInt64?
        let appVisibilityGeneration: UInt64
        let resolverGeneration: UInt64
        let focusedAdmissionRetryExecution: AdmissionRetryExecution?
    }

    private final class ResolverThreadState: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var runLoop: CFRunLoop?

        func markStarted(_ runLoop: CFRunLoop) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !stopped else { return false }
            self.runLoop = runLoop
            return true
        }

        func requestStop() {
            lock.lock()
            stopped = true
            let runLoop = self.runLoop
            lock.unlock()
            if let runLoop {
                CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
                    CFRunLoopStop(runLoop)
                }
                CFRunLoopStop(runLoop)
                CFRunLoopWakeUp(runLoop)
            }
        }

        func clearRunLoop() {
            lock.lock()
            runLoop = nil
            lock.unlock()
        }
    }

    var factProvider: ((pid_t) -> FocusedWindowFact?)?
    var deferredFactProvider: ((pid_t) async -> FocusedWindowFact?)?
    private(set) var deferredFactTask: Task<Void, Never>?

    private let readFocus: @Sendable (pid_t) -> FocusedWindowFact?
    private var resolverThread: Thread?
    private var resolverThreadState: ResolverThreadState?
    private var inFlightActivationPids: Set<pid_t> = []
    private var pendingActivationRequestsByPid: [pid_t: ActivationFactRequest] = [:]
    private var inFlightConstraintTokens: Set<WindowToken> = []
    private var resolverGeneration: UInt64 = 0

    init(
        readFocus: @escaping @Sendable (pid_t)
            -> FocusedWindowFact? = { FactResolver.readFocusedWindowFact(pid: $0) }
    ) {
        self.readFocus = readFocus
    }

    var activationRequestsInFlight: Int {
        inFlightActivationPids.count
    }

    @discardableResult
    func resolveActivationFacts(
        pid: pid_t,
        source: ActivationEventSource,
        origin: ActivationCallOrigin,
        observationGeneration: UInt64,
        sameAppFocusCausality: SameAppFocusCausality? = nil,
        callbackGeneration: UInt64? = nil,
        appVisibilityGeneration: UInt64 = 0,
        focusedAdmissionRetryExecution: AdmissionRetryExecution? = nil
    ) -> Bool {
        let request = ActivationFactRequest(
            pid: pid,
            source: source,
            origin: origin,
            observationGeneration: observationGeneration,
            requestedAtSeq: EventIntake.currentSeq(),
            sameAppFocusCausality: sameAppFocusCausality,
            callbackGeneration: callbackGeneration,
            appVisibilityGeneration: appVisibilityGeneration,
            resolverGeneration: resolverGeneration,
            focusedAdmissionRetryExecution: focusedAdmissionRetryExecution
        )
        return resolveActivationFacts(request)
    }

    @discardableResult
    private func resolveActivationFacts(_ request: ActivationFactRequest) -> Bool {
        if let factProvider {
            return EventIntake.post(
                .activationFactsResolved(
                    ActivationFacts(
                        pid: request.pid,
                        source: request.source,
                        origin: request.origin,
                        observationGeneration: request.observationGeneration,
                        requestedAtSeq: request.requestedAtSeq,
                        focusedWindow: factProvider(request.pid),
                        sameAppFocusCausality: request.sameAppFocusCausality,
                        callbackGeneration: request.callbackGeneration,
                        appVisibilityGeneration: request.appVisibilityGeneration,
                        focusedAdmissionRetryExecution: request.focusedAdmissionRetryExecution
                    )
                )
            )
        }
        if inFlightActivationPids.contains(request.pid) {
            if let superseded = pendingActivationRequestsByPid[request.pid]?.focusedAdmissionRetryExecution,
               superseded != request.focusedAdmissionRetryExecution
            {
                EventIntake.post(.focusedAdmissionRetryFactRequestSuperseded(superseded))
            }
            pendingActivationRequestsByPid[request.pid] = request
            return true
        }
        inFlightActivationPids.insert(request.pid)
        if let deferredFactProvider {
            deferredFactTask = Task { @MainActor in
                let focusedWindow = await deferredFactProvider(request.pid)
                completeActivationFactRequest(request, focusedWindow: focusedWindow)
            }
            return true
        }
        if request.pid == getpid() {
            completeActivationFactRequest(request, focusedWindow: readActivationFocus(request))
            return true
        }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let focusedWindow = readActivationFocus(request)
            scheduleOnMainRunLoop { [self] in
                completeActivationFactRequest(request, focusedWindow: focusedWindow)
            }
        }
        return true
    }

    private func completeActivationFactRequest(
        _ request: ActivationFactRequest,
        focusedWindow: FocusedWindowFact?
    ) {
        guard request.resolverGeneration == resolverGeneration else { return }
        inFlightActivationPids.remove(request.pid)
        EventIntake.post(
            .activationFactsResolved(
                ActivationFacts(
                    pid: request.pid,
                    source: request.source,
                    origin: request.origin,
                    observationGeneration: request.observationGeneration,
                    requestedAtSeq: request.requestedAtSeq,
                    focusedWindow: focusedWindow,
                    sameAppFocusCausality: request.sameAppFocusCausality,
                    callbackGeneration: request.callbackGeneration,
                    appVisibilityGeneration: request.appVisibilityGeneration,
                    focusedAdmissionRetryExecution: request.focusedAdmissionRetryExecution
                )
            )
        )
        if let pendingRequest = pendingActivationRequestsByPid.removeValue(forKey: request.pid) {
            _ = resolveActivationFacts(pendingRequest)
        }
    }

    func resolveWindowConstraints(token: WindowToken, axRef: AXWindowRef) {
        guard inFlightConstraintTokens.insert(token).inserted else { return }
        let generation = resolverGeneration
        nonisolated(unsafe) let thread = AppAXContextRegistry.contexts[token.pid]?.axThread ?? sharedResolverThread()
        Task { @MainActor in
            let constraints = try? await thread.runInLoop { _ in
                Self.readWindowConstraints(axRef)
            }
            guard generation == resolverGeneration else { return }
            inFlightConstraintTokens.remove(token)
            EventIntake.post(
                .windowConstraintsResolved(WindowConstraintsFact(token: token, constraints: constraints))
            )
        }
    }

    func stop() {
        resolverGeneration &+= 1
        inFlightActivationPids.removeAll()
        pendingActivationRequestsByPid.removeAll()
        inFlightConstraintTokens.removeAll()
        let threadState = resolverThreadState
        resolverThreadState = nil
        resolverThread = nil
        threadState?.requestStop()
    }

    func sharedResolverThread() -> Thread {
        if let resolverThread {
            return resolverThread
        }
        let threadState = ResolverThreadState()
        let thread = Thread {
            let port = NSMachPort()
            RunLoop.current.add(port, forMode: .default)
            defer {
                threadState.clearRunLoop()
                port.invalidate()
            }
            guard let runLoop = CFRunLoopGetCurrent(), threadState.markStarted(runLoop) else { return }
            CFRunLoopRun()
        }
        thread.name = "OmniWM-FactResolver"
        thread.qualityOfService = .userInitiated
        thread.start()
        resolverThread = thread
        resolverThreadState = threadState
        return thread
    }

    private nonisolated func readActivationFocus(_ request: ActivationFactRequest) -> FocusedWindowFact? {
        let pid = request.pid
        guard let activation = FocusPipelineTrace.activation(
            source: request.source, origin: request.origin, observationGeneration: request.observationGeneration
        ) else { return readFocus(pid) }
        return FocusPipelineTrace.measureFactRead(
            activation: activation, pid: pid, requestedAtSequence: request.requestedAtSeq
        ) {
            readFocus(pid)
        }
    }

    nonisolated static func readWindowConstraints(
        _ axRef: AXWindowRef,
        setTimeout: (AXUIElement, Float) -> AXError = AXUIElementSetMessagingTimeout,
        readConstraints: (AXWindowRef) -> WindowSizeConstraints? = { AXWindowService.sizeConstraints($0) }
    ) -> WindowSizeConstraints? {
        _ = setTimeout(axRef.element, AXWindowService.synchronousReadMessagingTimeout)
        defer { _ = setTimeout(axRef.element, 0) }
        return readConstraints(axRef)
    }

    nonisolated static func readFocusedWindowFact(
        pid: pid_t,
        setTimeout: (AXUIElement, Float) -> AXError = AXUIElementSetMessagingTimeout,
        copyFocusedWindow: (AXUIElement) -> (AXError, CFTypeRef?) = { appElement in
            var focusedWindow: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(
                appElement,
                kAXFocusedWindowAttribute as CFString,
                &focusedWindow
            )
            return (result, focusedWindow)
        },
        makeRef: (AXUIElement) -> AXWindowRef? = { try? AXWindowRef(element: $0) },
        readRoleAndSubrole: (AXWindowRef) -> (role: String?, subrole: String?) = {
            AXWindowService.roleAndSubrole($0)
        },
        readFullscreen: (AXWindowRef, String?) -> Bool = {
            AXWindowService.isFullscreen($0, subrole: $1)
        }
    ) -> FocusedWindowFact? {
        let appElement = AXUIElementCreateApplication(pid)
        _ = setTimeout(appElement, AXWindowService.synchronousReadMessagingTimeout)
        defer { _ = setTimeout(appElement, 0) }
        let (result, focusedWindow) = copyFocusedWindow(appElement)
        guard result == .success, let focusedWindow else { return nil }
        guard CFGetTypeID(focusedWindow) == AXUIElementGetTypeID() else { return nil }
        let axElement = unsafeDowncast(focusedWindow, to: AXUIElement.self)
        _ = setTimeout(axElement, AXWindowService.synchronousReadMessagingTimeout)
        defer { _ = setTimeout(axElement, 0) }
        guard let axRef = makeRef(axElement) else { return nil }
        if let elementPid = AXWindowService.processIdentifier(axRef), elementPid != pid {
            DiagnosticsEventRecorder.shared.recordLifecycle(
                name: "focusedAX.pidMismatch.expected=\(pid)",
                pid: elementPid,
                windowId: UInt32(exactly: axRef.windowId)
            )
        }
        let attributes = readRoleAndSubrole(axRef)
        return FocusedWindowFact(
            axRef: axRef,
            isFullscreen: readFullscreen(axRef, attributes.subrole),
            isSystemModalSurface: AXWindowService.isSystemModalSurface(
                role: attributes.role,
                subrole: attributes.subrole
            )
        )
    }
}

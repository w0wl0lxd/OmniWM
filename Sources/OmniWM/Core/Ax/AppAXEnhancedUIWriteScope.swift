// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
import Synchronization

struct AppAXEnhancedUITiming {
    let probeNs: UInt64
    var disableNs: UInt64
    var restoreNs: UInt64
}

struct AppAXEnhancedUIOperations: Sendable {
    static var enhancedUIKey: CFString {
        "AXEnhancedUserInterface" as CFString
    }

    let read: @Sendable (AXUIElement, CFString) -> (value: Bool?, timedOut: Bool)
    let write: @Sendable (AXUIElement, CFString, Bool) -> (error: AXError, timedOut: Bool)

    static let live = Self(messenger: .bounded)

    init(messenger: AXFrameMessenger) {
        read = { axApp, key in
            let probe = messenger.copy(key, of: axApp)
            return (probe.value as? Bool, probe.timedOut)
        }
        write = { axApp, key, enabled in
            messenger.write(enabled ? kCFBooleanTrue : kCFBooleanFalse, to: key, of: axApp)
        }
    }

    init(
        read: @escaping @Sendable (AXUIElement, CFString) -> Bool?,
        write: @escaping @Sendable (AXUIElement, CFString, Bool) -> AXError
    ) {
        self.read = { (read($0, $1), false) }
        self.write = { (write($0, $1, $2), false) }
    }
}

final class AppAXEnhancedUIRestore: Sendable {
    private let owed = Atomic(false)

    var isOwed: Bool {
        owed.load(ordering: .relaxed)
    }

    fileprivate func setOwed(_ value: Bool) {
        owed.store(value, ordering: .relaxed)
    }
}

final class AppAXEnhancedUISession {
    struct Acquisition {
        let wasEnabled: Bool
        let hasTimedOut: Bool
        var timing: AppAXEnhancedUITiming
    }

    let element: AXUIElement
    private let cache: LockedEnhancedUIStateMap
    private let operations: AppAXEnhancedUIOperations
    private var disabledAtActivation: UInt64?
    private var pid: pid_t?
    let restore: AppAXEnhancedUIRestore

    init(
        _ element: AXUIElement,
        restore: AppAXEnhancedUIRestore = AppAXEnhancedUIRestore(),
        cache: LockedEnhancedUIStateMap = .shared,
        operations: AppAXEnhancedUIOperations = .live
    ) {
        self.element = element
        self.restore = restore
        self.cache = cache
        self.operations = operations
    }

    func acquire(pid: pid_t, tracing: Bool, confirming: Bool = true) -> Acquisition {
        self.pid = pid
        let start = tracing ? DispatchTime.now().uptimeNanoseconds : 0
        let observation = cache.observation(for: pid)
        let enabled: Bool
        var hasTimedOut = false
        if restore.isOwed {
            enabled = true
        } else if let cached = observation.enabled {
            enabled = cached
        } else {
            let probe = read()
            if let value = probe.value {
                cache.store(value, for: pid, observedAt: observation.activation)
            }
            enabled = probe.value ?? false
            hasTimedOut = probe.timedOut
        }
        let probed = tracing ? DispatchTime.now().uptimeNanoseconds : 0
        var timing = AppAXEnhancedUITiming(
            probeNs: AppAXFrameWriteTrace.elapsedNanoseconds(from: start, to: probed),
            disableNs: 0,
            restoreNs: 0
        )
        if enabled, disabledAtActivation != observation.activation {
            restore.setOwed(true)
            let disable = write(false, confirming: confirming)
            disabledAtActivation = disable.succeeded ? observation.activation : nil
            hasTimedOut = disable.timedOut
            if tracing {
                timing.disableNs = AppAXFrameWriteTrace.elapsedNanoseconds(
                    from: probed, to: DispatchTime.now().uptimeNanoseconds
                )
            }
        }
        return Acquisition(wasEnabled: enabled, hasTimedOut: hasTimedOut, timing: timing)
    }

    static func restoreIfOwed(in app: ThreadGuardedValue<AppAXEnhancedUISession>) {
        guard app.valueIfExists?.restore.isOwed == true else { return }
        _ = app.valueIfExists?.restoreEnabledState(confirming: true)
    }

    @discardableResult
    func restoreNow(confirming: Bool = true) -> Bool {
        guard restore.isOwed, restoreEnabledState(confirming: confirming) else { return false }
        if let pid { cache.store(true, for: pid) }
        return true
    }

    private func restoreEnabledState(confirming: Bool) -> Bool {
        disabledAtActivation = nil
        guard write(true, confirming: confirming).succeeded else { return false }
        restore.setOwed(false)
        return true
    }

    private func read() -> (value: Bool?, timedOut: Bool) {
        AppAXContextRuntimeMetrics.shared.noteEnhancedUICalls(1)
        return operations.read(element, AppAXEnhancedUIOperations.enhancedUIKey)
    }

    private func write(_ enabled: Bool, confirming: Bool) -> (succeeded: Bool, timedOut: Bool) {
        AppAXContextRuntimeMetrics.shared.noteEnhancedUICalls(1)
        let result = operations.write(element, AppAXEnhancedUIOperations.enhancedUIKey, enabled)
        switch result.error {
        case .success:
            return (true, false)
        case .cannotComplete:
            return (false, result.timedOut)
        default:
            guard confirming else { return (false, false) }
            let confirmation = read()
            return (confirmation.value == enabled, confirmation.timedOut)
        }
    }
}

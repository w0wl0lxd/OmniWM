// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Darwin

extension AppDelegate {
    func installTerminationSignalHandlers() {
        guard terminationSignalSources.isEmpty else { return }
        for sig in [SIGTERM, SIGINT] {
            _ = Darwin.signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.handleTerminationSignal(sig)
                }
            }
            source.resume()
            terminationSignalSources.append(source)
        }
    }

    func stopTerminationSignalHandlers() {
        for source in terminationSignalSources {
            source.cancel()
        }
        terminationSignalSources.removeAll()
    }

    func handleTerminationSignal(_ signalNumber: Int32) {
        receivedTerminationSignal = true
        Log.lifecycle.notice("Received termination signal \(signalNumber); initiating shutdown")
        if let modalQuit = activeLaunchConflictModalQuit {
            modalQuit()
            return
        }
        NSApplication.shared.terminate(nil)
    }

    func setActiveLaunchConflictModalQuit(_ handler: (@MainActor () -> Void)?) {
        activeLaunchConflictModalQuit = handler
    }

    func clearTerminationSignalFlag() {
        receivedTerminationSignal = false
    }

    var hasReceivedTerminationSignal: Bool {
        receivedTerminationSignal
    }

    func presentLaunchConflictAlert(
        reason: LaunchConflictBlockReason,
        rescan: @escaping @MainActor () -> LaunchConflictCheckResult
    ) -> LaunchConflictGateAction {
        let previousApplication = NSWorkspace.shared.frontmostApplication.flatMap { application in
            application.processIdentifier == getpid() ? nil : application
        }
        let alert = makeLaunchConflictAlert(reason: reason)
        if receivedTerminationSignal {
            return .quit
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        var terminatedBySignal = false
        let autoRecheck = LaunchConflictAutoRecheck(scan: rescan) {
            NSApplication.shared.abortModal()
        }
        activeLaunchConflictModalQuit = {
            terminatedBySignal = true
            NSApplication.shared.abortModal()
        }
        autoRecheck.start()
        let response = alert.runModal()
        activeLaunchConflictModalQuit = nil
        autoRecheck.stop()
        let action: LaunchConflictGateAction =
            (terminatedBySignal || receivedTerminationSignal || response == .alertSecondButtonReturn)
                ? .quit
                : .checkAgain
        if action == .checkAgain {
            NSApplication.shared.deactivate()
            if let previousApplication, !previousApplication.isTerminated {
                previousApplication.activate(options: [])
            }
        }
        return action
    }

    private func makeLaunchConflictAlert(reason: LaunchConflictBlockReason) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch reason {
        case let .conflicts(conflicts):
            alert.messageText = String(localized: "Conflicting Window Managers Detected")
            let conflictList = conflicts.map { "• \($0.displayName)" }.joined(separator: "\n")
            alert.informativeText = String(localized:
                "OmniWM has not started. Quit these window managers or stop their background services. OmniWM continues automatically once they are gone, or click Check Again:\n\n\(conflictList)"
            )
        case let .unidentifiedProcess(pid):
            alert.messageText = String(localized: "Couldn’t Identify a Running Process")
            alert.informativeText = String(localized:
                "OmniWM has not started because it could not identify process \(pid) (see `ps -p \(pid)`). It retries every second; click Check Again to retry now, or quit OmniWM."
            )
        case .scanUnavailable:
            alert.messageText = String(localized: "Couldn’t Check Running Processes")
            alert.informativeText = String(localized:
                "OmniWM has not started because it could not safely inspect every running process. It retries every second; click Check Again to retry now, or quit OmniWM."
            )
        }
        alert.addButton(withTitle: String(localized: "Check Again"))
        alert.addButton(withTitle: String(localized: "Quit OmniWM"))
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        return alert
    }

    func prepareShellForQuit(
        controller: WMController,
        confirmDiscard: (Error) -> Bool
    ) async -> Bool {
        do {
            try await controller.clipboardHistoryService.flushForQuit()
        } catch {
            guard confirmDiscard(error) else {
                controller.clipboardHistoryService.resumeAfterCanceledQuit()
                return false
            }
        }
        controller.shellAppWindowManager.shutdown()
        await controller.workspaceBarManager.flushShellForQuit()
        return true
    }
}

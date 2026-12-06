// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

// launchd stops and restarts the agent with SIGTERM. Without a handler the signal kills OmniWM
// before it restores windows and drains its screen capture streams. launchd sends SIGKILL after
// its exit timeout, so a signalled quit must not wait for a dialog.
@MainActor
enum TerminationSignal {
    private static var source: (any DispatchSourceSignal)?
    private(set) static var received = false

    static func quitApplicationOnSIGTERM() {
        guard source == nil else { return }
        signal(SIGTERM, SIG_IGN)
        let signalSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        signalSource.setEventHandler {
            MainActor.assumeIsolated {
                TerminationSignal.received = true
                NSApplication.shared.terminate(nil)
            }
        }
        signalSource.resume()
        source = signalSource
    }
}

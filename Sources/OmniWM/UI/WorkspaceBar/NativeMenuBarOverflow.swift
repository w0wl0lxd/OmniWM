// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices

struct NativeMenuBarOverflow: Equatable, Sendable {
    struct Tree<Element> {
        let menuBars: () -> [Element]
        let children: (Element) -> [Element]
        let identifier: (Element) -> String?
        let frame: (Element) -> CGRect?
    }

    static let expandedIndicator = "menu-bar-overflow-indicator-expanded"

    var itemFrames: [CGRect] = []

    init(itemFrames: [CGRect] = []) {
        self.itemFrames = itemFrames
    }

    init<Element>(_ tree: Tree<Element>) {
        for menuBar in tree.menuBars() {
            let children = tree.children(menuBar)
            guard children.contains(where: { tree.identifier($0) == Self.expandedIndicator }) else { continue }
            itemFrames += children.compactMap(tree.frame).filter { !$0.isEmpty }
        }
    }

    func covers(_ frame: CGRect) -> Bool {
        itemFrames.contains { $0.intersects(frame) }
    }
}

@MainActor
final class NativeMenuBarOverflowWatcher {
    nonisolated static let agentBundleID = "com.apple.MenuBarAgent"
    private static let queue = DispatchQueue(label: "com.barut.OmniWM.nativeMenuBarOverflow", qos: .userInitiated)

    typealias AgentLookup = @MainActor () -> NSRunningApplication?
    typealias ObserverInstaller = @MainActor (pid_t, @escaping @MainActor @Sendable () -> Void) -> (() -> Void)?

    var overflow = NativeMenuBarOverflow()
    var onChange: (() -> Void)?
    private let lookupAgent: AgentLookup
    private let installObserver: ObserverInstaller
    private let readOverflow: @Sendable (pid_t) -> NativeMenuBarOverflow
    private var agent: NSRunningApplication?
    private var removeInstalledObserver: (() -> Void)?
    private var runningAppsObservation: NSKeyValueObservation?
    private var isActive = false
    private var reads = 0

    init(
        lookupAgent: @escaping AgentLookup = {
            NSRunningApplication.runningApplications(withBundleIdentifier: NativeMenuBarOverflowWatcher.agentBundleID)
                .first
        },
        installObserver: ObserverInstaller? = nil,
        readOverflow: @escaping @Sendable (pid_t) -> NativeMenuBarOverflow = { pid in
            NativeMenuBarOverflow(.live(pid: pid))
        }
    ) {
        self.lookupAgent = lookupAgent
        self.installObserver = installObserver ?? Self.makeLiveObserverInstaller()
        self.readOverflow = readOverflow
    }

    isolated deinit {
        stop()
    }

    func setActive(_ active: Bool) {
        guard active else { return stop() }
        isActive = true
        if runningAppsObservation == nil {
            runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.reconcileAgent()
                }
            }
        }
        reconcileAgent()
    }

    func reconcileAgent() {
        guard isActive else { return }
        let currentAgent = lookupAgent()
        let pidChanged = currentAgent?.processIdentifier != agent?.processIdentifier
        let agentTerminated = currentAgent?.isTerminated == true || agent?.isTerminated == true
        let needsObserver = currentAgent != nil && removeInstalledObserver == nil
        guard pidChanged || agentTerminated || needsObserver else { return }
        observeAgent(currentAgent)
    }

    private func stop() {
        isActive = false
        runningAppsObservation?.invalidate()
        runningAppsObservation = nil
        removeObserver()
        agent = nil
        reads &+= 1
        overflow = NativeMenuBarOverflow()
    }

    private func removeObserver() {
        removeInstalledObserver?()
        removeInstalledObserver = nil
    }

    private func observeAgent(_ nextAgent: NSRunningApplication?) {
        removeObserver()
        reads &+= 1
        agent = nextAgent
        guard let nextAgent, !nextAgent.isTerminated else {
            agent = nil
            return publish(NativeMenuBarOverflow())
        }
        guard let teardown = installObserver(nextAgent.processIdentifier, { [weak self] in self?.read() }) else {
            return publish(NativeMenuBarOverflow())
        }
        removeInstalledObserver = teardown
        read()
    }

    private static func makeLiveObserverInstaller() -> ObserverInstaller {
        { pid, onLayoutChange in
            final class CallbackBox: Sendable {
                let onLayoutChange: @MainActor @Sendable () -> Void
                init(_ onLayoutChange: @escaping @MainActor @Sendable () -> Void) {
                    self.onLayoutChange = onLayoutChange
                }
            }

            var created: AXObserver?
            let callback: AXObserverCallback = { _, _, _, context in
                guard let context else { return }
                let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { box.onLayoutChange() }
            }
            let box = CallbackBox(onLayoutChange)
            let context = Unmanaged.passRetained(box).toOpaque()
            guard AXObserverCreate(pid, callback, &created) == .success, let created,
                  AXObserverAddNotification(
                      created,
                      AXUIElementCreateApplication(pid),
                      kAXLayoutChangedNotification as CFString,
                      context
                  ) == .success
            else {
                Unmanaged<CallbackBox>.fromOpaque(context).release()
                return nil
            }
            let source = AXObserverGetRunLoopSource(created)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            var observer: AXObserver? = created
            return {
                guard observer != nil else { return }
                observer = nil
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
                Unmanaged<CallbackBox>.fromOpaque(context).release()
            }
        }
    }

    private func read() {
        guard let pid = agent?.processIdentifier else { return }
        reads &+= 1
        let read = reads
        let readOverflow = readOverflow
        Self.queue.async { [weak self] in
            let overflow = readOverflow(pid)
            Task { @MainActor [weak self] in
                guard let self, reads == read else { return }
                publish(overflow)
            }
        }
    }

    private func publish(_ next: NativeMenuBarOverflow) {
        guard overflow != next else { return }
        overflow = next
        onChange?()
    }
}

extension NativeMenuBarOverflow.Tree where Element == AXUIElement {
    static func live(pid: pid_t) -> Self {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, MenuBarItemLocator.messagingTimeoutSeconds)
        func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
            return value
        }
        return Self(
            menuBars: { value(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] },
            children: { value($0, kAXChildrenAttribute) as? [AXUIElement] ?? [] },
            identifier: { value($0, kAXIdentifierAttribute) as? String },
            frame: { MenuBarItemLocator.frame(of: $0) }
        )
    }
}

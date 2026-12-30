// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import OmniWMScriptHost
import OmniWMShellCore

@MainActor
final class CommandPaletteShellPresenter {
    static let queryKey = "query"
    static let resultsKey = "results"
    static let commandPrefix = "palette "
    static let beforeKey = ShellWidgetLayout.elementKey("results-before")
    static let afterKey = ShellWidgetLayout.elementKey("results-after")
    static let resultsElement = ShellWidgetLayout.elementKey(resultsKey)

    let config: ShellConfig
    let fingerprint: [String: SettingsFileAccess.Fingerprint]
    let surface: ShellWidgetSurface
    let chrome: ShellChromeView
    private let fieldFrame: CGRect
    private(set) lazy var field = surface.pinTextInput(key: Self.queryKey, frame: fieldFrame) { [weak self] event in
        self?.receiveText(event)
    }

    var onQuery: (@MainActor (String) -> Void)?
    var onCommand: (@MainActor (String) -> Void)?
    var onMenu: (@MainActor (String, ShellAnchor) -> Void)?
    var onFailure: (@MainActor () -> Void)?
    var onProblem: (@MainActor (ShellScriptFailure) -> Void)?
    var onTree: (@MainActor () -> Void)?
    var onWindowChange: (@MainActor () -> Void)?
    var beginDesktopFocus: ((NSWindow, NSWindow?) throws -> ShellDesktopSource.FocusEnd)?
    var onDesktopSessionRetired: (() -> Void)?
    weak var commandManager: WorkspaceBarManager?
    var desktopPresentations: ShellDesktopPresentations?
    weak var desktopPrompts: ShellPermissionPrompts?
    var desktopServices: ShellDesktopServices?
    var desktopSourceID: UInt64
    var rowWindow = CommandPaletteRowWindow()
    var applying = false
    var windowChanged = false
    var revealRequest = 0
    var revealedRequest: Int?

    let key = ShellBarKey(monitor: .fallback)
    private let onNetworkApprovals: ([ShellNetworkApproval]) -> Void
    private let onProviderApprovals: ([ShellProviderApproval]) -> Void
    var text = ShellTextStore()
    private var epoch: Int?
    private var mailbox: AsyncStream<ShellWidgetMessage>.Continuation?
    private var worker: Task<Void, Never>?
    private(set) var package: ShellWidgetPackage?
    private(set) var published: ShellCommandPaletteData?
    private var reportedQuery = ""
    private(set) var closed = false
    var hasTree = false
    var lastNodes: [UInt8] = []
    var lastSequence = 0
    var drawn: ShellCommandPaletteData?
    private(set) var fallback: Bool
    private let bundled: @MainActor () -> ShellCommandPaletteSource?
    private var outbox: ShellWidgetOutbox?
    private var generation = 0
    private var failures = 0
    let bitmapPrefix = "palette/" + UUID().uuidString + "/"
    var bitmaps: Set<String> = []

    var bitmapGeneration: Int {
        generation
    }

    init(
        source: ShellCommandPaletteSource,
        scale: CGFloat,
        fieldFrame: CGRect,
        onNetworkApprovals: @escaping ([ShellNetworkApproval]) -> Void = { _ in },
        onProviderApprovals: @escaping ([ShellProviderApproval]) -> Void = { _ in },
        bundled: @escaping @MainActor () -> ShellCommandPaletteSource?
    ) {
        config = source.config
        fingerprint = source.fingerprint
        fallback = source.bundled
        self.bundled = bundled
        self.onNetworkApprovals = onNetworkApprovals
        self.onProviderApprovals = onProviderApprovals
        self.fieldFrame = fieldFrame
        surface = ShellWidgetSurface(scale: scale, resources: source.resources, directories: source.directories)
        surface.allowsFlexCommands = true
        desktopSourceID = surface.sourceID
        chrome = ShellChromeView(content: surface.view)
        _ = field
        surface.onAction = { [weak self] click in
            guard let self, !closed else { return }
            perform(click)
        }
        surface.onMove = { [weak self] in
            self?.scrolled()
        }
        surface.onMenu = { [weak self] event in
            guard let self, !closed else { return }
            onMenu?(text.string(event.target), event.anchor)
        }
        outbox = ShellWidgetOutbox { [weak self] batch in
            self?.receive(batch)
        }
        start(source)
    }

    isolated deinit {
        close()
    }

    func publish(_ data: ShellCommandPaletteData, reveal request: Int? = nil) {
        if let request { revealRequest = request }
        guard !closed, data != published else { return }
        if let previous = published?.preview?.image, previous != data.preview?.image { removeBitmap(previous) }
        published = data
        if !data.open { retireBitmaps() }
        if data.query != reportedQuery, !field.hasMarkedText {
            field.setText(data.query)
            reportedQuery = data.query
        }
        var widgetData = ShellWidgetData()
        widgetData.commandPalette = data
        mailbox?.yield(.update(widgetData))
    }

    func beginSession() {
        retireDesktopSession()
        rowWindow.reset()
        revealedRequest = nil
    }

    func revealPending(for request: Int) -> Bool {
        revealedRequest != request
    }

    func slice(ids: [String], selected: Int?, limit: Float) -> CommandPaletteRowWindow.Slice {
        rowWindow.slice(ids: ids, selected: selected, limit: limit)
    }

    func setVisible(_ visible: Bool) {
        surface.setVisible(visible)
        guard !visible else { return }
        surface.restingPointer = nil
        retireDesktopSession()
    }

    func close() {
        guard !closed else { return }
        closed = true
        retireBitmaps()
        retirePackage()
        surface.onAction = nil
        surface.onMove = nil
        surface.onMenu = nil
        outbox = nil
        chrome.removeFromSuperview()
    }

    private func start(_ source: ShellCommandPaletteSource) {
        guard let outbox else { return }
        let package = ShellWidgetPackage(
            name: ShellWidgetHost.commandPaletteWidget,
            generation: generation,
            outbox: outbox,
            permissions: source.permissions,
            retireResourceImages: { [images = source.resources.resourceImages] owner in await images?.retire(owner) }
        )
        self.package = package
        let mailbox = startWorker(package, source: source.source, generation: generation)
        mailbox.yield(.bars([key: ShellBarData(scale: surface.scale)]))
        mailbox.yield(.popout(key, true))
        if let published {
            var widgetData = ShellWidgetData()
            widgetData.commandPalette = published
            mailbox.yield(.update(widgetData))
        }
    }

    private func retirePackage() {
        retireDesktopSession()
        if let package { desktopPrompts?.retireLinks(from: package.services.generation) }
        desktopServices = nil
        ShellWidgetHost.retireTraceCapture(package)
        mailbox?.finish()
        mailbox = nil
        worker?.cancel()
        worker = nil
        ShellWidgetHost.close(package)
        package = nil
    }

    private func startWorker(
        _ package: ShellWidgetPackage, source: ShellWidgetSource, generation: Int
    ) -> AsyncStream<ShellWidgetMessage>.Continuation {
        let retiring = Array(ShellWidgetHost.retiringTasks.values)
        let (messages, mailbox) = AsyncStream.makeStream(of: ShellWidgetMessage.self)
        package.capture.attach(mailbox)
        ShellWidgetHost.joinTraceCapture(package)
        package.services.attachWake { mailbox.yield(.services) }
        package.providerInbox.attachWake { mailbox.yield(.providers) }
        package.resourceInbox.attachWake { mailbox.yield(.resources) }
        self.mailbox = mailbox
        worker = Task.detached(priority: .userInitiated) { [weak self] in
            for task in retiring { await task.value }
            guard !Task.isCancelled else { await package.close()
                return
            }
            if let failure = await package.load(source) {
                await self?.loadFailed(failure, generation: generation)
            } else {
                for await message in messages {
                    guard !Task.isCancelled else { break }
                    await package.receive(message)
                }
            }
            await package.close()
        }
        return mailbox
    }

    private func receiveText(_ event: ShellEvent) {
        guard !closed, event.kind == .textChange, let query = event.text else { return }
        reportedQuery = query
        onQuery?(query)
    }

    private func perform(_ click: ShellClick) {
        guard click.action & OMNI_ACTION_HANDLER != 0 else {
            performCommand(click)
            return
        }
        var event = click.event
        let id = ShellInvocation.next()
        event.invocationID = id
        event.sourceID = desktopSourceID
        if let token = event.trackingToken { surface.bindGestureInvocation(trackToken: token, invocationID: id) }
        var enqueued = false
        defer { if !enqueued { surface.acknowledgeGesture(through: id) } }
        guard let package, let mailbox else { return }
        let sequence = click.sequence ?? surface.sequence
        if event.isGesture {
            let gesture = ShellGestureBox.Gesture(
                bar: key, view: .popout, action: click.action, sequence: sequence, event: event
            )
            if let pending = package.gestures.post(gesture) {
                if case .enqueued = mailbox.yield(.gesture(pending)) { enqueued = true }
            } else { enqueued = true }
        } else {
            package.gestures.seal()
            if case .enqueued = mailbox.yield(.invoke(
                key, .popout, action: click.action, sequence: sequence, event: event
            )) {
                enqueued = true
            }
        }
    }

    private func performCommand(_ click: ShellClick) {
        let command = text.string(click.action)
        guard command.hasPrefix(Self.commandPrefix) else { return }
        let action = command.dropFirst(Self.commandPrefix.count)
        if applying, click.event.kind == .hover, click.event.phase == .began, action.hasPrefix("highlight ") {
            return
        }
        if action.hasPrefix("menu ") {
            onMenu?(String(action.dropFirst("menu ".count)), click.anchor)
        } else if click.event.kind != .hover || click.event.phase == .began {
            onCommand?(String(action))
        }
    }

    func receive(_ batch: [String: ShellWidgetDelivery]) {
        guard !closed, let delivery = batch[ShellWidgetHost.commandPaletteWidget],
              delivery.generation == generation
        else { return }
        if let effects = delivery.effects, !deliverEffects(effects) { return }
        let treeKey = ShellTreeKey(bar: key, view: .popout)
        let acknowledgement = delivery.acknowledgements[treeKey]?.invocationID ?? 0
        if let failure = delivery.failure { onProblem?(failure) }
        guard let tree = delivery.trees[treeKey] else {
            surface.acknowledgeGesture(through: acknowledgement)
            if delivery.failure != nil { countFailure(delivery.failure) }
            return
        }
        let anchor = visibleAnchor()
        applying = true
        drawn = nil
        let inputs = epoch != delivery.epoch ? surface.readOnlyInputStates() : []
        if epoch != delivery.epoch {
            epoch = delivery.epoch
            text = ShellTextStore()
            surface.scene.holdCommits()
            surface.reset(text: text)
        }
        text.ingest(delivery.strings, count: delivery.stringCount, shaped: delivery.shaped)
        surface.sequence = tree.sequence
        guard surface.apply(tree.nodes, text: text, gestureAcknowledgement: acknowledgement, keeping: anchor) else {
            applying = false
            surface.scene.releaseCommits()
            countFailure(nil)
            return
        }
        if delivery.failure == nil { failures = 0 }
        surface.restoreReadOnlyInputStates(inputs)
        lastNodes = tree.nodes
        lastSequence = tree.sequence
        applied()
    }
}

extension CommandPaletteShellPresenter {
    func fail() {
        guard !closed else { return }
        Log.shell.error("The command palette widget failed; closing the palette")
        close()
        onFailure?()
    }

    func updateDisplayContext(scale: CGFloat) {
        let previous = surface.scale
        surface.updateDisplayContext(scale: scale)
        guard surface.scale != previous else { return }
        mailbox?.yield(.bars([key: ShellBarData(scale: surface.scale)]))
    }

    private func loadFailed(_ failure: ShellScriptFailure, generation: Int) {
        guard !closed, generation == self.generation else { return }
        onProblem?(failure)
        fallBack(failure)
    }

    private func countFailure(_ failure: ShellScriptFailure?) {
        failures += 1
        if failures >= ShellWidgetHost.failureLimit { fallBack(failure) }
    }

    private func fallBack(_ failure: ShellScriptFailure?) {
        guard !fallback, let source = bundled() else {
            fail()
            return
        }
        let reason = failure?.localizedDescription ?? "its tree could not be applied"
        Log.shell.error("The command palette style failed (\(reason)); using the bundled palette")
        fallback = true
        retireBitmaps()
        surface.cancelInput()
        retirePackage()
        generation += 1
        failures = 0
        epoch = nil
        onWindowChange?()
        start(source)
    }

    private func deliverEffects(_ effects: borrowing ShellWidgetDelivery.Effects) -> Bool {
        if let services = effects.services {
            if !services.desktop.isEmpty { deliverDesktop(services.desktop) }
            if !services.network.isEmpty { onNetworkApprovals(services.network) }
            if !services.providers.isEmpty { onProviderApprovals(services.providers) }
        }
        guard !effects.commands.isEmpty else { return true }
        let sourceID = desktopSourceID
        deliverCommands(effects.commands, mailbox: mailbox)
        return !closed && desktopSourceID == sourceID
    }
}

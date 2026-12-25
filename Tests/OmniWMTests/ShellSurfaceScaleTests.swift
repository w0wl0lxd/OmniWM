// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class ShellSurfaceScaleTests: XCTestCase {
    func testASurfaceMadeForANewScaleSyncsTheSlotSize() async throws {
        let key = ShellBarKey(monitor: Monitor.ID(displayId: 95_301))
        let (host, layoutChanges) = try startHost(key: key)
        defer { host.stop() }
        let natural = CGSize(width: 42, height: 18)
        await layoutChanges.wait { host.slots(for: key.monitor).first?.size == natural }

        let retinaView = try XCTUnwrap(host.surfaceView(widget: "test", key: key, scale: 2) as? ShellSurfaceView)
        XCTAssertEqual(try XCTUnwrap(retinaView.surface).scale, 2)

        let instance = try XCTUnwrap(host.widgets["test"]?.instances[key])
        instance.size = CGSize(width: 10, height: 10)
        host.refreshSlots()
        XCTAssertEqual(host.slots(for: key.monitor).first?.size, CGSize(width: 10, height: 10))

        let view = try XCTUnwrap(host.surfaceView(widget: "test", key: key, scale: 1) as? ShellSurfaceView)
        XCTAssertFalse(view === retinaView)
        XCTAssertEqual(try XCTUnwrap(view.surface).scale, 1)
        XCTAssertEqual(instance.size, natural)
        XCTAssertEqual(host.slots(for: key.monitor).first?.size, natural)
    }

    private func startHost(key: ShellBarKey) throws -> (ShellWidgetHost, AsyncStream<Void>) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let widget = root.appendingPathComponent("shell/widgets/test", isDirectory: true)
        try FileManager.default.createDirectory(at: widget, withIntermediateDirectories: true)
        try Data("return { profiles = { default = { trailing = { \"test\" } } } }\n".utf8)
            .write(to: root.appendingPathComponent("shell/shell.luau"))
        try Data("function render(ctx) return ui.box{ w = 42, h = 18 } end".utf8)
            .write(to: widget.appendingPathComponent("init.luau"))
        let (changes, changed) = boundedChanges()
        let host = ShellWidgetHost(
            configDirectory: root,
            resources: ShellResources(motion: MotionPolicy(animationsEnabled: false)),
            world: { ShellWorldData() },
            vars: { [:] },
            bars: { [key: ShellBarData()] },
            onLayoutChange: { changed.yield() },
            onCommand: { _, _ in },
            onMenu: { _ in },
            onPreview: { _ in },
            onDrag: { _ in },
            onPopoutChange: {},
            onTitleDemandChange: { _ in }
        )
        host.start()
        return (host, changes)
    }
}

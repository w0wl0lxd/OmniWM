// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import OmniWMScriptHost
import OmniWMShellCore
import XCTest

@MainActor
final class ShellIslandInputTests: XCTestCase {
    @MainActor
    private final class Fixture {
        let widget: ShellRenderedWidget
        let island: ShellIsland
        let monitor: Monitor
        var events: [ShellClick] = []
        private static let display: UInt32 = 95101

        init(_ body: String) throws {
            _ = NSApplication.shared
            monitor = Monitor(
                id: .init(displayId: Self.display), displayId: Self.display,
                frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 868),
                hasNotch: false, name: "Island input \(Self.display)"
            )
            widget = try ShellRenderedWidget(name: "island-input", source: "function render(ctx) " + body + " end")
            widget.surface.sequence = 1
            widget.render(ShellBarData())
            island = ShellIsland(
                surface: widget.surface, monitor: monitor, size: CGSize(width: 300, height: 150),
                registry: OwnedWindowRegistry(surfaceCoordinator: SurfaceCoordinator())
            )
            widget.surface.onAction = { [weak self] in self?.events.append($0) }
        }

        func show(_ visible: Bool = true) {
            island.update(monitor: monitor, size: CGSize(width: 300, height: 150), visible: visible, level: .normal)
        }

        func screenPoint(_ point: CGPoint) -> CGPoint {
            CGPoint(x: island.geometry.frame.minX + point.x, y: island.geometry.frame.maxY - point.y)
        }

        func render(seconds: Double, sequence: Int) {
            widget.set("seconds") { $0.number(seconds) }
            widget.surface.sequence = sequence
            widget.render(ShellBarData())
        }
    }

    func testOutsideOnlyTargetKeepsEnvelopeTransparentAndUsesCurrentLocalCoordinatesAndSequence() throws {
        let fixture =
            try Fixture(
                "return ui.box{w=120,h=70,center=false,pad=10+(ctx.data.seconds or 0),ui.box{w=40,h=20,onOutsidePress=function() end}}"
            )
        defer { fixture.island.close() }
        fixture.show()
        XCTAssertTrue(fixture.island.hasOutsidePress)
        XCTAssertTrue(fixture.island.regions.isEmpty)
        XCTAssertFalse(fixture.widget.surface.hasAction(at: CGPoint(x: 20, y: 15)))
        var event = ShellEvent(button: .right)
        event.kind = .outsidePress
        fixture.island.outsidePress(at: fixture.screenPoint(CGPoint(x: 20, y: 15)), event: event)
        XCTAssertTrue(fixture.events.isEmpty)
        fixture.island.outsidePress(at: fixture.screenPoint(CGPoint(x: 80, y: 15)), event: event)
        XCTAssertEqual(fixture.events.count, 1)
        XCTAssertEqual(fixture.events[0].event.x, 70)
        XCTAssertEqual(fixture.events[0].event.y, 5)
        XCTAssertEqual(fixture.events[0].event.button, .right)
        XCTAssertEqual(fixture.events[0].sequence, 1)

        fixture.render(seconds: 5, sequence: 9)
        fixture.island.outsidePress(at: fixture.screenPoint(CGPoint(x: 80, y: 25)), event: event)
        XCTAssertEqual(fixture.events.count, 2)
        XCTAssertEqual(fixture.events[1].event.x, 65)
        XCTAssertEqual(fixture.events[1].event.y, 10)
        XCTAssertEqual(fixture.events[1].sequence, 9)
    }

    func testOutsideTargetsUseAncestorScrollClipAndIgnoreFullyClippedAndInvisibleDeclarations() throws {
        let fixture =
            try Fixture(
                "return ui.column{w=40,h=20,scroll=true,ui.box{w=40,h=40,onOutsidePress=function() end},ui.box{w=40,h=20,onOutsidePress=function() end},ui.box{w=40,h=20,opacity=0,onOutsidePress=function() end}}"
            )
        defer { fixture.island.close() }
        fixture.show()
        XCTAssertEqual(fixture.widget.surface.outsidePressTargets.count, 3)
        var event = ShellEvent()
        event.kind = .outsidePress
        fixture.island.outsidePress(at: fixture.screenPoint(CGPoint(x: 5, y: 10)), event: event)
        XCTAssertTrue(fixture.events.isEmpty)
        fixture.island.outsidePress(at: fixture.screenPoint(CGPoint(x: 5, y: 30)), event: event)
        XCTAssertEqual(fixture.events.count, 1)
        XCTAssertEqual(fixture.events.first?.event.y, 30)
    }

    func testOutsidePressIsClaimedOnlyByAnotherPointerElementInsideTheIslandRegions() throws {
        let fixture = try Fixture("""
        return ui.stack{w=300,h=150,align='topLeading',
            ui.box{align='topLeading',w=40,h=20,onOutsidePress=function(c,e) c.state.claimed=e.claimed end},
            ui.box{align='topLeading',dx=100,w=40,h=20,onClick='island-input-button'},
            ui.box{align='topLeading',dx=200,w=40,h=20,fill='#336699'},
            ui.text{align='topLeading',dx=200,dy=120,text=tostring(ctx.state.claimed)}}
        """)
        defer { fixture.island.close() }
        fixture.show()
        var event = ShellEvent()
        event.kind = .outsidePress
        let frame = fixture.island.geometry.frame
        let presses = [
            (fixture.screenPoint(CGPoint(x: 120, y: 10)), true),
            (fixture.screenPoint(CGPoint(x: 220, y: 10)), false),
            (fixture.screenPoint(CGPoint(x: 120, y: 80)), false),
            (CGPoint(x: frame.minX - 40, y: frame.maxY - 10), false)
        ]
        for (index, (point, claimed)) in presses.enumerated() {
            fixture.island.outsidePress(at: point, event: event)
            XCTAssertEqual(fixture.events.count, index + 1, "\(point)")
            let press = try XCTUnwrap(fixture.events.last)
            XCTAssertEqual(press.event.claimed, claimed, "\(point)")
            fixture.widget.invoke(press.action, event: press.event)
            fixture.render(seconds: Double(index), sequence: index + 2)
            XCTAssertEqual(fixture.widget.strings().last, String(claimed), "\(point)")
        }
    }

    func testMonitorDemandStopsAndRestartsAndIgnoresOldGenerationWithoutConsumingLocalClick() throws {
        let host = host(FocusPolicyEngine())
        let fixture = try Fixture("return ui.box{w=40,h=20,onOutsidePress=function() end}")
        attach(fixture, to: host)
        defer { host.closeIslands() }
        host.updateIslandInputMonitoring()
        XCTAssertNil(host.islandInputMonitors)
        fixture.show()
        XCTAssertNotNil(host.islandInputMonitors)
        let firstGeneration = host.islandInputGeneration
        host.updateIslandInputMonitoring()
        XCTAssertEqual(host.islandInputGeneration, firstGeneration)
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: fixture.screenPoint(CGPoint(x: 80, y: 30)), modifierFlags: [.shift],
            timestamp: 1, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        XCTAssertTrue(host.handleIslandLocalPress(event, generation: firstGeneration) === event)
        XCTAssertEqual(fixture.events.count, 1)
        XCTAssertEqual(fixture.events.first?.event.shift, true)

        fixture.show(false)
        XCTAssertNil(host.islandInputMonitors)
        XCTAssertTrue(host.handleIslandLocalPress(event, generation: firstGeneration) === event)
        XCTAssertEqual(fixture.events.count, 1)
        fixture.show()
        XCTAssertNotNil(host.islandInputMonitors)
        XCTAssertNotEqual(host.islandInputGeneration, firstGeneration)
        _ = host.handleIslandLocalPress(event, generation: firstGeneration)
        XCTAssertEqual(fixture.events.count, 1)
        _ = host.handleIslandLocalPress(event, generation: host.islandInputGeneration)
        XCTAssertEqual(fixture.events.count, 2)
        fixture.widget.surface.reset(text: fixture.widget.text)
        XCTAssertFalse(fixture.island.hasOutsidePress)
        XCTAssertNil(host.islandInputMonitors)
    }

    func testOutsidePressEvaluatesLivePresentedFrameDuringRevealAnimation() throws {
        _ = NSApplication.shared
        let monitor = Monitor(
            id: .init(displayId: 95102), displayId: 95102,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 868),
            hasNotch: false, name: "Island reveal outside press"
        )
        let source = """
        function render(ctx)
            local open = ctx.data.seconds == 1
            return ui.stack{w=300,h=150,align='topLeading',
                open and ui.stack{key='panel',reveal={response=0.4,bounce=0},align='topLeading',dx=50,dy=20,w=200,h=100,
                    ui.box{key='content',w=200,h=100,
                        morph={anchor={x=0,y=0},stops={{at=0,scale=0.1,opacity=0},{at=0.05,scale=0.1,opacity=1},{at=1,scale=1,opacity=1}}},
                        onOutsidePress=function() end}} or nil}
        end
        """
        let resources = ShellResources(motion: MotionPolicy(animationsEnabled: true))
        let widget = try ShellRenderedWidget(name: "island-reveal-outside", source: source, resources: resources)
        @MainActor final class ClockBox {
            var now: CFTimeInterval = 100
        }
        let clock = ClockBox()
        widget.surface.clock = { clock.now }
        widget.surface.sequence = 1
        widget.render(ShellBarData())
        let island = ShellIsland(
            surface: widget.surface, monitor: monitor, size: CGSize(width: 300, height: 150),
            registry: OwnedWindowRegistry(surfaceCoordinator: SurfaceCoordinator())
        )
        defer { island.close() }
        var events: [ShellClick] = []
        widget.surface.onAction = { events.append($0) }
        island.update(monitor: monitor, size: CGSize(width: 300, height: 150), visible: true, level: .normal)
        widget.set("seconds") { $0.number(1) }
        widget.surface.sequence = 2
        widget.render(ShellBarData())
        XCTAssertTrue(island.hasOutsidePress)
        let screenPoint: (CGPoint) -> CGPoint = {
            CGPoint(x: island.geometry.frame.minX + $0.x, y: island.geometry.frame.maxY - $0.y)
        }
        var event = ShellEvent()
        event.kind = .outsidePress
        island.outsidePress(at: screenPoint(CGPoint(x: 280, y: 140)), event: event)
        XCTAssertTrue(events.isEmpty)
        clock.now += 0.35
        island.outsidePress(at: screenPoint(CGPoint(x: 150, y: 70)), event: event)
        XCTAssertTrue(events.isEmpty, "clicking inside the live expanded reveal frame must not trigger outsidePress")
        island.outsidePress(at: screenPoint(CGPoint(x: 280, y: 140)), event: event)
        XCTAssertEqual(events.count, 1)
    }

    private func attach(_ fixture: Fixture, to host: ShellWidgetHost) {
        host.config.island = ShellIslandConfig()
        host.islandWindows[fixture.monitor.id] = fixture.island
        host.islandData[key(fixture)] = ShellBarData(surface: ShellIslandData(
            monitor: fixture.monitor, geometry: fixture.island.geometry, visible: true, fullscreen: false
        ))
        host.connectIslandInput(fixture.island, on: fixture.monitor.id)
    }

    private func key(_ fixture: Fixture) -> ShellBarKey {
        ShellBarKey(monitor: fixture.monitor.id, placement: .island)
    }

    private func host(_ policy: FocusPolicyEngine) -> ShellWidgetHost {
        ShellWidgetHost(
            configDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            resources: ShellResources(motion: MotionPolicy(animationsEnabled: false)), focusPolicyEngine: policy,
            world: { ShellWorldData() }, vars: { [:] }, bars: { [:] }, onLayoutChange: {},
            onCommand: { _, _ in }, onMenu: { _ in }, onPreview: { _ in }, onDrag: { _ in },
            onPopoutChange: {}, onTitleDemandChange: { _ in }
        )
    }
}

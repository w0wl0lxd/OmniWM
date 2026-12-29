// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Dispatch

struct IPCCommandIntake: Sendable {
    let perform: @MainActor @Sendable (WMController) -> ExternalCommandResult
    let completion: @MainActor @Sendable (ExternalCommandResult) -> Void
}

struct LeftMouseDownIntake: Sendable {
    let location: CGPoint
    let modifiers: CGEventFlags
    let timestamp: CGEventTimestamp
    let windowServerFrames: [WindowToken: CGRect]
    var dragTarget: (location: CGPoint, windowId: Int)?
    var clickCount: Int64 = 1
    var scriptGeometryGeneration: UInt64 = 0
    var scriptGeometryWindowID: UInt32 = 0
}

struct MouseScrollIntake: Sendable {
    var location: CGPoint
    var deltaX: CGFloat
    var deltaY: CGFloat
    let momentumPhase: UInt32
    let phase: UInt32
    let modifiersRawValue: UInt64
    var isContinuous: Bool = false
    var senderId: UInt64?

    private static let axisEpsilon: CGFloat = 0.001

    var modifiers: CGEventFlags {
        CGEventFlags(rawValue: modifiersRawValue)
    }

    func matches(_ other: MouseScrollIntake) -> Bool {
        modifiersRawValue == other.modifiersRawValue
            && momentumPhase == other.momentumPhase
            && phase == other.phase
            && isContinuous == other.isContinuous
            && senderId == other.senderId
    }

    func canCoalesce(_ other: MouseScrollIntake) -> Bool {
        axisSignature == other.axisSignature
    }

    mutating func accumulate(_ other: MouseScrollIntake) {
        deltaX += other.deltaX
        deltaY += other.deltaY
        location = other.location
    }

    private var axisSignature: (Int, Int) {
        (Self.signedAxis(deltaX), Self.signedAxis(deltaY))
    }

    private static func signedAxis(_ delta: CGFloat) -> Int {
        guard abs(delta) > axisEpsilon else { return 0 }
        return delta > 0 ? 1 : -1
    }
}

enum IntakeEvent: Sendable {
    case axWindow(AXWindowIntakeEvent)
    case application(ApplicationIntakeEvent)
    case observedApplication(ApplicationIntakeEvent, ScriptApplicationIntake)
    case activationFactsResolved(ActivationFacts)
    case focusedAdmissionRetryFactRequestSuperseded(AdmissionRetryExecution)
    case activeSpaceChanged
    case cgs(CGSWindowEvent)
    case display(DisplayConfigurationObserver.DisplayEvent)
    case displayConfigurationChanged(DisplayConfigurationObserver.ConfigurationChange)
    case hotkeyInvocation(HotkeyInvocation)
    case windowSwitcherAction(WindowSwitcherAction, generation: UInt64)
    case intentExpired(intentId: IntentID, deadlineGeneration: UInt64)
    case ipcCommand(IPCCommandIntake)
    case leftMouseDown(LeftMouseDownIntake)
    case leftMouseUp(location: CGPoint, receivedDragWithoutWindow: Bool = false)
    case mouseDragged(button: MouseEventHandler.MouseButton, location: CGPoint)
    case modifierMouseMove(CGPoint, released: Bool)
    case modifierMouseResizeDragged(CGPoint)
    case modifierMouseResizeReleased(CGPoint)
    case mouseMoved(location: CGPoint, modifiersRawValue: UInt64, windowIdUnderPointer: Int?)
    case mouseScroll(MouseScrollIntake)
    case nativeFullscreenTransitionExpired(originalToken: WindowToken, generation: Int)
    case pointerEdgeCrossed(target: Monitor.ID)
    case pointerEdgeOwnershipChanged
    case secureInputStateMayHaveChanged(session: UInt32)
    case systemSleep
    case systemWake
    case windowConstraintsResolved(WindowConstraintsFact)
}

struct StampedIntakeEvent: Sendable {
    let seq: UInt64
    let event: IntakeEvent
    let enqueuedUptimeNs: UInt64?

    init(
        seq: UInt64,
        event: IntakeEvent,
        enqueuedUptimeNs: UInt64? = EventIntakeTrace.shared.isActive ? DispatchTime.now().uptimeNanoseconds : nil
    ) {
        self.seq = seq
        self.event = event
        self.enqueuedUptimeNs = enqueuedUptimeNs
    }

    func replacingEvent(with event: IntakeEvent) -> StampedIntakeEvent {
        StampedIntakeEvent(seq: seq, event: event, enqueuedUptimeNs: enqueuedUptimeNs)
    }
}

// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMAutomation

extension IPCJSONWriter {
    mutating func value(_ value: borrowing [IPCDwindleNode]) throws {
        begin(91)
        var first = true
        let span = value.span
        var index = 0
        while index < span.count {
            item(&first)
            try self.value(span[index])
            index += 1
        }
        end(93)
    }

    mutating func value(_ value: borrowing IPCDirection) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCDwindleTree) throws {
        begin(123)
        var first = true
        self.key("nodes", &first)
        try self.value(value.nodes)
        if let fieldValue = value.preselect {
            self.key("preselect", &first)
            try self.value(fieldValue)
        }
        self.key("revision", &first)
        try self.value(value.revision)
        self.key("workspaceId", &first)
        try self.value(value.workspaceId)
        end(125)
    }

    mutating func value(_ value: borrowing IPCDwindleTreeQueryResult) throws {
        begin(123)
        var first = true
        self.key("tooLarge", &first)
        try self.value(value.tooLarge)
        if let fieldValue = value.tree {
            self.key("tree", &first)
            try self.value(fieldValue)
        }
        if let fieldValue = value.workspace {
            self.key("workspace", &first)
            try self.value(fieldValue)
        }
        end(125)
    }

    mutating func value(_ value: borrowing IPCInactiveDimmingDirection) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCInactiveDimmingQueryResult) throws {
        begin(123)
        var first = true
        self.key("direction", &first)
        try self.value(value.direction)
        self.key("enabled", &first)
        try self.value(value.enabled)
        self.key("strength", &first)
        try self.value(value.strength)
        end(125)
    }

    mutating func value(_ value: borrowing IPCExternalClaimsDisplay) throws {
        begin(123)
        var first = true
        self.key("id", &first)
        try self.value(value.id)
        if let fieldValue = value.uuid {
            self.key("uuid", &first)
            try self.value(fieldValue)
        }
        end(125)
    }

    mutating func value(_ value: borrowing [IPCExternalClaimsDisplay]) throws {
        begin(91)
        var first = true
        let span = value.span
        var index = 0
        while index < span.count {
            item(&first)
            try self.value(span[index])
            index += 1
        }
        end(93)
    }

    mutating func value(_ value: borrowing IPCExternalClaimsWindow) throws {
        begin(123)
        var first = true
        self.key("id", &first)
        try self.value(value.id)
        self.key("ownerPID", &first)
        try self.value(value.ownerPID)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCExternalClaimsWindow]) throws {
        begin(91)
        var first = true
        let span = value.span
        var index = 0
        while index < span.count {
            item(&first)
            try self.value(span[index])
            index += 1
        }
        end(93)
    }

    mutating func value(_ value: borrowing IPCExternalClaimsProducer) throws {
        begin(123)
        var first = true
        self.key("displayReservations", &first)
        try self.value(value.displayReservations)
        self.key("displays", &first)
        try self.value(value.displays)
        self.key("generation", &first)
        try self.value(value.generation)
        self.key("id", &first)
        try self.value(value.id)
        if let fieldValue = value.name {
            self.key("name", &first)
            try self.value(fieldValue)
        }
        self.key("ownerReservations", &first)
        try self.value(value.ownerReservations)
        self.key("pid", &first)
        try self.value(value.pid)
        self.key("windows", &first)
        try self.value(value.windows)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCExternalClaimsProducer]) throws {
        begin(91)
        var first = true
        let span = value.span
        var index = 0
        while index < span.count {
            item(&first)
            try self.value(span[index])
            index += 1
        }
        end(93)
    }

    mutating func value(_ value: borrowing IPCExternalClaimsReservation) throws {
        begin(123)
        var first = true
        self.key("name", &first)
        try self.value(value.name)
        self.key("productID", &first)
        try self.value(value.productID)
        self.key("serialNumber", &first)
        try self.value(value.serialNumber)
        self.key("token", &first)
        try self.value(value.token)
        self.key("vendorID", &first)
        try self.value(value.vendorID)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCExternalClaimsReservation]) throws {
        begin(91)
        var first = true
        let span = value.span
        var index = 0
        while index < span.count {
            item(&first)
            try self.value(span[index])
            index += 1
        }
        end(93)
    }

    mutating func value(_ value: borrowing IPCExternalClaimsQueryResult) throws {
        begin(123)
        var first = true
        self.key("active", &first)
        try self.value(value.active)
        self.key("activeProducerCount", &first)
        try self.value(value.activeProducerCount)
        self.key("boundWindowClaimCount", &first)
        try self.value(value.boundWindowClaimCount)
        self.key("claimedDisplays", &first)
        try self.value(value.claimedDisplays)
        self.key("effectiveDisplays", &first)
        try self.value(value.effectiveDisplays)
        self.key("enabled", &first)
        try self.value(value.enabled)
        self.key("heldWindows", &first)
        try self.value(value.heldWindows)
        self.key("notYetBoundWindows", &first)
        try self.value(value.notYetBoundWindows)
        self.key("producers", &first)
        try self.value(value.producers)
        self.key("protocolVersion", &first)
        try self.value(value.protocolVersion)
        self.key("refusedMainDisplays", &first)
        try self.value(value.refusedMainDisplays)
        self.key("requestedDisplays", &first)
        try self.value(value.requestedDisplays)
        self.key("reservations", &first)
        try self.value(value.reservations)
        self.key("revision", &first)
        try self.value(value.revision)
        if let fieldValue = value.session {
            self.key("session", &first)
            try self.value(fieldValue)
        }
        if let fieldValue = value.status {
            self.key("status", &first)
            try self.value(fieldValue)
        }
        end(125)
    }

    mutating func value(_ value: borrowing IPCResult.Payload) throws {
        switch value {
        case let .pong(payload): try self.value(payload)
        case let .version(payload): try self.value(payload)
        case let .capture(payload): try self.value(payload)
        case let .workspaceBar(payload): try self.value(payload)
        case let .activeWorkspace(payload): try self.value(payload)
        case let .focusedMonitor(payload): try self.value(payload)
        case let .apps(payload): try self.value(payload)
        case let .focusedWindow(payload): try self.value(payload)
        case let .windows(payload): try self.value(payload)
        case let .unmanagedWindows(payload): try self.value(payload)
        case let .workspaces(payload): try self.value(payload)
        case let .displays(payload): try self.value(payload)
        case let .rules(payload): try self.value(payload)
        case let .ruleActions(payload): try self.value(payload)
        case let .queries(payload): try self.value(payload)
        case let .commands(payload): try self.value(payload)
        case let .subscriptions(payload): try self.value(payload)
        case let .capabilities(payload): try self.value(payload)
        case let .subscribed(payload): try self.value(payload)
        case let .windowMarks(payload): try self.value(payload)
        case let .windowGather(payload): try self.value(payload)
        case let .metrics(payload): try self.value(payload)
        case let .shellWidgets(payload): try self.value(payload)
        case let .shellRender(payload): try self.value(payload)
        case let .dwindleTree(payload): try self.value(payload)
        case let .inactiveDimming(payload): try self.value(payload)
        case let .externalClaims(payload): try self.value(payload)
        }
    }
}

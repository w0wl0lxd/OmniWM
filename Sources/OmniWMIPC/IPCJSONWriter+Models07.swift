// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension IPCJSONWriter {
    mutating func value(_ value: borrowing IPCCapabilitiesQueryResult) throws {
        begin(123)
        var first = true
        if let fieldValue = value.appVersion {
            self.key("appVersion", &first)
            try self.value(fieldValue)
        }
        self.key("authorizationRequired", &first)
        try self.value(value.authorizationRequired)
        self.key("captureActions", &first)
        try self.value(value.captureActions)
        self.key("commands", &first)
        try self.value(value.commands)
        self.key("configActions", &first)
        try self.value(value.configActions)
        self.key("protocolVersion", &first)
        try self.value(value.protocolVersion)
        self.key("queries", &first)
        try self.value(value.queries)
        self.key("ruleActions", &first)
        try self.value(value.ruleActions)
        self.key("shellActions", &first)
        try self.value(value.shellActions)
        self.key("subscriptions", &first)
        try self.value(value.subscriptions)
        self.key("windowActions", &first)
        try self.value(value.windowActions)
        self.key("windowGatherActions", &first)
        try self.value(value.windowGatherActions)
        self.key("windowIdScope", &first)
        try self.value(value.windowIdScope)
        self.key("windowMarkActions", &first)
        try self.value(value.windowMarkActions)
        self.key("workspaceActions", &first)
        try self.value(value.workspaceActions)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCSubscriptionChannel]) throws {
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

    mutating func value(_ value: borrowing IPCSubscribeResult) throws {
        begin(123)
        var first = true
        self.key("channels", &first)
        try self.value(value.channels)
        end(125)
    }

    mutating func value(_ value: borrowing IPCWindowMarkEntry) throws {
        begin(123)
        var first = true
        self.key("app", &first)
        try self.value(value.app)
        self.key("id", &first)
        try self.value(value.id)
        self.key("name", &first)
        try self.value(value.name)
        if let fieldValue = value.title {
            self.key("title", &first)
            try self.value(fieldValue)
        }
        self.key("workspace", &first)
        try self.value(value.workspace)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCWindowMarkEntry]) throws {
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

    mutating func value(_ value: borrowing IPCWindowMarksResult) throws {
        begin(123)
        var first = true
        self.key("marks", &first)
        try self.value(value.marks)
        end(125)
    }

    mutating func value(_ value: borrowing IPCWindowGatherOutcome) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowGatherReason) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowGatherWindowStatus) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCWindowGatherWindowResult) throws {
        begin(123)
        var first = true
        if let fieldValue = value.reason {
            self.key("reason", &first)
            try self.value(fieldValue)
        }
        self.key("status", &first)
        try self.value(value.status)
        self.key("windowId", &first)
        try self.value(value.windowId)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCWindowGatherWindowResult]) throws {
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

    mutating func value(_ value: borrowing IPCWindowGatherResult) throws {
        begin(123)
        var first = true
        self.key("outcome", &first)
        try self.value(value.outcome)
        if let fieldValue = value.reason {
            self.key("reason", &first)
            try self.value(fieldValue)
        }
        self.key("windows", &first)
        try self.value(value.windows)
        if let fieldValue = value.workspace {
            self.key("workspace", &first)
            try self.value(fieldValue)
        }
        end(125)
    }

    mutating func value(_ value: borrowing IPCConfigActionName) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCConfigClampedValue) throws {
        begin(123)
        var first = true
        self.key("applied", &first)
        try self.value(value.applied)
        self.key("key", &first)
        try self.value(value.key)
        self.key("value", &first)
        try self.value(value.value)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCConfigClampedValue]) throws {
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

    mutating func value(_ value: borrowing IPCConfigIssue) throws {
        begin(123)
        var first = true
        self.key("id", &first)
        try self.value(value.id)
        self.key("message", &first)
        try self.value(value.message)
        self.key("severity", &first)
        try self.value(value.severity)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCConfigIssue]) throws {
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

    mutating func value(_ value: borrowing IPCConfigOutcome) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCConfigUnknownKey) throws {
        begin(123)
        var first = true
        self.key("path", &first)
        try self.value(value.path)
        if let fieldValue = value.suggestion {
            self.key("suggestion", &first)
            try self.value(fieldValue)
        }
        end(125)
    }

    mutating func value(_ value: borrowing [IPCConfigUnknownKey]) throws {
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
}

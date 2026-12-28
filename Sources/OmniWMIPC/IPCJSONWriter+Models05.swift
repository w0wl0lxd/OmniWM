// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMAutomation

extension IPCJSONWriter {
    mutating func fields3(_ value: borrowing IPCRuleSnapshot, _ first: inout Bool) throws {
        if let fieldValue = value.scratchpad {
            self.key("scratchpad", &first)
            try self.value(fieldValue)
        }
        self.key("specificity", &first)
        try self.value(value.specificity)
        if let fieldValue = value.titleRegex {
            self.key("titleRegex", &first)
            try self.value(fieldValue)
        }
        if let fieldValue = value.titleSubstring {
            self.key("titleSubstring", &first)
            try self.value(fieldValue)
        }
        self.key("validationMessages", &first)
        try self.value(value.validationMessages)
    }

    mutating func value(_ value: borrowing IPCRuleSnapshot) throws {
        begin(123)
        var first = true
        try fields0(value, &first)
        try fields1(value, &first)
        try fields2(value, &first)
        try fields3(value, &first)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCRuleSnapshot]) throws {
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

    mutating func value(_ value: borrowing IPCRuleLayoutSuppression) throws {
        begin(123)
        var first = true
        self.key("manualOverride", &first)
        try self.value(value.manualOverride)
        self.key("windowId", &first)
        try self.value(value.windowId)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCRuleLayoutSuppression]) throws {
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

    mutating func value(_ value: borrowing IPCRulesQueryResult) throws {
        begin(123)
        var first = true
        self.key("rules", &first)
        try self.value(value.rules)
        if let fieldValue = value.suppressedLayouts {
            self.key("suppressedLayouts", &first)
            try self.value(fieldValue)
        }
        end(125)
    }

    mutating func value(_ value: borrowing IPCRuleActionName) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCRuleActionOptionDescriptor) throws {
        begin(123)
        var first = true
        if let fieldValue = value.exclusiveGroup {
            self.key("exclusiveGroup", &first)
            try self.value(fieldValue)
        }
        self.key("flag", &first)
        try self.value(value.flag)
        self.key("summary", &first)
        try self.value(value.summary)
        if let fieldValue = value.valuePlaceholder {
            self.key("valuePlaceholder", &first)
            try self.value(fieldValue)
        }
        end(125)
    }

    mutating func value(_ value: borrowing [IPCRuleActionOptionDescriptor]) throws {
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

    mutating func value(_ value: borrowing IPCRuleActionDescriptor) throws {
        begin(123)
        var first = true
        self.key("arguments", &first)
        try self.value(value.arguments)
        self.key("name", &first)
        try self.value(value.name)
        self.key("options", &first)
        try self.value(value.options)
        self.key("path", &first)
        try self.value(value.path)
        self.key("summary", &first)
        try self.value(value.summary)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCRuleActionDescriptor]) throws {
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

    mutating func value(_ value: borrowing IPCRuleActionsQueryResult) throws {
        begin(123)
        var first = true
        self.key("ruleActions", &first)
        try self.value(value.ruleActions)
        end(125)
    }

    mutating func value(_ value: borrowing IPCQueryName) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCQuerySelectorName) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCQuerySelectorDescriptor) throws {
        begin(123)
        var first = true
        self.key("name", &first)
        try self.value(value.name)
        self.key("summary", &first)
        try self.value(value.summary)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCQuerySelectorDescriptor]) throws {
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

    mutating func value(_ value: borrowing IPCQueryDescriptor) throws {
        begin(123)
        var first = true
        self.key("fields", &first)
        try self.value(value.fields)
        self.key("name", &first)
        try self.value(value.name)
        self.key("selectors", &first)
        try self.value(value.selectors)
        self.key("summary", &first)
        try self.value(value.summary)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCQueryDescriptor]) throws {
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

    mutating func value(_ value: borrowing IPCQueriesQueryResult) throws {
        begin(123)
        var first = true
        self.key("queries", &first)
        try self.value(value.queries)
        end(125)
    }

    mutating func value(_ value: borrowing IPCCommandArgumentKind) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCCommandArgumentDescriptor) throws {
        begin(123)
        var first = true
        self.key("kind", &first)
        try self.value(value.kind)
        self.key("summary", &first)
        try self.value(value.summary)
        end(125)
    }

    mutating func value(_ value: borrowing [IPCCommandArgumentDescriptor]) throws {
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

    mutating func value(_ value: borrowing IPCAutomationLayoutCompatibility) throws {
        try self.value(value.rawValue)
    }

    mutating func value(_ value: borrowing IPCCommandName) throws {
        try self.value(value.rawValue)
    }
}

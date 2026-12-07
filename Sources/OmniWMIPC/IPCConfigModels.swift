// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

public enum IPCConfigActionName: String, Codable, CaseIterable, Equatable, Sendable {
    case status
    case validate
    case reload
}

public struct IPCConfigRequest: Codable, Equatable, Sendable {
    public let name: IPCConfigActionName
    public let file: String?

    public init(name: IPCConfigActionName, file: String? = nil) {
        self.name = name
        self.file = file
    }
}

public enum IPCConfigOutcome: String, Codable, Equatable, Sendable {
    case ok
    case migrated
    case recovered
    case rejected
    case blocked
    case unreadable
}

public struct IPCConfigUnknownKey: Codable, Equatable, Sendable {
    public let path: String
    public let suggestion: String?

    public init(path: String, suggestion: String? = nil) {
        self.path = path
        self.suggestion = suggestion
    }
}

public struct IPCConfigClampedValue: Codable, Equatable, Sendable {
    public let key: String
    public let value: String
    public let applied: String

    public init(key: String, value: String, applied: String) {
        self.key = key
        self.value = value
        self.applied = applied
    }
}

public struct IPCConfigIssue: Codable, Equatable, Sendable {
    public let id: String
    public let severity: String
    public let message: String

    public init(id: String, severity: String, message: String) {
        self.id = id
        self.severity = severity
        self.message = message
    }
}

public struct IPCConfigResult: Codable, Equatable, Sendable {
    public let action: IPCConfigActionName
    public let outcome: IPCConfigOutcome
    public let filePath: String
    public let schemaVersion: Int?
    public let reason: String?
    public let writesBlocked: Bool
    public let applied: Bool
    public let unknownKeys: [IPCConfigUnknownKey]
    public let clampedValues: [IPCConfigClampedValue]
    public let issues: [IPCConfigIssue]

    public init(
        action: IPCConfigActionName,
        outcome: IPCConfigOutcome,
        filePath: String,
        schemaVersion: Int? = nil,
        reason: String? = nil,
        writesBlocked: Bool = false,
        applied: Bool = false,
        unknownKeys: [IPCConfigUnknownKey] = [],
        clampedValues: [IPCConfigClampedValue] = [],
        issues: [IPCConfigIssue] = []
    ) {
        self.action = action
        self.outcome = outcome
        self.filePath = filePath
        self.schemaVersion = schemaVersion
        self.reason = reason
        self.writesBlocked = writesBlocked
        self.applied = applied
        self.unknownKeys = unknownKeys
        self.clampedValues = clampedValues
        self.issues = issues
    }
}

public struct IPCConfigActionDescriptor: Codable, Equatable, Sendable {
    public let path: String
    public let summary: String
    public let arguments: [String]

    public init(path: String, summary: String, arguments: [String]) {
        self.path = path
        self.summary = summary
        self.arguments = arguments
    }
}

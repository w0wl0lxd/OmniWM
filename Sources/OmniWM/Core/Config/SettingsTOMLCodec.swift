// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import TOML

enum SettingsTOMLCodec {
    static let currentSchemaVersion = 5

    static func encode(_ export: SettingsExport) throws -> Data {
        try encode(export, preservingUnknownKeysFrom: nil)
    }

    /// Hotkey ids that only this fork's builds know. Release 0.8.0 rejects a whole file that lists
    /// one ("hotkeys: <id> is not an action in this build.") and loads its defaults instead.
    static let forkOnlyHotkeyIDs: Set<String> = [
        "moveWindowToMonitor.next", "moveWindowToMonitor.previous", "undo", "redo"
    ]

    /// Leaves out each fork-only row that `HotkeyBindingRegistry.resolve` rebuilds unchanged when
    /// the row is missing, unless the previous file lists it. A missing row becomes `.unassigned`,
    /// and `undo` and `redo` get their default chord when no other row takes it. So the file
    /// stays readable by release 0.8.0 until someone changes one of these hotkeys.
    static func omittingRebuiltForkOnlyHotkeys(
        _ export: SettingsExport,
        listedIn previous: Data?
    ) -> SettingsExport {
        let listed = previous.map(hotkeyIDs(in:)) ?? []
        let rows = export.hotkeyBindings
        var result = export
        result.hotkeyBindings = rows.filter { row in
            guard forkOnlyHotkeyIDs.contains(row.id),
                  !listed.contains(row.id),
                  row.modeKey == nil,
                  let fallback = HotkeyBindingRegistry.defaultBinding(for: row.id)
            else { return true }
            guard HotkeyBindingRegistry.idsGivenTheirDefaultWhenMissing.contains(row.id) else {
                return row.binding != .unassigned
            }
            guard row.binding == fallback.binding else { return true }
            return rows.contains { $0.id != row.id && $0.binding.conflicts(with: row.binding) }
        }
        return result
    }

    private static func hotkeyIDs(in data: Data) -> Set<String> {
        guard let raw = try? TOMLDecoder().decode([String: TOMLNode].self, from: data),
              case let .array(rows)? = raw["hotkeys"]
        else { return [] }
        return Set(rows.compactMap { row in
            guard case let .table(table) = row, case let .string(id)? = table["id"] else { return nil }
            return id
        })
    }

    static func encode(_ export: SettingsExport, preservingUnknownKeysFrom previous: Data?) throws -> Data {
        let decoder = TOMLDecoder()
        guard let previous else {
            let canonicalData = try encodeCanonical(omittingRebuiltForkOnlyHotkeys(export, listedIn: nil))
            return try encodeFile(decoder.decode([String: TOMLNode].self, from: canonicalData))
        }
        let oldRawTree: [String: TOMLNode]
        let oldExport: SettingsExport
        do {
            oldRawTree = try decoder.decode([String: TOMLNode].self, from: previous)
            oldExport = try decode(previous)
        } catch let error as SettingsTOMLCodecError {
            if case .unsupportedSchemaVersion = error {
                throw error
            }
            throw SettingsTOMLCodecError.cannotSafelyPreservePreviousData
        } catch {
            throw SettingsTOMLCodecError.cannotSafelyPreservePreviousData
        }
        // The old schema tree lists every hotkey row, so each row of the previous file finds its
        // schema by id or index. The new file stays sparse, except for rows that carry unknown keys.
        let oldSchemaKnownTree = try decoder.decode(
            [String: TOMLNode].self,
            from: encodeCanonical(oldExport, persistingEveryHotkey: true)
        )
        let rowsWithUnknownKeys = hotkeyIDsWithUnknownKeys(raw: oldRawTree, known: oldSchemaKnownTree)
        let canonicalData = try encodeCanonical(
            omittingRebuiltForkOnlyHotkeys(export, listedIn: previous),
            keepingHotkeyIDs: rowsWithUnknownKeys
        )
        let newCanonicalTree = try decoder.decode([String: TOMLNode].self, from: canonicalData)

        let merged = try TOMLNode.mergeUnknownKeys(
            base: newCanonicalTree,
            oldRaw: oldRawTree,
            oldSchemaKnown: oldSchemaKnownTree
        )
        return try encodeFile(merged)
    }

    private static func hotkeyIDsWithUnknownKeys(
        raw: [String: TOMLNode],
        known: [String: TOMLNode]
    ) -> Set<String> {
        guard case let .array(rawRows)? = raw["hotkeys"], case let .array(knownRows)? = known["hotkeys"] else {
            return []
        }
        var ids: Set<String> = []
        for case let .table(rawRow) in rawRows {
            guard case let .string(id)? = rawRow["id"] else { continue }
            let knownRow = knownRows.lazy.compactMap { node -> [String: TOMLNode]? in
                guard case let .table(table) = node, table["id"] == .string(id) else { return nil }
                return table
            }.first
            guard let knownRow,
                  !TOMLNode.unknownKeyPaths(raw: rawRow, known: knownRow, prefix: "").isEmpty
            else { continue }
            ids.insert(id)
        }
        return ids
    }

    private static func encodeFile(_ tree: [String: TOMLNode]) throws -> Data {
        var output = tree
        for key in [
            "monitorBarOverrides", "monitorOrientationOverrides", "monitorNiriOverrides",
            "monitorDwindleOverrides", "monitorGapOverrides"
        ] where output[key] == .array([]) {
            output.removeValue(forKey: key)
        }

        let encoder = TOMLEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(output)
    }

    private static func encodeCanonical(
        _ export: SettingsExport,
        persistingEveryHotkey: Bool = false,
        keepingHotkeyIDs: Set<String> = []
    ) throws -> Data {
        let activeHyperKeyModifiers = HyperKeyModifiers(carbonMask: KeySymbolMapper.hyperModifiers) ?? .default
        KeySymbolMapper.setHyperKeyModifiers(export.hyperKeyModifiers)
        defer { KeySymbolMapper.setHyperKeyModifiers(activeHyperKeyModifiers) }

        let canonical = CanonicalTOMLConfig(
            export: export,
            persistingEveryHotkey: persistingEveryHotkey,
            keepingHotkeyIDs: keepingHotkeyIDs
        )
        let encoder = TOMLEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(canonical)
    }

    static func decode(_ data: Data) throws -> SettingsExport {
        try decodeForLoad(data).export
    }

    static func decodeForLoad(_ data: Data) throws -> SettingsTOMLDecodeResult {
        let activeHyperKeyModifiers = HyperKeyModifiers(carbonMask: KeySymbolMapper.hyperModifiers) ?? .default
        defer { KeySymbolMapper.setHyperKeyModifiers(activeHyperKeyModifiers) }

        let decoder = TOMLDecoder()
        var raw = try decoder.decode([String: TOMLNode].self, from: data)
        let version = try schemaVersion(in: raw)
        guard version <= currentSchemaVersion else {
            throw SettingsTOMLCodecError.unsupportedSchemaVersion(
                found: version,
                supported: currentSchemaVersion
            )
        }

        if version == currentSchemaVersion {
            let canonical = try decoder.decode(CanonicalTOMLConfig.self, from: data)
            return SettingsTOMLDecodeResult(export: canonical.toSettingsExport(), migration: nil, migratedData: nil)
        }

        let report = try SettingsTOMLMigration.migrate(&raw, from: version)
        let encoder = TOMLEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let migratedData = try encoder.encode(raw)
        let canonical = try decoder.decode(CanonicalTOMLConfig.self, from: migratedData)
        return SettingsTOMLDecodeResult(
            export: canonical.toSettingsExport(),
            migration: report,
            migratedData: migratedData
        )
    }

    static func unknownKeyPaths(in data: Data) -> [String] {
        unknownKeys(in: data, suggesting: false).map(\.path)
    }

    static func unknownKeys(in data: Data, suggesting: Bool = true) -> [UnknownTOMLKey] {
        guard !data.isEmpty else { return [] }
        do {
            let raw = try TOMLDecoder().decode([String: TOMLNode].self, from: data)
            return try unknownKeys(raw: raw, export: decode(data), suggesting: suggesting)
        } catch {
            return []
        }
    }

    // For a caller that already holds the parsed file and its decoded export.
    static func unknownKeys(
        raw: [String: TOMLNode],
        export: SettingsExport,
        suggesting: Bool = true
    ) throws -> [UnknownTOMLKey] {
        let known = try TOMLDecoder().decode([String: TOMLNode].self, from: encodeCanonical(export))
        return TOMLNode.unknownKeys(raw: raw, known: known, prefix: "", suggesting: suggesting)
            .sorted { $0.path < $1.path }
    }

    // The version the file declares, or nil when the file is not TOML or the key is malformed.
    // A file without the key reports 0, the legacy version.
    static func declaredSchemaVersion(in data: Data) -> Int? {
        guard let raw = try? TOMLDecoder().decode([String: TOMLNode].self, from: data) else { return nil }
        return try? schemaVersion(in: raw)
    }

    private static func schemaVersion(in raw: [String: TOMLNode]) throws -> Int {
        guard let node = raw["schemaVersion"] else { return 0 }
        guard case let .integer(rawVersion) = node,
              rawVersion >= 0,
              let version = Int(exactly: rawVersion)
        else {
            throw SettingsTOMLCodecError.invalidSchemaVersion
        }
        return version
    }
}

enum TOMLNode: Codable, Equatable, Sendable {
    case string(String)
    case integer(Int64)
    case float(Double)
    case boolean(Bool)
    case offsetDateTime(Date)
    case localDateTime(LocalDateTime)
    case localDate(LocalDate)
    case localTime(LocalTime)
    case array([TOMLNode])
    case table([String: TOMLNode])

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: DynamicCodingKey.self) {
            var table: [String: TOMLNode] = [:]
            for key in container.allKeys {
                table[key.stringValue] = try container.decode(TOMLNode.self, forKey: key)
            }
            self = .table(table)
            return
        }

        if var container = try? decoder.unkeyedContainer() {
            var array: [TOMLNode] = []
            while !container.isAtEnd {
                array.append(try container.decode(TOMLNode.self))
            }
            self = .array(array)
            return
        }

        try self.init(scalarFrom: decoder)
    }

    private init(scalarFrom decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .boolean(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .float(value)
        } else if let value = try? container.decode(LocalDateTime.self) {
            self = .localDateTime(value)
        } else if let value = try? container.decode(LocalDate.self) {
            self = .localDate(value)
        } else if let value = try? container.decode(LocalTime.self) {
            self = .localTime(value)
        } else if let value = try? container.decode(Date.self) {
            self = .offsetDateTime(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            throw DecodingError.typeMismatch(
                TOMLNode.self,
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Unsupported TOML node"
                )
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .string(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .integer(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .float(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .boolean(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .offsetDateTime(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .localDateTime(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .localDate(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .localTime(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .array(let values):
            var container = encoder.unkeyedContainer()
            for value in values {
                try container.encode(value)
            }
        case .table(let values):
            var container = encoder.container(keyedBy: DynamicCodingKey.self)
            for (key, value) in values {
                try container.encode(value, forKey: DynamicCodingKey(key))
            }
        }
    }
}

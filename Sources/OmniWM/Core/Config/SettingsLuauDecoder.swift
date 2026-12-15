// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct SettingsLuauDecoder: Decoder, SingleValueDecodingContainer {
    let value: SettingsLuauValue
    var defaults: SettingsLuauValue?
    var validatesSettings = true
    var codingPath: [any CodingKey] = []
    var reportUnknown: (([any CodingKey]) -> Void)?
    var userInfo: [CodingUserInfoKey: Any] = [:]

    private func mismatch(_ type: Any.Type, expected: String) -> DecodingError {
        .typeMismatch(type, .init(codingPath: codingPath, debugDescription: "Expected \(expected)."))
    }

    func container<Key: CodingKey>(keyedBy _: Key.Type) throws -> KeyedDecodingContainer<Key> {
        guard case let .record(fields) = value else { throw mismatch(
            [String: SettingsLuauValue].self,
            expected: "a table"
        ) }
        if let reportUnknown {
            for key in fields.keys.sorted() where Key(stringValue: key) == nil {
                reportUnknown(codingPath + [DynamicCodingKey(key)])
            }
        } else if validatesSettings, let unknown = fields.keys.lazy.filter({ Key(stringValue: $0) == nil }).min() {
            throw DecodingError.dataCorrupted(.init(
                codingPath: codingPath + [DynamicCodingKey(unknown)],
                debugDescription: "Unknown setting."
            ))
        }
        return KeyedDecodingContainer(Fields<Key>(decoder: self, fields: fields))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        switch value {
        case let .list(elements):
            return Elements(decoder: self, elements: validatesSettings ? SettingsListIdentity.sourceRows(
                path: codingPath.map(\.stringValue), rows: elements
            ) : elements)
        case .record(let fields) where fields.isEmpty: return Elements(decoder: self, elements: [])
        default: throw mismatch([SettingsLuauValue].self, expected: "a list")
        }
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        self
    }

    func decodeNil() -> Bool {
        false
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        do {
            return try T(from: self)
        } catch let DecodingError.dataCorrupted(context) where T.self is any RawRepresentable.Type {
            var message = "Unsupported choice \(value.literal())."
            if let choices = T.self as? any(RawRepresentable & CaseIterable).Type {
                message += " Expected one of \(Self.choiceNames(choices))."
            }
            throw DecodingError.dataCorrupted(.init(codingPath: context.codingPath, debugDescription: message))
        }
    }

    private static func choiceNames<Choice: RawRepresentable & CaseIterable>(_: Choice.Type) -> String {
        Choice.allCases.map { choice in
            if let text = choice.rawValue as? String { return SettingsLuauValue.quoted(text) }
            return String(describing: choice.rawValue)
        }.joined(separator: ", ")
    }

    func decode(_ type: Bool.Type) throws -> Bool {
        guard case let .boolean(decoded) = value else { throw mismatch(type, expected: "a boolean") }
        return decoded
    }

    func decode(_ type: String.Type) throws -> String {
        guard case let .string(decoded) = value else { throw mismatch(type, expected: "a string") }
        return decoded
    }

    func decode(_ type: Double.Type) throws -> Double {
        switch value {
        case let .integer(decoded): return Double(decoded)
        case let .number(decoded): return decoded
        default: throw mismatch(type, expected: "a number")
        }
    }

    func decode(_ type: Float.Type) throws -> Float {
        let number = try decode(Double.self)
        let result = Float(number)
        guard result.isFinite || !number.isFinite else { throw mismatch(type, expected: "a number in Float range") }
        return result
    }

    private func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        guard case let .integer(decoded) = value else { throw mismatch(type, expected: "an integer") }
        guard let result = T(exactly: decoded) else {
            throw mismatch(type, expected: "an integer from \(T.min) to \(T.max), got \(decoded)")
        }
        return result
    }

    func decode(_ type: Int.Type) throws -> Int {
        try integer(type)
    }

    func decode(_ type: Int8.Type) throws -> Int8 {
        try integer(type)
    }

    func decode(_ type: Int16.Type) throws -> Int16 {
        try integer(type)
    }

    func decode(_ type: Int32.Type) throws -> Int32 {
        try integer(type)
    }

    func decode(_ type: Int64.Type) throws -> Int64 {
        try integer(type)
    }

    func decode(_ type: UInt.Type) throws -> UInt {
        try integer(type)
    }

    func decode(_ type: UInt8.Type) throws -> UInt8 {
        try integer(type)
    }

    func decode(_ type: UInt16.Type) throws -> UInt16 {
        try integer(type)
    }

    func decode(_ type: UInt32.Type) throws -> UInt32 {
        try integer(type)
    }

    func decode(_ type: UInt64.Type) throws -> UInt64 {
        try integer(type)
    }

    private struct Fields<Key: CodingKey>: KeyedDecodingContainerProtocol {
        let decoder: SettingsLuauDecoder
        let fields: [String: SettingsLuauValue]
        var codingPath: [any CodingKey] {
            decoder.codingPath
        }

        var allKeys: [Key] {
            fields.keys.compactMap(Key.init(stringValue:))
        }

        private func child(_ key: Key) throws -> SettingsLuauDecoder {
            let fallback = decoder.defaults?[key.stringValue]
            guard let value = fields[key.stringValue] ?? fallback else {
                throw DecodingError.keyNotFound(
                    key,
                    .init(codingPath: codingPath, debugDescription: "Missing setting.")
                )
            }
            return SettingsLuauDecoder(
                value: value,
                defaults: fallback,
                validatesSettings: decoder.validatesSettings,
                codingPath: codingPath + [key],
                reportUnknown: decoder.reportUnknown,
                userInfo: decoder.userInfo
            )
        }

        func contains(_ key: Key) -> Bool {
            fields[key.stringValue] != nil || decoder.defaults?[key.stringValue] != nil
        }

        func decodeNil(forKey key: Key) throws -> Bool {
            _ = try child(key)
            return false
        }

        func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
            try child(key).decode(type)
        }

        func nestedContainer<NestedKey: CodingKey>(
            keyedBy type: NestedKey.Type,
            forKey key: Key
        ) throws -> KeyedDecodingContainer<NestedKey> {
            try child(key).container(keyedBy: type)
        }

        func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
            try child(key)
                .unkeyedContainer()
        }

        func superDecoder() throws -> any Decoder {
            decoder
        }

        func superDecoder(forKey key: Key) throws -> any Decoder {
            try child(key)
        }
    }

    private struct Elements: UnkeyedDecodingContainer {
        let decoder: SettingsLuauDecoder
        let elements: [SettingsLuauValue]
        var currentIndex = 0
        var codingPath: [any CodingKey] {
            decoder.codingPath
        }

        var count: Int? {
            elements.count
        }

        var isAtEnd: Bool {
            currentIndex >= elements.count
        }

        private func element() throws -> SettingsLuauDecoder {
            let path = codingPath + [DynamicCodingKey(intValue: currentIndex)!]
            guard !isAtEnd else {
                throw DecodingError.valueNotFound(SettingsLuauValue.self, .init(
                    codingPath: path, debugDescription: "End of list."
                ))
            }
            return SettingsLuauDecoder(
                value: elements[currentIndex], validatesSettings: decoder.validatesSettings,
                codingPath: path,
                reportUnknown: decoder.reportUnknown,
                userInfo: decoder.userInfo
            )
        }

        private mutating func consume<T>(_ read: (SettingsLuauDecoder) throws -> T) throws -> T {
            let result = try read(element())
            currentIndex += 1
            return result
        }

        mutating func decodeNil() throws -> Bool {
            _ = try element()
            return false
        }

        mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
            try consume { try $0.decode(type) }
        }

        mutating func nestedContainer<Key: CodingKey>(
            keyedBy type: Key
                .Type
        ) throws -> KeyedDecodingContainer<Key> {
            try consume { try $0.container(keyedBy: type) }
        }

        mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
            try consume { try $0.unkeyedContainer() }
        }

        mutating func superDecoder() throws -> any Decoder {
            try consume { $0 }
        }
    }
}

struct DynamicCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init(_ stringValue: String) {
        self.stringValue = stringValue
        intValue = nil
    }

    init?(stringValue: String) {
        self.stringValue = stringValue
        intValue = nil
    }

    init?(intValue: Int) {
        stringValue = String(intValue)
        self.intValue = intValue
    }
}

// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension ClipboardHistoryPasteboard {
    private static let maxHTMLTextBytes = 16 * 1024 * 1024
    private static let unicodeWhitespace = CharacterSet.whitespacesAndNewlines

    private static let blockBreakHTMLTags: Set<String> = [
        "address", "article", "aside", "blockquote", "br", "dd", "div", "dl", "dt",
        "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4",
        "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "p", "pre", "section",
        "table", "tr", "ul"
    ]

    private static let skippedHTMLTags: Set<String> = [
        "noscript", "script", "style", "template", "title"
    ]

    private static let namedHTMLEntities: [String: String] = [
        "amp": "&",
        "apos": "'",
        "copy": "\u{00A9}",
        "gt": ">",
        "hellip": "\u{2026}",
        "laquo": "\u{00AB}",
        "ldquo": "\u{201C}",
        "lsquo": "\u{2018}",
        "lt": "<",
        "mdash": "\u{2014}",
        "nbsp": " ",
        "ndash": "\u{2013}",
        "quot": "\"",
        "raquo": "\u{00BB}",
        "rdquo": "\u{201D}",
        "reg": "\u{00AE}",
        "rsquo": "\u{2019}",
        "trade": "\u{2122}"
    ]

    private struct HTMLTextBuffer {
        var text = String()

        init(capacity: Int) {
            text.reserveCapacity(min(capacity, 4096))
        }

        mutating func appendBreak() {
            if !text.isEmpty, text.last != "\n" {
                text.append("\n")
            }
        }

        mutating func appendSpace() {
            if let last = text.last, last != " ", last != "\n", last != "\t" {
                text.append(" ")
            }
        }

        mutating func append(_ string: String) {
            if string == " " {
                appendSpace()
            } else {
                text.append(string)
            }
        }

        mutating func append(_ scalar: UnicodeScalar) {
            text.unicodeScalars.append(scalar)
        }

        func finalized() -> String? {
            let trimmed = text
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    private struct ParsedHTMLTag {
        let name: String
        let isClosing: Bool
        let isSelfClosing: Bool
        let nextIndex: Int
    }

    static func plainTextFromHTML(_ data: Data) -> String? {
        guard !data.isEmpty, data.count <= maxHTMLTextBytes else { return nil }
        guard let html = decodeHTMLString(data), !html.isEmpty else { return nil }
        return stripHTMLToPlainText(html)
    }

    private static func decodeHTMLString(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        if let utf16Encoding = bomLessUTF16Encoding(data),
           let decoded = String(data: data, encoding: utf16Encoding)
        {
            return decoded
        }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1)
    }

    private static func bomLessUTF16Encoding(_ data: Data) -> String.Encoding? {
        guard data.count >= 2, data.count.isMultiple(of: 2) else { return nil }
        return data.withUnsafeBytes { rawBuffer -> String.Encoding? in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let samplePairs = min(bytes.count / 2, 64)
            var evenZeros = 0
            var oddZeros = 0
            for pair in 0 ..< samplePairs {
                if bytes[pair * 2] == 0 { evenZeros += 1 }
                if bytes[pair * 2 + 1] == 0 { oddZeros += 1 }
            }
            if oddZeros > 0, evenZeros == 0 { return .utf16LittleEndian }
            if evenZeros > 0, oddZeros == 0 { return .utf16BigEndian }
            return nil
        }
    }

    private static func stripHTMLToPlainText(_ html: String) -> String? {
        let scalars = Array(html.unicodeScalars)
        let count = scalars.count
        var index = 0
        var skippedTag: String?
        var output = HTMLTextBuffer(capacity: count)

        while index < count {
            let scalar = scalars[index]
            if scalar == "<" {
                index = consumeAngleBracket(
                    scalars,
                    at: index,
                    skippedTag: &skippedTag,
                    output: &output
                )
            } else if skippedTag != nil {
                index += 1
            } else if scalar == "&", let decoded = decodeHTMLEntity(scalars, startingAt: index) {
                output.append(decoded.text)
                index = decoded.nextIndex
            } else {
                if isHTMLWhitespace(scalar) {
                    output.appendSpace()
                } else {
                    output.append(scalar)
                }
                index += 1
            }
        }
        return output.finalized()
    }

    private static func consumeAngleBracket(
        _ scalars: [UnicodeScalar],
        at index: Int,
        skippedTag: inout String?,
        output: inout HTMLTextBuffer
    ) -> Int {
        if let activeSkip = skippedTag {
            if let closeEnd = matchClosingTag(scalars, startingAt: index, tagName: activeSkip) {
                skippedTag = nil
                return closeEnd
            }
            return index + 1
        }
        if let commentEnd = consumeHTMLComment(scalars, startingAt: index) {
            return commentEnd
        }
        guard let tag = parseHTMLTag(scalars, startingAt: index) else {
            output.append(scalars[index])
            return index + 1
        }
        if !tag.isClosing, !tag.isSelfClosing, skippedHTMLTags.contains(tag.name) {
            skippedTag = tag.name
        } else if blockBreakHTMLTags.contains(tag.name) {
            output.appendBreak()
        } else if tag.name == "td" || tag.name == "th" {
            output.appendSpace()
        }
        return tag.nextIndex
    }

    private static func consumeHTMLComment(
        _ scalars: [UnicodeScalar],
        startingAt start: Int
    ) -> Int? {
        let count = scalars.count
        guard start + 3 < count,
              scalars[start + 1] == "!",
              scalars[start + 2] == "-",
              scalars[start + 3] == "-"
        else {
            return nil
        }
        var cursor = start + 4
        while cursor + 2 < count {
            if scalars[cursor] == "-", scalars[cursor + 1] == "-", scalars[cursor + 2] == ">" {
                return cursor + 3
            }
            cursor += 1
        }
        return count
    }

    private static func parseHTMLTag(
        _ scalars: [UnicodeScalar],
        startingAt start: Int
    ) -> ParsedHTMLTag? {
        guard let tagEnd = findTagClosingBracket(scalars, after: start) else {
            return nil
        }
        var cursor = skipWhitespace(scalars, from: start + 1, limit: tagEnd)
        let isClosing = cursor < tagEnd && scalars[cursor] == "/"
        if isClosing { cursor += 1 }
        let nameEnd = scanASCIIAlphaNumeric(scalars, from: cursor, limit: tagEnd)
        let name = String(String.UnicodeScalarView(scalars[cursor ..< nameEnd])).lowercased()
        let isSelfClosing = tagEnd > start + 1 && scalars[tagEnd - 1] == "/"
        return ParsedHTMLTag(
            name: name,
            isClosing: isClosing,
            isSelfClosing: isSelfClosing,
            nextIndex: tagEnd + 1
        )
    }

    private static func findTagClosingBracket(
        _ scalars: [UnicodeScalar],
        after start: Int
    ) -> Int? {
        let count = scalars.count
        var scan = start + 1
        var quote: UnicodeScalar?
        while scan < count {
            let current = scalars[scan]
            if let activeQuote = quote {
                if current == activeQuote { quote = nil }
            } else if current == "\"" || current == "'" {
                quote = current
            } else if current == ">" {
                return scan
            }
            scan += 1
        }
        return nil
    }

    private static func matchClosingTag(
        _ scalars: [UnicodeScalar],
        startingAt start: Int,
        tagName: String
    ) -> Int? {
        let count = scalars.count
        var cursor = skipWhitespace(scalars, from: start + 1, limit: count)
        guard cursor < count, scalars[cursor] == "/" else { return nil }
        cursor = skipWhitespace(scalars, from: cursor + 1, limit: count)
        let nameEnd = scanASCIIAlphaNumeric(scalars, from: cursor, limit: count)
        let found = String(String.UnicodeScalarView(scalars[cursor ..< nameEnd])).lowercased()
        guard found == tagName else { return nil }
        cursor = nameEnd
        while cursor < count, scalars[cursor] != ">" {
            cursor += 1
        }
        return cursor < count ? cursor + 1 : nil
    }

    private static func skipWhitespace(
        _ scalars: [UnicodeScalar],
        from start: Int,
        limit: Int
    ) -> Int {
        var cursor = start
        while cursor < limit, isHTMLWhitespace(scalars[cursor]) {
            cursor += 1
        }
        return cursor
    }

    private static func scanASCIIAlphaNumeric(
        _ scalars: [UnicodeScalar],
        from start: Int,
        limit: Int
    ) -> Int {
        var cursor = start
        while cursor < limit, isASCIIAlphaNumeric(scalars[cursor]) {
            cursor += 1
        }
        return cursor
    }

    private static func isASCIIAlphaNumeric(_ scalar: UnicodeScalar) -> Bool {
        let value = scalar.value
        return (value >= 0x30 && value <= 0x39)
            || (value >= 0x41 && value <= 0x5A)
            || (value >= 0x61 && value <= 0x7A)
    }

    private static func isHTMLWhitespace(_ scalar: UnicodeScalar) -> Bool {
        let value = scalar.value
        if value <= 0x7F {
            return value == 0x20 || value == 0x0A || value == 0x09 || value == 0x0D || value == 0x0C
        }
        return unicodeWhitespace.contains(scalar)
    }

    private static func decodeHTMLEntity(
        _ scalars: [UnicodeScalar],
        startingAt start: Int
    ) -> (text: String, nextIndex: Int)? {
        let limit = min(scalars.count, start + 16)
        var end = start + 1
        while end < limit, scalars[end] != ";", scalars[end] != "&", scalars[end] != "<" {
            end += 1
        }
        guard end < limit, scalars[end] == ";", end > start + 1 else { return nil }
        let token = String(String.UnicodeScalarView(scalars[(start + 1) ..< end]))
        if token.hasPrefix("#") {
            guard let decoded = decodeNumericHTMLEntity(token.dropFirst()) else { return nil }
            return (decoded, end + 1)
        }
        guard let mapped = namedHTMLEntities[token.lowercased()] else { return nil }
        return (mapped, end + 1)
    }

    private static func decodeNumericHTMLEntity(_ numeric: Substring) -> String? {
        let codePoint: UInt32? = if numeric.hasPrefix("x") || numeric.hasPrefix("X") {
            UInt32(numeric.dropFirst(), radix: 16)
        } else {
            UInt32(numeric, radix: 10)
        }
        guard let codePoint else { return nil }
        if codePoint == 0 { return "" }
        guard let scalar = UnicodeScalar(codePoint) else { return nil }
        return codePoint == 0xA0 ? " " : String(scalar)
    }
}

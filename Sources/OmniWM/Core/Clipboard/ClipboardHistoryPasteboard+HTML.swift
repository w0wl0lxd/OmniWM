// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension ClipboardHistoryPasteboard {
    private static let maxHTMLTextBytes = 16 * 1024 * 1024
    private static let maxHTMLEntityLength = 34
    private static let unicodeWhitespace = CharacterSet.whitespacesAndNewlines

    private static let blockBreakHTMLTags: Set<String> = [
        "address", "article", "aside", "blockquote", "br", "dd", "div", "dl", "dt",
        "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4",
        "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "p", "pre", "section",
        "table", "textarea", "tr", "ul"
    ]

    private static let preformattedHTMLTags: Set<String> = [
        "pre", "textarea"
    ]

    private static let skippedHTMLTags: Set<String> = [
        "noscript", "script", "style", "template", "title"
    ]

    private struct HTMLTextBuffer {
        private var lines: [String] = []
        private var currentLine = String()
        private var currentLinePreservesWhitespace = false

        init(capacity: Int) {
            currentLine.reserveCapacity(min(capacity, 256))
        }

        mutating func appendBreak() {
            flushCurrentLine(keepIfEmpty: false)
        }

        mutating func appendPreformattedNewline() {
            lines.append(currentLine)
            currentLine.removeAll(keepingCapacity: true)
            currentLinePreservesWhitespace = true
        }

        mutating func appendSpace() {
            if let last = currentLine.last, last != " ", last != "\t" {
                currentLine.append(" ")
            }
        }

        mutating func append(_ string: String, preserveWhitespace: Bool) {
            if preserveWhitespace {
                currentLinePreservesWhitespace = true
                for scalar in string.unicodeScalars {
                    appendPreformattedScalar(scalar)
                }
            } else if string == " " {
                appendSpace()
            } else {
                currentLine.append(string)
            }
        }

        mutating func append(_ scalar: UnicodeScalar, preserveWhitespace: Bool) {
            if preserveWhitespace {
                currentLinePreservesWhitespace = true
                appendPreformattedScalar(scalar)
            } else if ClipboardHistoryPasteboard.isHTMLWhitespace(scalar) {
                appendSpace()
            } else {
                currentLine.unicodeScalars.append(scalar)
            }
        }

        mutating func finalized() -> String? {
            flushCurrentLine(keepIfEmpty: false)
            let joined = lines.joined(separator: "\n")
            let hasVisibleText = joined.unicodeScalars.contains {
                !ClipboardHistoryPasteboard.isHTMLWhitespace($0)
            }
            return hasVisibleText ? joined : nil
        }

        private mutating func appendPreformattedScalar(_ scalar: UnicodeScalar) {
            if scalar == "\n" {
                appendPreformattedNewline()
            } else if scalar != "\r" {
                currentLine.unicodeScalars.append(scalar)
            }
        }

        private mutating func flushCurrentLine(keepIfEmpty: Bool) {
            if currentLinePreservesWhitespace {
                if !currentLine.isEmpty || keepIfEmpty {
                    lines.append(currentLine)
                }
            } else {
                let trimmed = currentLine.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    lines.append(trimmed)
                }
            }
            currentLine.removeAll(keepingCapacity: true)
            currentLinePreservesWhitespace = false
        }
    }

    private struct ParsedHTMLTag {
        let name: String
        let isClosing: Bool
        let isSelfClosing: Bool
        let nextIndex: Int
    }

    private struct HTMLScanState {
        let lastGreaterThanIndex: Int
        var skippedTag: String?
        var preformattedDepth = 0
        var ignoreNextPreLeadingNewline = false
        var failedTagStates: [UInt8] = []

        init(scalars: [UnicodeScalar]) {
            lastGreaterThanIndex = scalars.lastIndex(of: ">") ?? -1
        }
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
        var state = HTMLScanState(scalars: scalars)
        var output = HTMLTextBuffer(capacity: count)

        while index < count {
            let scalar = scalars[index]
            if scalar == "<" {
                state.ignoreNextPreLeadingNewline = false
                index = consumeAngleBracket(scalars, at: index, state: &state, output: &output)
            } else if state.skippedTag != nil {
                index += 1
            } else if state.ignoreNextPreLeadingNewline {
                state.ignoreNextPreLeadingNewline = false
                index = skipPreLeadingNewline(scalars, at: index, output: &output, state: &state)
            } else if scalar == "&", let decoded = decodeHTMLEntity(scalars, startingAt: index) {
                output.append(decoded.text, preserveWhitespace: state.preformattedDepth > 0)
                index = decoded.nextIndex
            } else {
                index = appendRegularScalar(scalars, at: index, state: &state, output: &output)
            }
        }
        return output.finalized()
    }

    private static func skipPreLeadingNewline(
        _ scalars: [UnicodeScalar],
        at index: Int,
        output: inout HTMLTextBuffer,
        state: inout HTMLScanState
    ) -> Int {
        if scalars[index] == "\r" {
            let next = index + 1
            return next < scalars.count && scalars[next] == "\n" ? next + 1 : next
        }
        if scalars[index] == "\n" {
            return index + 1
        }
        return appendRegularScalar(scalars, at: index, state: &state, output: &output)
    }

    private static func appendRegularScalar(
        _ scalars: [UnicodeScalar],
        at index: Int,
        state: inout HTMLScanState,
        output: inout HTMLTextBuffer
    ) -> Int {
        let scalar = scalars[index]
        let preserveWhitespace = state.preformattedDepth > 0
        if preserveWhitespace, scalar == "\r" {
            output.appendPreformattedNewline()
            let next = index + 1
            return next < scalars.count && scalars[next] == "\n" ? next + 1 : next
        }
        output.append(scalar, preserveWhitespace: preserveWhitespace)
        return index + 1
    }

    private static func consumeAngleBracket(
        _ scalars: [UnicodeScalar],
        at index: Int,
        state: inout HTMLScanState,
        output: inout HTMLTextBuffer
    ) -> Int {
        if let activeSkip = state.skippedTag {
            if let closeEnd = matchClosingTag(
                scalars,
                startingAt: index,
                tagName: activeSkip,
                lastGreaterThanIndex: state.lastGreaterThanIndex
            ) {
                state.skippedTag = nil
                return closeEnd
            }
            return index + 1
        }
        if let commentEnd = consumeHTMLComment(scalars, startingAt: index) {
            return commentEnd
        }
        guard opensHTMLMarkup(scalars, at: index),
              let tag = parseHTMLTag(scalars, startingAt: index, state: &state)
        else {
            output.append(scalars[index], preserveWhitespace: state.preformattedDepth > 0)
            return index + 1
        }
        applyParsedTag(tag, state: &state, output: &output)
        return tag.nextIndex
    }

    private static func applyParsedTag(
        _ tag: ParsedHTMLTag,
        state: inout HTMLScanState,
        output: inout HTMLTextBuffer
    ) {
        if !tag.isClosing, !tag.isSelfClosing, skippedHTMLTags.contains(tag.name) {
            state.skippedTag = tag.name
            return
        }
        if preformattedHTMLTags.contains(tag.name), !tag.isSelfClosing {
            if tag.isClosing {
                output.appendBreak()
                state.preformattedDepth = max(0, state.preformattedDepth - 1)
            } else {
                output.appendBreak()
                state.preformattedDepth += 1
                state.ignoreNextPreLeadingNewline = true
            }
            return
        }
        if tag.name == "br", state.preformattedDepth > 0 {
            output.appendPreformattedNewline()
        } else if blockBreakHTMLTags.contains(tag.name) {
            output.appendBreak()
        } else if tag.name == "td" || tag.name == "th" {
            output.append(" ", preserveWhitespace: state.preformattedDepth > 0)
        }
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

    private static func opensHTMLMarkup(_ scalars: [UnicodeScalar], at index: Int) -> Bool {
        guard index + 1 < scalars.count else { return false }
        switch scalars[index + 1] {
        case "a" ... "z",
             "A" ... "Z",
             "/",
             "!",
             "?":
            return true
        default:
            return false
        }
    }

    private static func parseHTMLTag(
        _ scalars: [UnicodeScalar],
        startingAt start: Int,
        state: inout HTMLScanState
    ) -> ParsedHTMLTag? {
        guard let tagEnd = findTagClosingBracket(scalars, after: start, state: &state) else {
            return nil
        }
        var cursor = start + 1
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
        after start: Int,
        state: inout HTMLScanState
    ) -> Int? {
        guard start < state.lastGreaterThanIndex else { return nil }
        let count = scalars.count
        let limit = state.lastGreaterThanIndex + 1
        var scan = start + 1
        var quote: UnicodeScalar?
        var failedAt: Int?

        while scan < limit {
            let bit = quoteStateBit(quote)
            if !state.failedTagStates.isEmpty, (state.failedTagStates[scan] & bit) != 0 {
                failedAt = scan
                break
            }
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

        markFailedTagScan(scalars, from: start + 1, stopAt: failedAt ?? limit, count: count, state: &state)
        return nil
    }

    private static func markFailedTagScan(
        _ scalars: [UnicodeScalar],
        from start: Int,
        stopAt limit: Int,
        count: Int,
        state: inout HTMLScanState
    ) {
        if state.failedTagStates.isEmpty {
            state.failedTagStates = [UInt8](repeating: 0, count: count)
        }
        var scan = start
        var quote: UnicodeScalar?
        while scan < limit {
            state.failedTagStates[scan] |= quoteStateBit(quote)
            let current = scalars[scan]
            if let activeQuote = quote {
                if current == activeQuote { quote = nil }
            } else if current == "\"" || current == "'" {
                quote = current
            }
            scan += 1
        }
    }

    private static func quoteStateBit(_ quote: UnicodeScalar?) -> UInt8 {
        switch quote {
        case nil: 1
        case "\"": 2
        default: 4
        }
    }

    private static func matchClosingTag(
        _ scalars: [UnicodeScalar],
        startingAt start: Int,
        tagName: String,
        lastGreaterThanIndex: Int
    ) -> Int? {
        guard start < lastGreaterThanIndex else { return nil }
        let limit = lastGreaterThanIndex + 1
        var cursor = skipWhitespace(scalars, from: start + 1, limit: limit)
        guard cursor < limit, scalars[cursor] == "/" else { return nil }
        cursor = skipWhitespace(scalars, from: cursor + 1, limit: limit)
        let nameEnd = scanASCIIAlphaNumeric(scalars, from: cursor, limit: limit)
        let found = String(String.UnicodeScalarView(scalars[cursor ..< nameEnd])).lowercased()
        guard found == tagName else { return nil }
        cursor = nameEnd
        while cursor < limit, scalars[cursor] != ">" {
            cursor += 1
        }
        return cursor < limit ? cursor + 1 : nil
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
        let limit = min(scalars.count, start + maxHTMLEntityLength)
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
        guard let mapped = HTMLNamedEntities.table[token] ?? HTMLNamedEntities.table[token.lowercased()] else {
            return nil
        }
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

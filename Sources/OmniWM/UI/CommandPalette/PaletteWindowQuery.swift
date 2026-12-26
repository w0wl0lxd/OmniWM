// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct PaletteWindowQuery {
    private enum Filter {
        case app(String)
        case workspace(String)
        case title(String)
        case mark(String)
        case hidden
        case marked
        case unmarked

        init?(_ token: String) {
            guard let colon = token.firstIndex(of: ":") else { return nil }
            let value = String(token[token.index(after: colon)...])
            guard !value.isEmpty else { return nil }
            switch token[..<colon] {
            case "app": self = .app(value)
            case "ws",
                 "workspace": self = .workspace(value)
            case "title": self = .title(value)
            case "mark": self = .mark(value)
            case "is":
                switch value {
                case "hidden": self = .hidden
                case "marked": self = .marked
                case "unmarked": self = .unmarked
                default: return nil
                }
            default: return nil
            }
        }

        func matches(_ item: CommandPaletteWindowItem) -> Bool {
            switch self {
            case let .app(value): item.appName.localizedCaseInsensitiveContains(value)
            case let .title(value): item.title.localizedCaseInsensitiveContains(value)
            case let .workspace(value): item.workspaceNames.contains {
                    $0.caseInsensitiveCompare(value) == .orderedSame
                }
            case let .mark(value): item.markNames.contains { $0.localizedCaseInsensitiveContains(value) }
            case .hidden: item.isAppHidden
            case .marked: !item.markNames.isEmpty
            case .unmarked: item.markNames.isEmpty
            }
        }
    }

    private var filters: [Filter] = []
    let text: String
    private let words: [String]

    var hasFilters: Bool {
        !filters.isEmpty
    }

    init(_ input: String) {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var terms: [String] = []
        var rest = query[...]
        while !rest.isEmpty {
            let end = rest.firstIndex(where: \.isWhitespace) ?? rest.endIndex
            let token: String
            // Only group quoted filter values. Leave URLs and ordinary titles intact.
            if let opener = rest[..<end].range(of: ":\""),
               ["app", "ws", "workspace", "title", "mark"].contains(rest[..<opener.lowerBound])
            {
                let value = rest[opener.upperBound...]
                let close = value.firstIndex(of: "\"") ?? value.endIndex
                token = String(rest[...opener.lowerBound]) + value[..<close]
                rest = value[close...].dropFirst()
            } else {
                token = String(rest[..<end])
                rest = rest[end...]
            }
            rest = rest.drop(while: \.isWhitespace)
            if let filter = Filter(token) {
                filters.append(filter)
            } else {
                terms.append(token)
            }
        }
        words = terms
        text = filters.isEmpty ? query : terms.joined(separator: " ")
    }

    func matchesWords(in item: CommandPaletteWindowItem) -> Bool {
        guard words.count > 1 else { return false }
        return words.allSatisfy { word in
            // A relaxed match for "Window 7" must not bring back "Window 197".
            let numeric = word.allSatisfy(\.isNumber)
            func containsWord(_ field: String) -> Bool {
                if numeric {
                    return field.split(whereSeparator: { !$0.isNumber }).contains(Substring(word))
                }
                return field.localizedCaseInsensitiveContains(word)
            }
            return containsWord(item.title) || containsWord(item.appName)
                || item.workspaceNames.contains(where: containsWord)
                || item.markNames.contains(where: containsWord) || (item.isAppHidden && "hidden".contains(word))
        }
    }

    func matches(_ item: CommandPaletteWindowItem) -> Bool {
        filters.allSatisfy { $0.matches(item) }
    }
}

// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation

enum SettingsFileObservationDirectories {
    static let defaultExcludedRoot = URL(fileURLWithPath: "/nix/store", isDirectory: true)

    enum LinkKind: Hashable, Sendable {
        case unavailable(Int32)
        case directory
        case link(String?)
        case other
    }

    struct LinkEntry: Hashable, Sendable {
        let url: URL
        let kind: LinkKind

        init(named component: String, in directory: URL) {
            let child = directory.appendingPathComponent(component, isDirectory: false)
            kind = Self.lookup(child)
            if case .directory = kind {
                url = directory.appendingPathComponent(component, isDirectory: true)
            } else {
                url = child
            }
        }

        private static func lookup(_ url: URL) -> LinkKind {
            url.withUnsafeFileSystemRepresentation { path in
                guard let path else { return .unavailable(EINVAL) }
                var status = stat()
                guard Darwin.lstat(path, &status) == 0 else { return .unavailable(errno) }
                switch status.st_mode & S_IFMT {
                case S_IFDIR: return .directory
                case S_IFLNK: return .link(try? FileManager.default.destinationOfSymbolicLink(atPath: url.path))
                default: return .other
                }
            }
        }

        var isCurrent: Bool {
            Self.lookup(url) == kind
        }
    }

    static func canonicalPath(for url: URL) -> String {
        var ancestor = url.standardizedFileURL
        var missing: [String] = []
        while true {
            if let resolved = try? SettingsFileAccess.canonicalURL(for: ancestor) {
                return missing.reversed().reduce(resolved) { $0.appendingPathComponent($1) }.path
            }
            let parent = ancestor.deletingLastPathComponent()
            if parent == ancestor {
                return url.standardizedFileURL.path
            }
            missing.append(ancestor.lastPathComponent)
            ancestor = parent
        }
    }

    static func isExcludedPath(_ path: String, excludedRoot: URL = defaultExcludedRoot) -> Bool {
        SettingsDirectoryWalk(excludedRoot: excludedRoot).isExcluded(path: path)
    }

    static func isExcluded(_ url: URL, excludedRoot: URL = defaultExcludedRoot) -> Bool {
        isExcludedPath(canonicalPath(for: url), excludedRoot: excludedRoot)
    }

    static func isSymbolicLink(_ url: URL) -> Bool {
        var status = stat()
        let result = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.lstat($0, &status) } ?? -1
        }
        return result == 0 && (status.st_mode & S_IFMT) == S_IFLNK
    }

    static func isExcludedLocation(_ url: URL, excludedRoot: URL = defaultExcludedRoot) -> Bool {
        if isSymbolicLink(url) {
            return isExcluded(url.deletingLastPathComponent(), excludedRoot: excludedRoot)
        }
        return isExcluded(url, excludedRoot: excludedRoot)
    }

    static func paths(for fileURL: URL, excludedRoot: URL = defaultExcludedRoot) -> Set<URL> {
        var walk = SettingsDirectoryWalk(excludedRoot: excludedRoot)
        return walk.directories(for: fileURL, linksOnly: false)
    }

    static func linkParents(
        for fileURLs: some Sequence<URL>,
        excludedRoot: URL = defaultExcludedRoot
    ) -> Set<URL> {
        Set(linkEntries(for: fileURLs, excludedRoot: excludedRoot).compactMap { parent, entries in
            entries.contains { $0.kind != .other } ? parent : nil
        })
    }

    static func linkEntries(
        for fileURLs: some Sequence<URL>,
        excludedRoot: URL = defaultExcludedRoot
    ) -> [URL: Set<LinkEntry>] {
        var walk = SettingsDirectoryWalk(excludedRoot: excludedRoot)
        for fileURL in fileURLs {
            _ = walk.directories(for: fileURL, linksOnly: true)
        }
        return walk.linkEntries
    }
}

struct SettingsDirectoryWalk {
    private typealias Entry = SettingsFileObservationDirectories.LinkEntry

    private struct EntryKey: Hashable {
        let directory: URL
        let component: String
    }

    private let excludedRootPath: String
    private let excludedPrefix: String
    private var entries: [EntryKey: Entry] = [:]
    private(set) var linkEntries: [URL: Set<SettingsFileObservationDirectories.LinkEntry>] = [:]

    init(excludedRoot: URL) {
        let path = SettingsFileObservationDirectories.canonicalPath(for: excludedRoot)
        excludedRootPath = path
        excludedPrefix = path == "/" ? "/" : path + "/"
    }

    func isExcluded(path: String) -> Bool {
        path == excludedRootPath || path.hasPrefix(excludedPrefix)
    }

    private func insertIfAllowed(_ directory: URL, into directories: inout Set<URL>) {
        if !isExcluded(path: directory.path) {
            directories.insert(directory)
        }
    }

    private mutating func recordLink(_ entry: Entry, in directory: URL) {
        if !isExcluded(path: directory.path) {
            linkEntries[directory, default: []].insert(entry)
        }
    }

    mutating func directories(for fileURL: URL, linksOnly: Bool) -> Set<URL> {
        var directory = URL(fileURLWithPath: "/", isDirectory: true)
        var directories: Set<URL> = []
        if !linksOnly { insertIfAllowed(directory, into: &directories) }
        var components = fileURL.pathComponents.reversed().map { $0 }
        var followedLinks = 0

        while let component = components.popLast() {
            switch component {
            case "/",
                 ".":
                continue
            case "..":
                directory.deleteLastPathComponent()
                continue
            default:
                break
            }

            let entry = entry(named: component, in: directory)
            switch entry.kind {
            case .unavailable:
                if linksOnly { recordLink(entry, in: directory) }
                return directories
            case let .link(target):
                if linksOnly { recordLink(entry, in: directory) }
                guard followedLinks < MAXSYMLINKS, let target else { return directories }
                followedLinks += 1
                if target.hasPrefix("/") {
                    directory = URL(fileURLWithPath: "/", isDirectory: true)
                }
                components.append(contentsOf: (target as NSString).pathComponents.reversed())
            case .directory:
                directory = entry.url
                if !linksOnly { insertIfAllowed(directory, into: &directories) }
            case .other:
                if linksOnly, !components.isEmpty { recordLink(entry, in: directory) }
                return directories
            }
        }

        return directories
    }

    private mutating func entry(named component: String, in directory: URL) -> Entry {
        let key = EntryKey(directory: directory, component: component)
        if let entry = entries[key] { return entry }
        let entry = Entry(named: component, in: directory)
        entries[key] = entry
        return entry
    }
}

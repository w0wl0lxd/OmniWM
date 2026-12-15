// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation

enum SettingsFileObservationDirectories {
    static let defaultExcludedRoot = URL(fileURLWithPath: "/nix/store", isDirectory: true)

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
        var walk = SettingsDirectoryWalk(excludedRoot: excludedRoot)
        var parents: Set<URL> = []
        for fileURL in fileURLs {
            parents.formUnion(walk.directories(for: fileURL, linksOnly: true))
        }
        return parents
    }
}

struct SettingsDirectoryWalk {
    private enum Entry {
        case missing
        case directory(URL)
        case link(target: String?)
        case other
    }

    private struct EntryKey: Hashable {
        let directory: URL
        let component: String
    }

    private let excludedRootPath: String
    private let excludedPrefix: String
    private var entries: [EntryKey: Entry] = [:]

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

            switch entry(named: component, in: directory) {
            case .missing:
                if linksOnly { insertIfAllowed(directory, into: &directories) }
                return directories
            case let .link(target):
                if linksOnly { insertIfAllowed(directory, into: &directories) }
                guard followedLinks < MAXSYMLINKS, let target else { return directories }
                followedLinks += 1
                if target.hasPrefix("/") {
                    directory = URL(fileURLWithPath: "/", isDirectory: true)
                }
                components.append(contentsOf: (target as NSString).pathComponents.reversed())
            case let .directory(url):
                directory = url
                if !linksOnly { insertIfAllowed(directory, into: &directories) }
            case .other:
                // Replacing a non-directory ancestor can make a missing module reachable.
                if linksOnly, !components.isEmpty { insertIfAllowed(directory, into: &directories) }
                return directories
            }
        }

        return directories
    }

    private mutating func entry(named component: String, in directory: URL) -> Entry {
        let key = EntryKey(directory: directory, component: component)
        if let entry = entries[key] { return entry }
        let url = directory.appendingPathComponent(component, isDirectory: false)
        var status = stat()
        let result = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.lstat($0, &status) } ?? -1
        }
        let entry: Entry = switch result == 0 ? status.st_mode & S_IFMT : nil {
        case nil:
            .missing
        case S_IFDIR:
            .directory(directory.appendingPathComponent(component, isDirectory: true))
        case S_IFLNK:
            .link(target: try? FileManager.default.destinationOfSymbolicLink(atPath: url.path))
        default:
            .other
        }
        entries[key] = entry
        return entry
    }
}

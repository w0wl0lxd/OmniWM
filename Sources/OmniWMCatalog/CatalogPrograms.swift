// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

package enum CatalogPrograms {
    package struct Failure: Error, LocalizedError, Equatable {
        package let message: String

        package init(_ message: String) {
            self.message = message
        }

        package var errorDescription: String? {
            message
        }
    }

    package struct File: Sendable {
        package let path: String
        package let data: Data
        package let executable: Bool

        package init(path: String, data: Data, executable: Bool) {
            self.path = path
            self.data = data
            self.executable = executable
        }
    }

    package struct Declaration: Sendable {
        package let folder: String
        package let argv: [String]

        package init(folder: String, argv: [String]) {
            self.folder = folder
            self.argv = argv
        }
    }

    package static let manifestName = "component.manifest.luau"
    package static let argumentLimit = 64
    private static let widgetsDirectoryKey = CatalogVerification.pathKey("widgets")
    private static let manifestKey = CatalogVerification.pathKey(manifestName)

    package static func componentFolders(in paths: some Sequence<String>, kind: CatalogKind) -> [String] {
        var seen: Set<String> = []
        var folders: [String] = []
        for entry in componentManifests(in: paths, kind: kind) {
            let folderKey = CatalogVerification.pathKey(entry.folder)
            if seen.insert(folderKey).inserted {
                folders.append(entry.folder)
            }
        }
        return folders
    }

    package static func componentManifests(
        in paths: some Sequence<String>,
        kind: CatalogKind
    ) -> [(folder: String, path: String)] {
        let all = Set(paths).sorted()
        var manifests: [(folder: String, path: String)] = []
        if kind == .widget || kind == .app {
            for path in all where CatalogVerification.pathKey(path) == manifestKey {
                manifests.append((folder: "", path: path))
            }
        }
        guard kind == .style || kind == .app else { return manifests }
        for path in all {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 3,
                  CatalogVerification.pathKey(String(parts[0])) == widgetsDirectoryKey,
                  CatalogVerification.pathKey(String(parts[2])) == manifestKey
            else { continue }
            let folder = "\(parts[0])/\(parts[1])"
            manifests.append((folder: folder, path: path))
        }
        return manifests
    }

    package static func validate(_ declarations: [Declaration], files: [File]) throws -> [CatalogProgram] {
        let byPathKey = Dictionary(
            files.map { (CatalogVerification.pathKey($0.path), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var declared: Set<String> = []
        var programs: [CatalogProgram] = []
        for declaration in declarations {
            let place = declaration.folder.isEmpty ? "The package" : declaration.folder
            guard let command = declaration.argv.first, isPackagePath(command),
                  declaration.argv.count <= argumentLimit, declaration.argv.allSatisfy({ !$0.contains("\0") })
            else { throw Failure("\(place) provider command must name a program inside its package") }
            let path = declaration.folder.isEmpty ? command : "\(declaration.folder)/\(command)"
            let pathKey = CatalogVerification.pathKey(path)
            guard let file = byPathKey[pathKey], file.executable else {
                throw Failure("\(place) declares \(command), which isn't an executable file in it")
            }
            declared.insert(pathKey)
            programs.append(CatalogProgram(
                path: file.path, argv: declaration.argv, sha256: CatalogVerification.sha256(file.data)
            ))
        }
        for file in files where file.executable && !declared.contains(CatalogVerification.pathKey(file.path)) {
            throw Failure("\(file.path) is executable, but no provider declares it")
        }
        return programs.sorted { ($0.path, $0.argv.joined(separator: "\u{0}")) < (
            $1.path,
            $1.argv.joined(separator: "\u{0}")
        ) }
    }

    private static func isPackagePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.hasPrefix("~")
            && !path.split(separator: "/", omittingEmptySubsequences: false)
            .contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }
}

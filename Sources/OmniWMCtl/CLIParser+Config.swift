// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

extension CLIParser {
    static let configFileFlag = "--file"

    static func parseConfigRequest(id: String, arguments: [String]) throws -> IPCRequest {
        guard let name = arguments.first.flatMap(IPCConfigActionName.init(rawValue:)) else {
            throw CLIParseError.usage(usageText)
        }
        var file: String?
        var remaining = arguments.dropFirst()
        while let argument = remaining.popFirst() {
            guard name == .validate, argument == configFileFlag, file == nil,
                  let value = remaining.popFirst(), !value.isEmpty, !value.hasPrefix("--")
            else {
                throw CLIParseError.usage(usageText)
            }
            file = absolutePath(value)
        }
        return IPCRequest(id: id, config: IPCConfigRequest(name: name, file: file))
    }

    // The app reads the file, and its working directory differs from the shell's.
    private static func absolutePath(_ value: String) -> String {
        let expanded = (value as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }
}

// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import OmniWMIPC

enum OmniWMURLError: Error, Equatable {
    case wrongScheme
    case tooLong
    case malformed
    case unsupportedTarget(String)
    case unknownCommand
    case deniedCommand(String)
    case rejected(String)
    case bridgeUnavailable
}

// Turns an omniwm:// URL into an IPC request. Grammar:
//   omniwm://command/<word>[/<word>...][?<key>=<value>...]
// Path words and query values form the same word list that `omniwmctl command` takes, so
// omniwm://command/switch-workspace/3 and omniwm://command/switch-workspace?id=3 both run
// `switch-workspace 3`. omniwm://command/focus-workspace?name=Work focuses by raw ID or
// display name. Queries are not served: a URL has no reply channel.
enum OmniWMURLRouter {
    static let scheme = "omniwm"
    static let maxURLBytes = IPCConnection.maxRequestLineBytes
    static let maxWords = 16
    static let maxWordBytes = 256

    // A web page can open any omniwm:// link and the URL path skips the socket checks (0600
    // socket, peer UID, token). So only navigation commands are reachable here. Closing windows,
    // fullscreen, media keys, keyboard mode, window state and shell app launch stay socket-only.
    // Workspace commands that move the focused window to another workspace or monitor also stay
    // socket-only: only the switch commands, which change the view, are navigation.
    static let urlWorkspaceCommands: Set<IPCWorkspaceCommandName> = [
        .switchTo, .next, .previous, .backAndForth, .switchAnywhere, .switchSlot
    ]

    static func isURLPermitted(_ name: IPCCommandName) -> Bool {
        switch name {
        case let .workspace(command):
            urlWorkspaceCommands.contains(command)
        case .focus,
             .monitorFocus,
             .openCommandPalette,
             .openCommandPaletteMode,
             .windowSwitcher,
             .openMenuAnywhere,
             .raiseAllFloatingWindows,
             .toggleFloatingFocus:
            true
        default:
            false
        }
    }

    static func request(
        for url: URL,
        id: String = "url-\(UUID().uuidString)"
    ) -> Result<IPCRequest, OmniWMURLError> {
        guard url.absoluteString.utf8.count <= maxURLBytes else { return .failure(.tooLong) }
        guard url.scheme?.lowercased() == scheme else { return .failure(.wrongScheme) }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let target = components.host?.lowercased(),
              components.user == nil, components.password == nil, components.port == nil, components.fragment == nil
        else { return .failure(.malformed) }
        guard target == "command" else { return .failure(.unsupportedTarget(target)) }

        let pathWords = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let queryItems = components.queryItems ?? []
        guard queryItems.allSatisfy({ $0.value?.isEmpty == false }) else { return .failure(.malformed) }
        let queryValues = queryItems.compactMap(\.value)
        let words = pathWords + queryValues
        guard !pathWords.isEmpty, words.count <= maxWords,
              words.allSatisfy({ isAcceptableWord($0) })
        else { return .failure(.malformed) }

        if pathWords == ["focus-workspace"] {
            guard queryItems.map(\.name) == ["name"], let name = queryValues.first else { return .failure(.malformed) }
            return .success(IPCRequest(
                id: id,
                workspace: .focusName(target: WorkspaceTarget(resolvingInput: name))
            ))
        }
        guard let command = IPCCommandRequest(commandWords: words) else { return .failure(.unknownCommand) }
        guard isURLPermitted(command.name) else {
            return .failure(.deniedCommand(command.name.rawValue))
        }
        return .success(IPCRequest(id: id, command: command))
    }

    private static func isAcceptableWord(_ word: String) -> Bool {
        !word.isEmpty
            && word.utf8.count <= maxWordBytes
            && !word.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

@MainActor
struct OmniWMURLHandler {
    var send: @MainActor (IPCRequest) async -> IPCResponse?
    var reportFailure: @MainActor (OmniWMURLError, URL) -> Void

    static var live: OmniWMURLHandler {
        OmniWMURLHandler(
            send: { request in
                guard let bridge = AppDelegate.sharedBootstrap?.controller?.ipcApplicationBridge else { return nil }
                return await bridge.localResponse(for: request)
            },
            reportFailure: { error, url in
                Log.ipc.error("omniwm:// URL refused: \(String(describing: error)) scheme=\(url.scheme ?? "")")
                NSSound.beep()
            }
        )
    }

    func handle(_ url: URL) async {
        switch OmniWMURLRouter.request(for: url) {
        case let .failure(error):
            reportFailure(error, url)
        case let .success(request):
            guard let response = await send(request) else {
                reportFailure(.bridgeUnavailable, url)
                return
            }
            // A no-change result (already on that workspace) is not an error.
            if !response.ok, response.status != .ignored {
                reportFailure(.rejected(response.code?.rawValue ?? "error"), url)
            }
        }
    }
}

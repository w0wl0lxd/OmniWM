// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import OmniWMAutomation

extension CommandHandler {
    static func dispatchInterfaceCommand(
        _ command: HotkeyCommand,
        source: Source,
        controller: WMController
    ) -> ExternalCommandResult {
        var handler: CommandHandler {
            controller.commandHandler
        }
        switch command {
        case .paletteShortcut,
             .overviewShortcut: return .notFound
        case .openCommandPalette: controller.openCommandPalette(on: source.originatingMonitor)
        case let .openCommandPaletteMode(mode):
            controller.openCommandPalette(mode: CommandPaletteMode(ipc: mode), on: source.originatingMonitor)
        case let .windowSwitcher(direction, scope):
            return controller.windowSwitcherController.advanceFromAutomation(
                reverse: direction == .previous, scope: scope
            )
        case .openMenuAnywhere: controller.openMenuAnywhere()
        case .openSettings: controller.openSettings()
        case .openCommunity: controller.openCommunityWindow()
        case .openWelcome: handler.openWelcome?()
        case .toggleDisplayArranging: controller.settings.monitors.arrangesAutomatically.toggle()
        case .renameWorkspace: return controller.renameActiveWorkspace(on: source.originatingMonitor)
        case let .presentation(action): return handler.perform(action, controller: controller)
        case let .hiddenBarReveal(bundleID, seconds):
            return controller.hiddenBarController.reveal(
                bundleID,
                seconds: seconds,
                menuBarCovered: controller.isMenuBarCoveredByWorkspaceBar()
            )
        case let .inactiveDimming(command): return controller.performInactiveDimming(command)
        case let .media(action): handler.perform(action, controller: controller)
        case let .keyboardMode(command): return controller.performKeyboardModeCommand(command)
        case let .shellToggle(name): return controller.workspaceBarManager.toggleShell(name) ? .executed : .notFound
        case let .shellAppOpen(appID): return controller.shellAppWindowManager.open(appID) ? .executed : .notFound
        case let .shellAppNewWindow(appID):
            return controller.shellAppWindowManager.newWindow(appID) ? .executed : .notFound
        case let .openApp(bundleID): return handler.openApp(bundleID, controller: controller)
        case let .runProgram(argv): handler.runProgram(argv)
        case let .showNotice(text): handler.scriptNotice.showTransient(text, at: controller.currentMouseLocation())
        default: return .notFound
        }
        return .executed
    }

    func performWindowMarkAction(_ action: WindowMarkHotkeyAction, for token: WindowToken?) -> ExternalCommandResult {
        guard let controller else { return .notFound }
        let expectedHandle = token.flatMap { controller.workspaceManager.handle(for: $0) }
        let interaction = CommandPaletteMarkInteraction(
            selectedWindowToken: token,
            isEligibleWindow: { token in
                guard let expectedHandle,
                      let entry = controller.workspaceManager.entry(for: token),
                      entry.layoutReason == .standard,
                      controller.workspaceManager.handle(for: token) === expectedHandle
                else {
                    return false
                }
                return true
            },
            requestName: requestWindowMarkName,
            chooseRemovalName: chooseWindowMarkNameToRemove,
            namesForWindow: { controller.windowMarkRegistry.names(for: $0) },
            lookupMark: { controller.windowMarkRegistry.lookup($0) },
            setMark: { token, name in controller.windowMarkRegistry.set(name, for: token) },
            removeMark: { controller.windowMarkRegistry.remove($0) }
        )
        let outcome = switch action {
        case .set:
            interaction.setSelectedWindowMark()
        case .remove:
            interaction.removeMarkFromSelectedWindow(token)
        }
        return switch outcome {
        case .marked,
             .alreadyMarked,
             .removed:
            .executed
        case .cancelled,
             .noMarks:
            .noChange
        case .duplicateName,
             .invalidName,
             .staleWindow,
             .noSelectedWindow,
             .staleMark:
            .windowActionFailed
        }
    }

    private func openApp(_ bundleID: String, controller: WMController) -> ExternalCommandResult {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return .notFound
        }
        controller.commandPaletteController.actionExecutor.perform(.openApplication(
            controller,
            LauncherApplicationResult(
                bundleURL: url,
                bundleIdentifier: bundleID,
                displayName: FileManager.default.displayName(atPath: url.path)
            ),
            ""
        ))
        return .executed
    }

    private func runProgram(_ argv: [String]) {
        Task { @concurrent in
            do {
                try await LauncherProcess.start(argv)
            } catch {
                Log.config.error("omniwm.run: \(error.localizedDescription)")
            }
        }
    }
}

// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
import OmniWMIPC

struct CLIRuntimeEnvironment: Sendable {
    let openConnection: @Sendable () throws -> IPCClientConnection
    let sleep: @Sendable (Duration) async throws -> Void

    static let live = CLIRuntimeEnvironment(
        openConnection: { try IPCClient().openConnection() },
        sleep: { try await Task.sleep(for: $0) }
    )
}

enum CLIRuntime {
    static func run(arguments: [String], environment: CLIRuntimeEnvironment = .live) async -> Int32 {
        let normalized = CLINormalizedArguments(arguments: arguments)
        let outputFormat = normalized.effectiveFormat

        do {
            if let command = arguments.dropFirst().first, command == "__launch" || command == "__environment" {
                guard arguments.count == 3 else { throw CLIParseError.usage("Invalid launcher helper invocation") }
                return try command == "__launch"
                    ? CLILauncherHelper.launch(socket: arguments[2])
                    : CLILauncherHelper.environment(marker: arguments[2])
            }
            if arguments.dropFirst().first == "__complete" {
                let words = try CLICompletionInput.words(arguments: Array(arguments.dropFirst(2)))
                let suggestions = CLICompletionSelector.suggestions(
                    words: words, filterPrefix: arguments[2] != CLIShell.fish.rawValue
                )
                let text = suggestions.isEmpty ? "" : suggestions.joined(separator: "\n") + "\n"
                try CLIRenderer.write(CLIRenderedOutput(data: Data(text.utf8), destination: .standardOutput))
                return CLIExitCode.success.rawValue
            }
            let parsed = try CLIParser.parse(normalized: normalized)

            switch parsed.invocation {
            case let .local(action):
                try CLIRenderer.write(localActionOutput(action))
                return CLIExitCode.success.rawValue
            case let .remote(request):
                if case let .subscribe(subscription) = request.payload {
                    return await runSubscription(
                        request: request,
                        subscription: subscription,
                        parsed: parsed,
                        environment: environment
                    )
                }

                let connection = try environment.openConnection()
                let response: IPCResponse
                do {
                    try await connection.send(request)
                    response = try await connection.readResponse()
                } catch {
                    await connection.close()
                    throw error
                }
                await connection.close()
                try CLIRenderer.write(CLIRenderer.responseOutput(response, format: parsed.outputFormat))
                return CLIRenderer.exitCode(for: response).rawValue
            }
        } catch let error as CLIParseError {
            return CLIRuntimeOutput.reportParseError(error, format: outputFormat)
        } catch {
            return CLIRuntimeOutput.report(error, format: outputFormat)
        }
    }

    private struct SubscriptionContext: Sendable {
        let request: IPCRequest
        let subscription: IPCSubscribeRequest
        let parsed: ParsedCLICommand
        let processState: CLIWatchProcessState
        let connections: CLIConnectionBox
        let environment: CLIRuntimeEnvironment
    }

    private static func runSubscription(
        request: IPCRequest,
        subscription: IPCSubscribeRequest,
        parsed: ParsedCLICommand,
        environment: CLIRuntimeEnvironment
    ) async -> Int32 {
        let processState = CLIWatchProcessState()
        let connections = CLIConnectionBox()
        let context = SubscriptionContext(
            request: request,
            subscription: subscription,
            parsed: parsed,
            processState: processState,
            connections: connections,
            environment: environment
        )
        let signalTask = Task {
            await executeSubscriptionLoop(context)
        }
        let signalSources = installSubscriptionSignalHandlers(
            task: signalTask,
            processState: processState,
            connections: connections
        )
        defer {
            stopSubscriptionSignalHandlers(signalSources)
        }
        return await withTaskCancellationHandler {
            await signalTask.value
        } onCancel: {
            signalTask.cancel()
        }
    }

    private static func executeSubscriptionLoop(_ context: SubscriptionContext) async -> Int32 {
        let outputFormat = context.parsed.outputFormat
        return await withTaskCancellationHandler {
            defer {
                context.connections.closeCurrent()
            }
            do {
                var session = try await CLISubscriptionSession.open(
                    requestID: context.request.id,
                    subscription: context.subscription,
                    sendInitial: context.subscription.sendInitial,
                    connections: context.connections,
                    environment: context.environment
                )
                if !session.response.ok || context.parsed.watchConfiguration == nil {
                    try CLIRenderer.write(CLIRenderer.responseOutput(session.response, format: outputFormat))
                }
                guard session.response.ok else {
                    return CLIRenderer.exitCode(for: session.response).rawValue
                }
                return try await streamWithReconnect(session: &session, context: context)
            } catch {
                if context.processState.isTerminated {
                    return CLIExitCode.success.rawValue
                }
                return CLIRuntimeOutput.reportSubscriptionError(error, format: outputFormat)
            }
        } onCancel: {
            context.processState.terminateCurrent()
            context.connections.interruptCurrent()
        }
    }

    private static func streamWithReconnect(
        session: inout CLISubscriptionSession,
        context: SubscriptionContext
    ) async throws -> Int32 {
        while true {
            do {
                try await forwardEvents(
                    from: session.connection,
                    parsed: context.parsed,
                    processState: context.processState
                )
            } catch let error
                where context.parsed.reconnect
                && CLIRuntimeOutput.isTransportError(error)
                && !Task.isCancelled
                && !context.processState.isTerminated
            {
                context.connections.closeCurrent()
                let reason = CLIRenderer.formattedErrorMessage(error)
                CLIRuntimeOutput.writeNotice("omniwmctl: connection lost: \(reason); reconnecting")
                session = try await CLISubscriptionSession.reconnect(
                    requestID: context.request.id,
                    subscription: context.subscription,
                    connections: context.connections,
                    environment: context.environment
                )
                guard session.response.ok else {
                    try CLIRenderer.write(
                        CLIRenderer.responseOutput(session.response, format: context.parsed.outputFormat)
                    )
                    return CLIRenderer.exitCode(for: session.response).rawValue
                }
                CLIRuntimeOutput.writeNotice("omniwmctl: reconnected")
            }
        }
    }

    private static func forwardEvents(
        from connection: IPCClientConnection,
        parsed: ParsedCLICommand,
        processState: CLIWatchProcessState
    ) async throws {
        while true {
            try Task.checkCancellation()
            if processState.isTerminated {
                throw CancellationError()
            }
            guard let event = try await connection.readEvent() else {
                throw POSIXError(.ECONNRESET)
            }
            if processState.isTerminated {
                throw CancellationError()
            }
            try await deliver(event, parsed: parsed, processState: processState)
        }
    }

    private static func deliver(
        _ event: IPCEventEnvelope,
        parsed: ParsedCLICommand,
        processState: CLIWatchProcessState
    ) async throws {
        guard let watchConfiguration = parsed.watchConfiguration else {
            try CLIRenderer.write(CLIRenderer.eventOutput(event, format: parsed.outputFormat))
            return
        }
        do {
            let result = try await CLIWatchChild.run(
                event: event,
                childArguments: watchConfiguration.childArguments,
                processState: processState
            )
            if result.terminationReason != .exit || result.terminationStatus != 0,
               !processState.isTerminated,
               !Task.isCancelled
            {
                CLIWatchChild.reportFailure(result: result, command: watchConfiguration.childArguments)
            }
        } catch {
            throw CLIWatchChild.Failure.childLaunch(error)
        }
    }

    private static func localActionOutput(_ action: CLILocalAction) throws -> CLIRenderedOutput {
        let text: String

        switch action {
        case .help:
            text = CLIParser.usageText
        case let .completion(shell):
            text = CLICompletionGenerator.script(for: shell)
        }

        let terminated = text.hasSuffix("\n") ? text : text + "\n"
        return CLIRenderedOutput(data: Data(terminated.utf8), destination: .standardOutput)
    }

    private static func installSubscriptionSignalHandlers(
        task: Task<Int32, Never>,
        processState: CLIWatchProcessState,
        connections: CLIConnectionBox
    ) -> [any DispatchSourceSignal] {
        var sources: [any DispatchSourceSignal] = []
        let queue = DispatchQueue(label: "com.barut.OmniWM.cli.signal")
        for sig in [SIGTERM, SIGINT] {
            _ = Darwin.signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler {
                processState.terminateCurrent()
                connections.interruptCurrent()
                task.cancel()
            }
            source.resume()
            sources.append(source)
        }
        return sources
    }

    private static func stopSubscriptionSignalHandlers(_ sources: [any DispatchSourceSignal]) {
        for source in sources {
            source.cancel()
        }
        for sig in [SIGTERM, SIGINT] {
            _ = Darwin.signal(sig, SIG_DFL)
        }
    }
}

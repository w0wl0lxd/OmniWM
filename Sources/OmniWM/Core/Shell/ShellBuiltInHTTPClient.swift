// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import Synchronization

final class ShellBuiltInHTTPClient: NSObject, URLSessionTaskDelegate, Sendable {
    static let byteLimit = 4 << 20
    static let redirectLimit = 10

    private let service: ShellBuiltInService
    private let permissions: ShellNetworkPermissions
    private let redirects = Mutex(0)

    init(service: ShellBuiltInService, permissions: ShellNetworkPermissions) {
        self.service = service
        self.permissions = permissions
    }

    static func load(
        _ request: URLRequest,
        service: ShellBuiltInService,
        permissions: ShellNetworkPermissions,
        protocolClasses: [AnyClass]? = nil
    ) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        guard let url = request.url, permissions.permits(url, service: service) else {
            throw ShellHTTPFailure("network_blocked")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = service == .weather ? 20 : 15
        configuration.timeoutIntervalForResource = service == .weather ? 30 : 20
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        let session = URLSession(
            configuration: configuration,
            delegate: ShellBuiltInHTTPClient(service: service, permissions: permissions),
            delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard response.expectedContentLength <= Int64(byteLimit) else {
            throw ShellHTTPFailure("response_too_large")
        }
        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in bytes {
            guard data.count < byteLimit else {
                throw ShellHTTPFailure("response_too_large")
            }
            data.append(byte)
        }
        try Task.checkCancellation()
        guard permissions.permits(response.url ?? url, service: service) else {
            throw ShellHTTPFailure("network_blocked")
        }
        return (data, response)
    }

    func urlSession(
        _: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url, permissions.permits(nextURL, service: service) else {
            completionHandler(nil)
            return
        }
        let withinLimit = redirects.withLock { count -> Bool in
            count += 1
            return count <= Self.redirectLimit
        }
        guard withinLimit else {
            completionHandler(nil)
            return
        }
        completionHandler(ShellHTTPPolicy.sanitizedRedirect(request, from: task.currentRequest?.url))
    }
}

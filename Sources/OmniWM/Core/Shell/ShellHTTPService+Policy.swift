// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum ShellHTTPPolicy: Sendable {
    case denied
    case widget(ShellNetworkSubject, hosts: Set<String>, permissions: ShellNetworkPermissions)
    case declared(ShellHTTPDeclarations, owner: String?)

    static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1"]

    var current: ShellHTTPPolicy {
        guard case let .declared(declarations, owner) = self else { return self }
        return declarations[owner]
    }

    static func root(_ source: ShellWidgetSource, permissions: ShellNetworkPermissions) -> ShellHTTPPolicy {
        guard let subject = source.effectiveNetworkSubject else { return .denied }
        return .widget(subject, hosts: source.declaredHosts, permissions: permissions)
    }

    static func widget(
        _ principal: ShellWidgetPrincipal, hosts: Set<String>, permissions: ShellNetworkPermissions
    ) -> ShellHTTPPolicy {
        .widget(.saved(principal), hosts: hosts, permissions: permissions)
    }

    static func resolve(
        component: String?, instances: some Sequence<ShellComponentInstance>, descriptors: [ShellComponentDescriptor],
        permissions: ShellNetworkPermissions
    ) -> ShellHTTPPolicy {
        guard let component, !component.isEmpty,
              let instance = instances.first(where: { $0.id == component && $0.enabled }),
              let descriptor = descriptors.first(where: { $0.widget == instance.widget })
        else { return .denied }
        return .widget(
            descriptor.effectiveNetworkSubject,
            hosts: componentHosts(descriptor, instance: instance),
            permissions: permissions
        )
    }

    static func canonicalHost(_ host: String) -> String {
        var result = host.lowercased()
        while result.last == "." { result.removeLast() }
        return result
    }

    static func sameOrigin(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs,
              let lhsScheme = lhs.scheme?.lowercased(), let rhsScheme = rhs.scheme?.lowercased(),
              let lhsHost = lhs.host(percentEncoded: false), let rhsHost = rhs.host(percentEncoded: false)
        else { return false }
        let lhsPort = lhs.port ?? (lhsScheme == "https" ? 443 : 80)
        let rhsPort = rhs.port ?? (rhsScheme == "https" ? 443 : 80)
        return lhsScheme == rhsScheme
            && canonicalHost(lhsHost) == canonicalHost(rhsHost)
            && lhsPort == rhsPort
    }

    static func sanitizedRedirect(_ request: URLRequest, from previous: URL?) -> URLRequest {
        guard !sameOrigin(previous, request.url) else { return request }
        var sanitized = request
        sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
        sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
        sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        return sanitized
    }

    func decide(_ url: URL) -> ShellNetworkDecision {
        if case let .declared(declarations, owner) = self {
            return declarations[owner].decideResolved(url)
        }
        return decideResolved(url)
    }

    func decideResolved(_ url: URL) -> ShellNetworkDecision {
        guard case let .widget(subject, hosts, permissions) = self,
              let scheme = url.scheme?.lowercased(), let host = url.host(percentEncoded: false), !host.isEmpty,
              url.user(percentEncoded: false) == nil, url.password(percentEncoded: false) == nil
        else { return .denied }
        let canonical = Self.canonicalHost(host)
        guard scheme == "https" || scheme == "http" && Self.loopbackHosts.contains(canonical),
              hosts.contains(canonical) else { return .denied }
        return permissions.decide(canonical, for: subject)
    }

    func failure(_ url: URL?) -> ShellHTTPFailure? {
        guard let url else { return ShellHTTPFailure("network_denied") }
        return decide(url).failure
    }

    func failure(_ task: URLSessionTask?, request: ShellHTTPRequest) -> ShellHTTPFailure? {
        failure(task?.currentRequest?.url ?? URL(string: request.url))
    }
}

struct ShellHTTPAuthorization: Sendable {
    let policy: ShellHTTPPolicy
    let url: URL?

    var failure: ShellHTTPFailure? {
        policy.failure(url)
    }
}

struct ShellHTTPRequest: Sendable {
    enum Response: String, Sendable {
        case text, json, bytes
    }

    var url: String
    var method = "GET"
    var headers: [String: String] = [:]
    var body: [UInt8]?
    var bodyResource: ShellResourceID?
    var response = Response.text
    var maxBytes = 1 << 20
    var timeout = 30.0

    func request() throws -> URLRequest {
        guard bodyResource == nil else { throw ShellHTTPFailure("resource_not_prepared") }
        guard let url = URL(string: url), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host(percentEncoded: false), !host.isEmpty,
              url.user(percentEncoded: false) == nil, url.password(percentEncoded: false) == nil
        else { throw ShellHTTPFailure("invalid_url") }
        guard (1 ... ShellHTTPService.byteLimit).contains(maxBytes),
              timeout.isFinite, timeout > 0, timeout <= ShellHTTPService.timeoutLimit,
              Self.isToken(method), method.utf8.count <= 32, headers.count <= 128
        else { throw ShellHTTPFailure("invalid_request") }
        guard (body?.count ?? 0) <= ShellHTTPService.byteLimit else { throw ShellHTTPFailure("body_too_large") }
        var headerBytes = 0
        for (key, value) in headers {
            headerBytes += key.utf8.count + value.utf8.count
            guard Self.isToken(key), headerBytes <= ShellHTTPService.headerLimit,
                  value.utf8.allSatisfy({ $0 == 9 || $0 >= 32 && $0 != 127 })
            else { throw ShellHTTPFailure("invalid_request") }
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.allHTTPHeaderFields = headers
        request.httpBody = body.map { Data($0) }
        request.httpShouldHandleCookies = false
        return request
    }

    private static func isToken(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy {
            (48 ... 57).contains($0) || (65 ... 90).contains($0) || (97 ... 122).contains($0)
                || "!#$%&'*+-.^_`|~".utf8.contains($0)
        }
    }
}

struct ShellHTTPFailure: LocalizedError, Equatable, Sendable {
    let code: String

    init(_ code: String) {
        self.code = code
    }

    var errorDescription: String? {
        code
    }
}

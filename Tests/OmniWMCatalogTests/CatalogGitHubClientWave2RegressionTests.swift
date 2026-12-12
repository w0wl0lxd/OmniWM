// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWMCatalogTool
import Synchronization
import XCTest

final class CatalogGitHubClientWave2RegressionTests: XCTestCase {
    private final class PayloadTransport: URLProtocol {
        static let payloads = Mutex<[String: Data]>([:])

        override static func canInit(with _: URLRequest) -> Bool {
            true
        }

        override static func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            guard let url = request.url,
                  let body = Self.payloads.withLock({ $0[url.absoluteString] }),
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: 200,
                      httpVersion: "HTTP/1.1",
                      headerFields: nil
                  )
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    func testReadCopiesDownloadedBytesIntoMemoryBeforeTemporaryFileIsUnlinked() async throws {
        let payload = Data(repeating: 0x5A, count: 64 * 1024)
        let url = CatalogGitHubClient.raw.appending(path: "fixture/wave2-copy/\(UUID().uuidString)/asset.bin")
        PayloadTransport.payloads.withLock { $0[url.absoluteString] = payload }
        defer { PayloadTransport.payloads.withLock { $0[url.absoluteString] = nil } }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PayloadTransport.self]
        let client = CatalogGitHubClient(
            session: URLSession(configuration: config),
            token: nil,
            now: { Date(timeIntervalSince1970: 1_700_000_000) }
        )

        let downloaded = try await client.read(url, limit: payload.count)
        XCTAssertEqual(downloaded, payload)
    }
}

import Foundation
import XCTest
@testable import deskdash

final class ProviderRequestTests: XCTestCase {
    func testProviderBoundaries() throws {
        let rows: [(ProviderRequest, String)] = [
            (.forecast, "api.open-meteo.com"), (.geocoding, "geocoding-api.open-meteo.com"),
            (.yahoo, "query1.finance.yahoo.com"), (.hyperliquid, "api.hyperliquid.xyz"),
            (.finnhub, "finnhub.io"), (.telegram, "t.me"), (.dyson, "appapi.cp.dyson.com"),
            (.spotify, "open.spotify.com"), (.spotify, "i.scdn.co"), (.music, "itunes.apple.com"),
            (.music, "is1-ssl.mzstatic.com")
        ]
        XCTAssertEqual(Set(rows.map(\.0)), Set(ProviderRequest.allCases))
        for (owner, host) in rows {
            let allowed = try XCTUnwrap(URL(string: "https://\(host)/test"))
            XCTAssertEqual(ProviderRequest.allCases.filter { $0.allows(allowed) }, [owner])
            for invalid in ["http://\(host)", "https://\(host):8443", "https://\(host).invalid",
                            "https://local@\(host)", "https://\(host)@example.invalid", "file:///tmp/blank"] {
                let url = try XCTUnwrap(URL(string: invalid))
                XCTAssertFalse(owner.allows(url), invalid)
            }
        }
    }

    func testNoPersistentStateOrRedirects() throws {
        let config = ProviderRequest.configuration()
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
        let delegate = ProviderRequest.NoRedirect()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let origin = try XCTUnwrap(URL(string: "https://finnhub.io/"))
        let other = try XCTUnwrap(URL(string: "https://example.invalid/"))
        let task = session.dataTask(with: origin)
        for code in [301, 302, 307, 308] {
            let response = try XCTUnwrap(HTTPURLResponse(url: origin, statusCode: code, httpVersion: nil,
                                                         headerFields: ["Location": other.absoluteString]))
            let stopped = expectation(description: "deny redirect")
            delegate.urlSession(session, task: task, willPerformHTTPRedirection: response,
                                newRequest: URLRequest(url: other)) { request in
                XCTAssertNil(request)
                stopped.fulfill()
            }
            wait(for: [stopped], timeout: 1)
        }
    }
}

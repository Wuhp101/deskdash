import XCTest
@testable import deskdash

/// Which source each market symbol goes to (QuoteSources, WidgetFeed.swift): the official one where there is one, Yahoo
/// only when it is turned on.
final class QuoteSourcesTests: XCTestCase {
    typealias S = QuoteSources.Source

    func testRoute() {
        let rows: [(String, S?, String?)] = [
            ("BTC-USD", .hyperliquid, "BTC"),
            ("eth-usdt", .hyperliquid, "ETH"),
            ("HYPE-USDC", .hyperliquid, "HYPE"),
            ("AAPL", .finnhub, "AAPL"),
            (" msft ", .finnhub, "MSFT"),
            ("BRK-B", .finnhub, "BRK.B"),
            ("F", .finnhub, "F"),
            ("2039.HK", nil, nil),
            ("2330.TW", nil, nil),
            ("0050", nil, nil),
            ("^GSPC", nil, nil),
            ("EURUSD=X", nil, nil),
            ("GOOGLE", nil, nil),        // six letters: not a US ticker
            ("BTC-EUR", nil, nil),       // a pair Hyperliquid does not quote
            ("BRK-BB", nil, nil),
        ]
        for (symbol, source, name) in rows {
            let route = QuoteSources.route(symbol)
            XCTAssertEqual(route?.source, source, symbol)
            XCTAssertEqual(route?.name, name, symbol)
        }
    }

    func testSources() {
        let none = QuoteSources()
        let key = QuoteSources(finnhubKey: "k")
        let yahoo = QuoteSources(yahoo: true)
        let both = QuoteSources(finnhubKey: "k", yahoo: true)
        let blankKey = QuoteSources(finnhubKey: "  ")
        let rows: [(QuoteSources, String, [S], QuoteSources.Missing?)] = [
            (none, "BTC-USD", [.hyperliquid], nil),
            (none, "AAPL", [], .finnhubKey),
            (none, "2039.HK", [], .yahooOff),
            (blankKey, "AAPL", [], .finnhubKey),
            (key, "AAPL", [.finnhub], nil),
            (key, "2039.HK", [], .yahooOff),
            (yahoo, "AAPL", [.yahoo], nil),
            (yahoo, "2039.HK", [.yahoo], nil),
            (yahoo, "BTC-USD", [.hyperliquid, .yahoo], nil),
            (both, "AAPL", [.finnhub, .yahoo], nil),
        ]
        for (sources, symbol, expected, missing) in rows {
            XCTAssertEqual(sources.sources(symbol), expected, "\(sources) \(symbol)")
            XCTAssertEqual(sources.missing(symbol), missing, "\(sources) \(symbol)")
        }
    }

    func testFileIsPrivate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        setenv("DESKDASH_STATE", dir.path, 1)
        defer { unsetenv("DESKDASH_STATE"); try? FileManager.default.removeItem(at: dir) }
        try QuoteSources(finnhubKey: "k", yahoo: true).write()
        XCTAssertEqual(QuoteSources.read(), QuoteSources(finnhubKey: "k", yahoo: true))
        let path = WidgetFeed.directory.appendingPathComponent(QuoteSources.fileName).path
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }
}

import Foundation
import XCTest

@testable import deskdash

// Table-driven cases for money beside tokens (Sources/deskdash/TokenCost.swift, config `tokens.prices`). Prices and
// counts are made up; none is any vendor's.

final class TokenCostTests: XCTestCase {
    private func count(_ input: Int, _ cached: Int, _ output: Int) -> TokenCount {
        TokenCount(input: input, cached: cached, output: output)
    }

    func testPrices() {
        struct Case { let name: String; let price: TokenPrice; let tokens: TokenCount; let dollars: Double }
        let cases = [
            Case(name: "nothing used", price: TokenPrice(input: 3, cached: 0.3, output: 15), tokens: count(0, 0, 0), dollars: 0),
            Case(name: "a million of each", price: TokenPrice(input: 3, cached: 0.3, output: 15),
                 tokens: count(1_000_000, 1_000_000, 1_000_000), dollars: 18.3),
            Case(name: "mostly cached, as a coding agent's day is", price: TokenPrice(input: 3, cached: 0.3, output: 15),
                 tokens: count(2_000_000, 140_000_000, 600_000), dollars: 6 + 42 + 9),
            Case(name: "no prices", price: TokenPrice(), tokens: count(5_000_000, 5_000_000, 5_000_000), dollars: 0),
            Case(name: "a cached price left out counts as 0", price: TokenPrice(input: 1.25, output: 10),
                 tokens: count(400_000, 9_000_000, 50_000), dollars: 0.5 + 0.5),
            Case(name: "a few tokens", price: TokenPrice(input: 2, cached: 0.5, output: 8), tokens: count(1, 2, 3),
                 dollars: (2 + 1 + 24) / 1e6),
            Case(name: "billions", price: TokenPrice(input: 1, cached: 0.1, output: 4),
                 tokens: count(1_000_000_000, 10_000_000_000, 250_000_000), dollars: 1000 + 1000 + 1000),
        ]
        for c in cases {
            XCTAssertEqual(c.price.cost(c.tokens), c.dollars, accuracy: 1e-9, c.name)
        }
    }

    func testDaysAndMonths() {
        let prices = ["claude": TokenPrice(input: 3, cached: 0.3, output: 15), "codex": TokenPrice(input: 1, output: 10)]
        let today = LocalDay.number(year: 2026, month: 12, day: 2)
        let first = LocalDay.number(year: 2026, month: 12, day: 1)
        let lastMonth = LocalDay.number(year: 2026, month: 11, day: 30)
        var history = TokenHistory()
        history.days[today] = DayTokens(agents: ["claude": count(1_000_000, 0, 0), "codex": count(0, 0, 100_000),
                                                  "gemini": count(9_000_000, 0, 9_000_000)])
        history.days[first] = DayTokens(agents: ["claude": count(0, 10_000_000, 0)])
        history.days[lastMonth] = DayTokens(agents: ["claude": count(0, 0, 1_000_000)])

        struct Case { let name: String; let day: DayTokens; let prices: [String: TokenPrice]; let dollars: Double }
        let cases = [
            Case(name: "each priced agent at its prices, an unpriced one left out", day: history.on(today), prices: prices,
                 dollars: 3 + 1),
            Case(name: "an agent priced that used nothing", day: DayTokens(agents: ["claude": count(1_000_000, 0, 0)]),
                 prices: prices, dollars: 3),
            Case(name: "no prices at all", day: history.on(today), prices: [:], dollars: 0),
            Case(name: "a price for an agent deskdash does not count", day: history.on(today),
                 prices: ["someone": TokenPrice(input: 100)], dollars: 0),
            Case(name: "an empty day", day: DayTokens(), prices: prices, dollars: 0),
        ]
        for c in cases {
            XCTAssertEqual(TokenCost.cost(c.day, prices: c.prices), c.dollars, accuracy: 1e-9, c.name)
        }

        // Months by the calendar: 1 December starts one; 30 November is the month before.
        let starts: [(Int, Int, Int, Int)] = [(2026, 12, 2, 1), (2026, 12, 1, 1), (2026, 11, 30, 1), (2024, 2, 29, 1),
                                              (2027, 1, 1, 1), (2026, 3, 31, 1)]
        for (y, m, d, expected) in starts {
            let day = LocalDay.number(year: y, month: m, day: d)
            XCTAssertEqual(LocalDay.civil(TokenCost.monthStart(day)).day, expected)
            XCTAssertEqual(LocalDay.civil(TokenCost.monthStart(day)).month, m)
            XCTAssertEqual(LocalDay.civil(TokenCost.monthStart(day)).year, y)
        }

        let estimate = TokenCost.estimate(history, today: today, prices: prices)!
        XCTAssertEqual(estimate.today, 4, accuracy: 1e-9)
        XCTAssertEqual(estimate.month, 4 + 3, accuracy: 1e-9)  // 1 and 2 December; not 30 November
        XCTAssertEqual(estimate.agents, ["claude", "codex"])
        XCTAssertEqual(TokenCost.estimate(history, today: first, prices: prices)!.month, 3, accuracy: 1e-9)
        XCTAssertNil(TokenCost.estimate(history, today: today, prices: [:]))
    }

    /// `tokens.prices` as config.json gives it (JSON5), and a feed without `cost` from an older feeder.
    func testConfigAndFeed() throws {
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        let config = try decoder.decode(Config.self, from: Data("""
            { tokens: { prices: { claude: { input: 3, cached: 0.3, output: 15 }, codex: { output: 10 }, }, } }  // JSON5
            """.utf8))
        XCTAssertEqual(config.tokens.prices["claude"], TokenPrice(input: 3, cached: 0.3, output: 15))
        XCTAssertEqual(config.tokens.prices["codex"], TokenPrice(output: 10))
        XCTAssertEqual(config.tokens.claude, Config().tokens.claude)  // the rest keep their defaults
        XCTAssertEqual(try decoder.decode(Config.self, from: Data("{}".utf8)).tokens.prices, [:])

        let old = #"{"today":1,"byAgent":{},"week":1,"month":1,"allTime":1,"streak":0,"days":[],"todayWeekday":3,"weekStart":0}"#
        XCTAssertNil(try JSONDecoder().decode(WidgetFeed.Tokens.self, from: Data(old.utf8)).cost)
        var tokens = try JSONDecoder().decode(WidgetFeed.Tokens.self, from: Data(old.utf8))
        tokens.cost = .init(today: 1.5, month: 30, agents: ["claude"])
        XCTAssertEqual(try JSONDecoder().decode(WidgetFeed.Tokens.self, from: JSONEncoder().encode(tokens)), tokens)
    }
}

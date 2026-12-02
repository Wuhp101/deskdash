import Foundation

// Money beside tokens (docs/widgets-plan.md, design decision 3; docs/token-prices.md): with `tokens.prices` set in
// config.json, what the tokens counted would cost at those prices, for the tokens widget to show under the counts.
// Off by default, and no prices are built in: a subscription does not bill by token, and a price table shipped in
// code goes stale without anyone noticing. It is an estimate of the counts deskdash keeps (per agent and day, not per
// model), at the user's own prices.

/// One agent's prices: US dollars per million tokens of each kind deskdash counts (`TokenCount`). A price left out
/// counts as 0.
struct TokenPrice: Codable, Equatable, Sendable {
    /// New input, which for Claude Code includes what was written to the prompt cache.
    var input = 0.0
    /// Input read back from the prompt cache.
    var cached = 0.0
    /// What the model wrote, reasoning included.
    var output = 0.0

    init(input: Double = 0, cached: Double = 0, output: Double = 0) {
        (self.input, self.cached, self.output) = (input, cached, output)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        input = try c.get(.input, 0)
        cached = try c.get(.cached, 0)
        output = try c.get(.output, 0)
    }

    /// What these tokens cost at these prices, in dollars.
    func cost(_ t: TokenCount) -> Double {
        (Double(t.input) * input + Double(t.cached) * cached + Double(t.output) * output) / 1_000_000
    }
}

enum TokenCost {
    /// One day's cost: each priced agent's tokens at its prices. Agents without prices add nothing.
    static func cost(_ day: DayTokens, prices: [String: TokenPrice]) -> Double {
        day.agents.reduce(0) { sum, item in sum + (prices[item.key]?.cost(item.value) ?? 0) }
    }

    /// The first day of `day`'s calendar month.
    static func monthStart(_ day: Int) -> Int {
        let c = LocalDay.civil(day)
        return LocalDay.number(year: c.year, month: c.month, day: 1)
    }

    /// Today's and this calendar month's cost, for the feed; nil without any prices.
    static func estimate(_ history: TokenHistory, today: Int, prices: [String: TokenPrice]) -> WidgetFeed.Tokens.Cost? {
        guard !prices.isEmpty else { return nil }
        let month = (monthStart(today)...today).reduce(0) { $0 + cost(history.on($1), prices: prices) }
        return .init(today: cost(history.on(today), prices: prices), month: month, agents: prices.keys.sorted())
    }
}

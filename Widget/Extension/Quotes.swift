import Foundation

// Prices for the symbols a widget's settings name (stocks, funds, currencies, crypto: "2039.HK, AAPL, BTC-USD"), from
// Yahoo Finance's public chart data, which needs no account or key. Only the symbols are sent. Each symbol is fetched
// at most once a minute, whichever widget asks, and kept in the extension's defaults between timelines.

enum Quotes {
    private static let defaults = UserDefaults.standard
    private static let fresh: TimeInterval = 60

    /// "2039.HK, aapl ;BTC-USD" → ["2039.HK", "AAPL", "BTC-USD"]
    static func symbols(_ text: String?) -> [String] {
        (text ?? "").split { ",;，；、 \n".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
            .filter { !$0.isEmpty }
    }

    static func fetch(_ symbols: [String]) async -> [WidgetFeed.Market] {
        await withTaskGroup(of: (Int, WidgetFeed.Market?).self) { group in
            for (i, symbol) in symbols.prefix(8).enumerated() {
                group.addTask { (i, await quote(symbol)) }
            }
            var found: [(Int, WidgetFeed.Market)] = []
            for await (i, market) in group { if let market { found.append((i, market)) } }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func quote(_ symbol: String) async -> WidgetFeed.Market? {
        let key = "quote." + symbol
        let (encoder, decoder) = WidgetFeed.coder()
        if let data = defaults.data(forKey: key), let cached = try? decoder.decode(Cached.self, from: data),
           Date().timeIntervalSince(cached.at) < fresh {
            return cached.market
        }
        let fetched = await download(symbol)
        if let fetched, let data = try? encoder.encode(Cached(at: Date(), market: fetched)) {
            defaults.set(data, forKey: key)
        }
        // Offline, the last price known is better than none.
        if fetched == nil, let data = defaults.data(forKey: key), let cached = try? decoder.decode(Cached.self, from: data) {
            return cached.market
        }
        return fetched
    }

    private struct Cached: Codable {
        let at: Date
        let market: WidgetFeed.Market
    }

    private static func download(_ symbol: String) async -> WidgetFeed.Market? {
        guard let escaped = symbol.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(escaped)?range=1d&interval=5m")
        else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Mozilla/5.0 (Macintosh)", forHTTPHeaderField: "User-Agent")  // it refuses an empty one
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let chart = root["chart"] as? [String: Any],
              let result = (chart["result"] as? [[String: Any]])?.first,
              let meta = result["meta"] as? [String: Any],
              let price = (meta["regularMarketPrice"] as? NSNumber)?.doubleValue
        else { return nil }
        let previous = (meta["chartPreviousClose"] as? NSNumber ?? meta["previousClose"] as? NSNumber)?.doubleValue
        let closes = ((result["indicators"] as? [String: Any])?["quote"] as? [[String: Any]])?.first?["close"] as? [Any] ?? []
        let spark = closes.compactMap { ($0 as? NSNumber)?.doubleValue }
        return WidgetFeed.Market(symbol: symbol, price: price, change: previous.map { $0 > 0 ? price / $0 - 1 : 0 } ?? 0,
                                 funding: nil, spark: spark.isEmpty ? [price] : spark,
                                 name: (meta["shortName"] as? String)?.trimmingCharacters(in: .whitespaces),
                                 currency: meta["currency"] as? String)
    }
}

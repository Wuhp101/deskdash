import Foundation

// Prices for the symbols a widget's settings name (stocks, funds, currencies, crypto: "2039.HK, AAPL, BTC-USD"), each
// from the source QuoteSources (WidgetFeed.swift) picks: crypto pairs from Hyperliquid, US stocks from Finnhub with the
// person's own key, the rest from Yahoo Finance only when they turned it on (experimental). Only the symbols, and the
// key to Finnhub, are sent. Each symbol is fetched at most once a minute, whichever widget asks, and kept in the
// extension's defaults between timelines.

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
        let allowed = QuoteSources.read().sources(symbol).map(\.rawValue)
        let (encoder, decoder) = WidgetFeed.coder()
        // A price kept from a source still allowed: one from Yahoo is dropped once Yahoo is turned off.
        var kept = defaults.data(forKey: key).flatMap { try? decoder.decode(Cached.self, from: $0) }
        if let k = kept, !allowed.contains(k.source ?? "") {
            defaults.removeObject(forKey: key)
            kept = nil
        }
        if let kept, Date().timeIntervalSince(kept.at) < fresh { return kept.market }
        guard let (fetched, source) = await download(symbol) else {
            return kept?.market  // offline, the last price known is better than none
        }
        if let data = try? encoder.encode(Cached(at: Date(), market: fetched, source: source.rawValue)) {
            defaults.set(data, forKey: key)
        }
        return fetched
    }

    private struct Cached: Codable {
        let at: Date
        let market: WidgetFeed.Market
        /// Where it came from (QuoteSources.Source); nil in prices kept before there was a choice, which were Yahoo's.
        var source: String?
    }

    /// Why the widgets show no price for some of `symbols`, for the markets page's empty state; nil when every one
    /// has a source to ask.
    static func note(_ symbols: [String]) -> String? {
        let sources = QuoteSources.read()
        let missing = Set(symbols.compactMap(sources.missing))
        if missing.contains(.finnhubKey) { return Words.t("US stocks need your own free Finnhub key: click to add it.") }
        if missing.contains(.yahooOff) { return Words.t("These symbols need Yahoo Finance (experimental): click to turn it on.") }
        return nil
    }

    private static func download(_ symbol: String) async -> (WidgetFeed.Market, QuoteSources.Source)? {
        let sources = QuoteSources.read()
        for source in sources.sources(symbol) {
            let found: WidgetFeed.Market?
            switch source {
            case .hyperliquid: found = await Hyperliquid.market(symbol, coin: QuoteSources.route(symbol)?.name ?? symbol)
            case .finnhub:
                found = await Finnhub.market(symbol, name: QuoteSources.route(symbol)?.name ?? symbol,
                                             key: (sources.finnhubKey ?? "").trimmingCharacters(in: .whitespaces))
            case .yahoo: found = await yahoo(symbol)
            }
            if let found { return (found, source) }
        }
        return nil
    }

    /// Yahoo Finance's chart data: unofficial, experimental, asked only when the person turned it on.
    private static func yahoo(_ symbol: String) async -> WidgetFeed.Market? {
        guard let escaped = symbol.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(escaped)?range=1d&interval=5m")
        else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Mozilla/5.0 (Macintosh)", forHTTPHeaderField: "User-Agent")  // it refuses an empty one
        guard let (data, _) = try? await ProviderRequest.yahoo.data(for: request),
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

/// Hyperliquid's public info API (no key), as the dock screen's markets use it (Sources/deskdash/Markets.swift): the
/// price, the day's change and funding from every perp's context, read once for all symbols asked within 30 s, and the
/// last 24 hours in 1-hour candles for the line.
enum Hyperliquid {
    private static let url = URL(string: "https://api.hyperliquid.xyz/info")!

    static func market(_ symbol: String, coin: String) async -> WidgetFeed.Market? {
        guard let ctx = await Contexts.shared.ctx(coin), let price = ctx.price else { return nil }
        let change = ctx.prev.map { $0 > 0 ? price / $0 - 1 : 0 } ?? 0
        let spark = await candles(coin)
        return WidgetFeed.Market(symbol: symbol, price: price, change: change, funding: ctx.funding,
                                 spark: spark.isEmpty ? [price] : spark, name: nil, currency: "USD")
    }

    struct Ctx: Sendable { let price: Double?; let prev: Double?; let funding: Double? }

    /// Every perp's context, kept 30 s, so several crypto symbols cost one request.
    actor Contexts {
        static let shared = Contexts()
        private var at = Date.distantPast
        private var all: [String: Ctx] = [:]

        func ctx(_ coin: String) async -> Ctx? {
            if Date().timeIntervalSince(at) > 30 {
                if let fresh = await Hyperliquid.contexts() { all = fresh; at = Date() }
            }
            // Names are case-sensitive there (kPEPE); symbols arrive upper case.
            return all[coin] ?? all.first { $0.key.uppercased() == coin.uppercased() }?.value
        }
    }

    static func contexts() async -> [String: Ctx]? {
        guard let data = await post(["type": "metaAndAssetCtxs"]),
              let root = try? JSONSerialization.jsonObject(with: data) as? [Any], root.count >= 2,
              let universe = (root[0] as? [String: Any])?["universe"] as? [[String: Any]],
              let ctxs = root[1] as? [[String: Any]]
        else { return nil }
        func number(_ any: Any?) -> Double? { (any as? String).flatMap(Double.init) }
        var out: [String: Ctx] = [:]
        for (asset, ctx) in zip(universe, ctxs) {
            guard let name = asset["name"] as? String else { continue }
            out[name] = Ctx(price: number(ctx["midPx"]) ?? number(ctx["markPx"]), prev: number(ctx["prevDayPx"]),
                            funding: number(ctx["funding"]))
        }
        return out
    }

    private static func candles(_ coin: String) async -> [Double] {
        let end = Date()
        let ms = { (d: Date) in Int(d.timeIntervalSince1970 * 1000) }
        guard let data = await post(["type": "candleSnapshot",
                                     "req": ["coin": coin, "interval": "1h", "startTime": ms(end - 24 * 3600),
                                             "endTime": ms(end)]]),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return rows.compactMap { ($0["c"] as? String).flatMap(Double.init) }
    }

    private static func post(_ body: [String: Any]) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await ProviderRequest.hyperliquid.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return data
    }
}

/// Finnhub's quote for a US stock, with the person's own free key (personal use, as its terms allow), and the
/// company's name and currency from its profile, kept a week. The line runs through the points the free quote has:
/// the previous close, today's open, now.
enum Finnhub {
    static func market(_ symbol: String, name ticker: String, key: String) async -> WidgetFeed.Market? {
        guard !key.isEmpty,
              let quote = await get("quote", ticker, key),
              let price = (quote["c"] as? NSNumber)?.doubleValue, price > 0  // an unknown symbol comes back as zeros
        else { return nil }
        let previous = (quote["pc"] as? NSNumber)?.doubleValue ?? 0
        let open = (quote["o"] as? NSNumber)?.doubleValue ?? 0
        let spark = [previous, open, price].filter { $0 > 0 }
        let profile = await profile(ticker, key)
        return WidgetFeed.Market(symbol: symbol, price: price, change: previous > 0 ? price / previous - 1 : 0,
                                 funding: nil, spark: spark, name: profile?.name, currency: profile?.currency ?? "USD")
    }

    private struct Profile: Codable { let name: String?; let currency: String?; let at: Date }

    private static func profile(_ ticker: String, _ key: String) async -> Profile? {
        let defaultsKey = "finnhub.profile." + ticker
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let kept = try? JSONDecoder().decode(Profile.self, from: data), Date().timeIntervalSince(kept.at) < 7 * 86400 {
            return kept
        }
        guard let json = await get("stock/profile2", ticker, key) else { return nil }
        let profile = Profile(name: (json["name"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                              currency: json["currency"] as? String, at: Date())
        if let data = try? JSONEncoder().encode(profile) { UserDefaults.standard.set(data, forKey: defaultsKey) }
        return profile
    }

    private static func get(_ path: String, _ ticker: String, _ key: String) async -> [String: Any]? {
        var parts = URLComponents(string: "https://finnhub.io/api/v1/" + path)!
        parts.queryItems = [URLQueryItem(name: "symbol", value: ticker)]
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue(key, forHTTPHeaderField: "X-Finnhub-Token")  // in a header, so it stays out of URLs and logs
        guard let (data, response) = try? await ProviderRequest.finnhub.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

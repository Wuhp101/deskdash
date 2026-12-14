import Foundation

// Made-up numbers for the widget gallery's preview and for Widget/snapshot.swift, like the dashboard's own demo.

extension WidgetFeed {
    static func demo(_ now: Date) -> WidgetFeed {
        var f = WidgetFeed()
        f.written = now
        f.set(language: Words.language)
        f.pages = ["clock", "music", "agents", "limits", "tokens", "system", "markets", "macs"]
        f.weather = .init(place: "", temperature: 24, humidity: 58, code: 2, isDay: true, symbol: "cloud.sun.fill",
                          high: 27, low: 21, rainChance: 20)
        let wave: (Int, Double, Double) -> [Double?] = { n, base, amp in
            (0..<n).map { i in base + amp * max(0, sin(Double(i) / 6)) * (i > 35 && i < 48 ? 3 : 0.4) }
        }
        f.system = .init(cpu: 0.23, cores: 12, load: 2.4, temperature: 51, thermal: 0, memoryUsed: 13.4e9,
                         memoryTotal: 24e9, pressure: 1, swapUsed: 0, download: 1.2e6, upload: 310e3, diskRead: 18e6,
                         diskWrite: 3.1e6,
                         volumes: [.init(name: "Macintosh HD", isInternal: true, total: 494e9, free: 257e9),
                                   .init(name: "Archive", isInternal: false, total: 2e12, free: 380e9)],
                         cpuHistory: wave(60, 0.1, 0.2), memoryHistory: (0..<60).map { 0.54 + Double($0) * 0.0003 },
                         temperatureHistory: wave(60, 45, 8),
                         top: [.init(name: "swift-frontend", cpu: 0.31), .init(name: "Safari", cpu: 0.06),
                               .init(name: "WindowServer", cpu: 0.03)])
        f.system?.gpu = 0.18
        f.system?.diskReadHistory = wave(60, 1e6, 9e6)
        f.system?.diskWriteHistory = wave(60, 2e5, 1.5e6)
        f.battery = .init(level: 0.82, charging: false, onPower: false, minutesLeft: 312, lowPower: false)
        f.track = .init(player: "Spotify", title: "Slow Current", artist: "The Quiet Engines", album: "Harbor Lines",
                        duration: 243, playing: true, position: 97, at: now, cover: nil)
        f.sessions = [
            .init(kind: "claude", name: "Fix the flaky login test", project: "web-app", state: "waiting", since: now - 60,
                  detail: "permission prompt"),
            .init(kind: "codex", name: "Move the API to v2", project: "api-server", state: "working", since: now - 840,
                  detail: "Bash"),
            .init(kind: "claude", name: "Write the release notes", project: "docs", state: "done", since: now - 240, detail: nil),
        ]
        f.limits = [
            .init(kind: "claude", plan: "max", session: .init(used: 38, resetsAt: now + 6120, length: 5 * 3600),
                  week: .init(used: 69, resetsAt: now + 3.3 * 86400, length: 7 * 86400), updated: now - 40),
            .init(kind: "codex", plan: "plus", session: .init(used: 12, resetsAt: now + 11100, length: 5 * 3600),
                  week: .init(used: 30, resetsAt: now + 3.9 * 86400, length: 7 * 86400), updated: now - 900),
        ]
        // The same two plans as meters, and one meter of each kind as files in meters/ would give them.
        f.meters = MeterList(f.limits.flatMap { Meter.adapt($0) } + [
            Meter(id: "gemini", name: "Gemini", label: Words.t("Requests today"), kind: .window, value: 63,
                  unit: "%", resetsAt: now + 5.2 * 3600, windowSeconds: 86400, updatedAt: now - 120),
            Meter(id: "openrouter", name: "OpenRouter", label: Words.t("Credits"), kind: .balance, value: 12.4,
                  limit: 50, unit: "USD", updatedAt: now - 300),
            Meter(id: "api-spend", name: "Anthropic API", label: Words.t("This month"), kind: .budget, value: 31.2,
                  limit: 100, unit: "USD", resetsAt: now + 12 * 86400, windowSeconds: 30 * 86400, updatedAt: now - 600),
        ])
        var seed: UInt64 = 7
        let days: [Int] = (0..<140).map { i in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let r = Double(seed >> 33) / Double(1 << 31)
            return Int((0.3 + Double(i) / 140) * 160e6 * (r < 0.15 ? 0 : r))
        }
        f.tokens = .init(today: 208e6.int, byAgent: ["claude": 142e6.int, "codex": 46.3e6.int, "gemini": 19.7e6.int],
                         week: 725e6.int, month: 2.76e9.int, allTime: 19.6e9.int, streak: 4, days: days,
                         todayWeekday: Calendar.current.component(.weekday, from: now) - 1, weekStart: 0)
        let spark: (Double) -> [Double] = { base in (0..<48).map { base * (1 + 0.01 * sin(Double($0) / 3) - 0.0002 * Double($0)) } }
        f.markets = [.init(symbol: "BTC", price: 85548, change: -0.0057, funding: 0.0001, spark: spark(85548)),
                     .init(symbol: "ETH", price: 2724.0, change: -0.0073, funding: nil, spark: spark(2724)),
                     .init(symbol: "SOL", price: 116.80, change: 0.0155, funding: nil, spark: spark(116.8).reversed())]
        f.remotes = Array(demoMacs(now).prefix(2))
        return f
    }

    /// Made-up other Macs for the Macs page: the first two are the gallery's (one online, one offline for six
    /// minutes); the snapshot tool's `--macs N` takes the first N.
    static func demoMacs(_ now: Date) -> [RemoteStatus] {
        func system(cpu: Double, gpu: Double?, temp: Double?, memory: Double, total: Double, disk: Double, seed: Double)
            -> WidgetFeed.System {
            let cpuHistory: [Double?] = (0..<60).map { i in min(1, max(0, cpu + 0.12 * sin(Double(i) / 5 + seed) - 0.05)) }
            return .init(cpu: cpu, cores: 12, load: cpu * 12, temperature: temp, thermal: 0, memoryUsed: memory * total,
                         memoryTotal: total, pressure: memory > 0.85 ? 2 : 1, swapUsed: 0, download: 2.1e5, upload: 4e4,
                         diskRead: 1e6, diskWrite: 2e5,
                         volumes: [.init(name: "Macintosh HD", isInternal: true, total: 1e12, free: (1 - disk) * 1e12)],
                         cpuHistory: cpuHistory, memoryHistory: (0..<60).map { _ in memory }, temperatureHistory: [],
                         top: [], gpu: gpu)
        }
        func tokens(_ today: Double) -> RemoteStatus.Tokens {
            .init(today: Int(today), week: Int(today * 5.5), byAgent: ["claude": Int(today * 0.7), "codex": Int(today * 0.3)],
                  weekByAgent: [:])
        }
        return [
            RemoteStatus(id: "demo-studio", name: "Studio Mac", written: now - 25, every: 60,
                         system: system(cpu: 0.64, gpu: 0.41, temp: 67, memory: 0.71, total: 64e9, disk: 0.58, seed: 0),
                         agents: .init(waiting: 1, working: 3, done: 1, idle: 4),
                         models: [.init(provider: .studio, sampled: now - 26, available: 4, loaded: 1)], tokens: tokens(312e6)),
            RemoteStatus(id: "demo-office", name: "Office iMac", written: now - 6 * 60, every: 60,
                         system: system(cpu: 0.08, gpu: 0.02, temp: 44, memory: 0.52, total: 24e9, disk: 0.81, seed: 2),
                         agents: .init(working: 1, idle: 2), tokens: tokens(41e6)),
            RemoteStatus(id: "demo-mini", name: "Mac mini", written: now - 50, every: 60,
                         system: system(cpu: 0.12, gpu: 0.05, temp: 41, memory: 0.38, total: 16e9, disk: 0.93, seed: 4),
                         agents: .init(idle: 1), tokens: tokens(0)),
            RemoteStatus(id: "demo-air", name: "MacBook Air", written: now - 140, every: 300,
                         system: system(cpu: 0.27, gpu: nil, temp: nil, memory: 0.88, total: 16e9, disk: 0.44, seed: 1),
                         battery: .init(level: 0.46, charging: false, onPower: false, minutesLeft: 220, lowPower: false),
                         agents: .init(waiting: 2), tokens: tokens(8.4e6)),
        ]
    }
}

private extension Double {
    var int: Int { Int(self) }
}

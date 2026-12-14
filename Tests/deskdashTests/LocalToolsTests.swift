import XCTest
@testable import deskdash

final class LocalToolsTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1000)

    func testEvidenceIsProviderSpecific() throws {
        let cases: [(ModelProvider, String, Int?, Int?, Int?, Int?)] = [
            (.ollama, #"{"models":[]}"#, nil, 0, nil, nil),
            (.ollama, #"{"models":[{"name":"example"},{"name":"example"}]}"#, nil, 1, nil, nil),
            (.studio, #"{"models":[{"key":"a","loaded_instances":[]},{"key":"b","loaded_instances":[{"id":"1"},{"id":"2"}]}]}"#, 2, 1, nil, nil),
            (.llama, "# HELP requests\nllamacpp:requests_processing 2.0\n", nil, nil, 2, nil),
            (.custom, #"{"timestamp":910,"generating":0}"#, nil, nil, nil, 0),
            (.custom, #"{"timestamp":999,"generating":1}"#, nil, nil, nil, 1)
        ]
        for (kind, raw, available, loaded, processing, generating) in cases {
            let sample = try LocalTool(kind).parse(Data(raw.utf8), now: now)
            XCTAssertEqual(sample.available, available)
            XCTAssertEqual(sample.loaded, loaded)
            XCTAssertEqual(sample.processing, processing)
            XCTAssertEqual(sample.generating, generating)
            XCTAssertTrue(sample.current(now))
            XCTAssertFalse(sample.current(now + 91))
        }
    }

    func testRefuseUnknownAndStaleEvidence() {
        let cases: [(ModelProvider, String)] = [
            (.ollama, "{}"), (.ollama, #"{"models":[{"name":""}]}"#),
            (.ollama, #"{"models":[{"name":"  "}]}"#),
            (.studio, #"{"models":[{"key":"a"}]}"#),
            (.studio, #"{"models":[{"key":" ","loaded_instances":[]}]}"#),
            (.studio, #"{"models":[{"key":"a","loaded_instances":[{"id":" "}]}]}"#),
            (.llama, "llamacpp:requests_processing -2"), (.llama, "llamacpp:requests_processing 2.1"),
            (.llama, "llamacpp:requests_processing 0\nllamacpp:requests_processing 1"),
            (.llama, "llamacpp:requests_processing NaN"),
            (.custom, #"{"timestamp":1001,"generating":1}"#),
            (.custom, #"{"timestamp":909,"generating":0}"#),
            (.custom, #"{"timestamp":999,"generating":-1}"#)
        ]
        for (kind, raw) in cases {
            XCTAssertThrowsError(try LocalTool(kind).parse(Data(raw.utf8), now: now), raw)
        }
        XCTAssertThrowsError(try LocalTool(.custom).parse(Data(repeating: 32, count: 524289), now: now))
    }

    func testRemoteModelsRespectCapabilitiesAndObservationTime() throws {
        let valid = ModelSample(provider: .studio, sampled: now, loaded: 2)
        let (encoder, decoder) = RemoteStatus.coder()
        func decode(_ samples: [ModelSample]) throws -> RemoteStatus {
            let mac = RemoteStatus(id: "example", name: "Sample", written: now, models: samples)
            return try decoder.decode(RemoteStatus.self, from: encoder.encode(mac))
        }
        for rejected in [
            ModelSample(provider: .ollama, sampled: now, loaded: 1, generating: 1),
            ModelSample(provider: .studio, sampled: now, available: 0, loaded: 1),
            ModelSample(provider: .llama, sampled: now, processing: -1),
            ModelSample(provider: .custom, sampled: now, generating: 1_000_001),
            ModelSample(provider: .custom, sampled: now),
            ModelSample(provider: .custom, sampled: now + 20, processing: 2)
        ] {
            XCTAssertEqual(try decode([rejected, valid]).models, [valid])
            XCTAssertNil(try decode([rejected]).models)
        }
        XCTAssertEqual(try decode(Array(repeating: valid, count: 9)).models?.count, 8)
        let raw = #"{"name":"Sample","written":1000000,"models":[{"provider":"unknown"},{"provider":"Ollama","sampled":1000000,"loaded":0}]}"#
        XCTAssertEqual(try decoder.decode(RemoteStatus.self, from: Data(raw.utf8)).models?.first?.loaded, 0)
    }

    func testNoImplicitProbes() throws {
        XCTAssertTrue(try JSONDecoder().decode(Config.Agents.self, from: Data("{}".utf8)).localTools.isEmpty)
        for kind in ModelProvider.allCases {
            var tool = LocalTool(kind)
            XCTAssertFalse(tool.enabled)
            XCTAssertFalse(tool.share)
            XCTAssertEqual(tool.url?.host, "127.0.0.1")
            XCTAssertEqual(tool.url?.path, kind.path)
            for port in [-1, 0, 80, 1023, 65536] {
                tool.port = port
                XCTAssertNil(tool.url)
            }
        }
    }

    func testOnlyCurrentConsentedCountsLeaveTheMac() throws {
        var tool = LocalTool(.ollama)
        tool.enabled = true
        tool.alias = "private-alias"
        let sample = try tool.parse(Data(#"{"models":[{"name":"private-model"}]}"#.utf8), now: now)
        var reading = LocalTool.Reading(id: tool.id, provider: tool.provider, port: tool.port, sample: sample)
        func shared(_ age: TimeInterval = 0) -> [ModelSample]? {
            LocalTool.shared([tool], [reading], at: now + age)
        }
        XCTAssertNil(shared())
        tool.share = true
        XCTAssertEqual(shared(), [sample])
        XCTAssertNil(shared(91))
        let mac = RemoteStatus(id: "demo", name: "Example", written: now, models: shared())
        let data = try mac.encodedReport(delivery: .direct)
        let text = String(decoding: data, as: UTF8.self)
        for key in ["private-", "11434", tool.id.uuidString] { XCTAssertFalse(text.contains(key)) }
        XCTAssertEqual(try RemoteStatus.coder().1.decode(RemoteStatus.self, from: data).models, [sample])
        var config = Config.Share()
        config.activity = false
        XCTAssertNil(config.outgoing(mac).models)
        tool.enabled = false
        XCTAssertNil(shared())
        tool.enabled = true
        reading.failure = .unreachable
        XCTAssertNil(shared())
        reading.failure = nil
        tool.port += 1
        XCTAssertNil(shared())
    }
}

extension LocalToolsTests {
    func testPartialAndInvalidCustomSamples() throws {
        let tool = LocalTool(.custom)
        for (json, expected) in [
            (#"{"timestamp":999,"available":3,"loaded":0}"#, true),
            (#"{"timestamp":999,"processing":0}"#, true),
            (#"{"timestamp":999,"processing":1,"generating":0}"#, true),
            (#"{"timestamp":999,"available":1,"loaded":2}"#, false),
            (#"{"timestamp":999,"processing":-1,"generating":1}"#, false),
            (#"{"timestamp":999,"loaded":1000001}"#, false),
            (#"{"timestamp":999,"processing":1.5}"#, false),
            (#"{"timestamp":999}"#, false)
        ] {
            let sample = try? tool.parse(Data(json.utf8), now: now)
            XCTAssertEqual(sample != nil, expected, json)
            if !json.contains("generating") { XCTAssertNil(sample?.generating) }
        }
    }

    func testConsentIsPerCountAndCompatibleWithOlderTools() throws {
        var tool = LocalTool(.custom)
        tool.enabled = true
        tool.share = true
        let raw = #"{"timestamp":999,"available":3,"loaded":2,"processing":1,"generating":0}"#
        let sample = try tool.parse(Data(raw.utf8), now: now)
        let reading = LocalTool.Reading(id: tool.id, provider: tool.provider, port: tool.port, sample: sample)
        let initial = tool.probeConfiguration
        let old = try XCTUnwrap(LocalTool.shared([tool], [reading], at: now)?.first)
        XCTAssertEqual(old, ModelSample(provider: .custom, sampled: now - 1, generating: 0))
        for mask in 0..<16 {
            for (i, field) in LocalTool.Count.allCases.enumerated() {
                tool[sharing: field] = mask & (1 << i) != 0
            }
            let restored = try JSONDecoder().decode(LocalTool.self, from: JSONEncoder().encode(tool))
            XCTAssertFalse(restored.share)
            XCTAssertEqual(initial, restored.probeConfiguration)
            let row = LocalTool.shared([restored], [reading], at: now)?.first
            XCTAssertEqual(row == nil, mask == 0)
            XCTAssertEqual(row?.available, mask & 1 == 0 ? nil : 3)
            XCTAssertEqual(row?.loaded, mask & 2 == 0 ? nil : 2)
            XCTAssertEqual(row?.processing, mask & 4 == 0 ? nil : 1)
            XCTAssertEqual(row?.generating, mask & 8 == 0 ? nil : 0)
        }
        var missing = reading
        missing.sample = ModelSample(provider: .custom, sampled: now, loaded: 1)
        tool.sharedCounts = ["processing"]
        XCTAssertNil(LocalTool.shared([tool], [missing], at: now))
        missing.sample = ModelSample(provider: .llama, sampled: now, processing: 1)
        XCTAssertNil(LocalTool.shared([tool], [missing], at: now))
    }

    func testLivePublicationOnlyWithActiveConsent() {
        for (enabled, share, activity, interval) in [
            (true, true, true, 60.0), (false, true, true, 300.0),
            (true, false, true, 300.0), (true, true, false, 300.0)
        ] {
            var tool = LocalTool(.studio)
            tool.enabled = enabled
            tool[sharing: .loaded] = share
            var config = Config()
            config.share.activity = activity
            config.agents.localTools = [tool]
            XCTAssertEqual(PublicationSchedule.interval(slow: true, config: config), interval)
            XCTAssertEqual(PublicationSchedule.interval(slow: false, config: config), 60)
            config.share.publish = false
            XCTAssertEqual(PublicationSchedule.interval(slow: true, config: config), 300)
        }
    }
}

extension LocalToolsTests {
    func testCustomSourceReplaysRespectSourceTime() throws {
        let source = LocalTool(.custom)
        let previous = ModelSample(provider: .custom, sampled: now - 5, generating: 2)
        for (stamp, count, accepted) in [(994, 2, false), (994, 0, false), (995, 1, false),
                                          (995, 2, true), (996, 0, true), (1001, 1, false)] {
            let raw = #"{"timestamp":\#(stamp),"generating":\#(count)}"#
            let sample = try? source.parse(Data(raw.utf8), now: now, previous: previous)
            XCTAssertEqual(sample != nil, accepted, raw)
            if accepted { XCTAssertEqual(sample?.sampled, Date(timeIntervalSince1970: Double(stamp))) }
        }
        let future = ModelSample(provider: .custom, sampled: now + 300, generating: 1)
        let current = try source.parse(Data(#"{"timestamp":999,"generating":0}"#.utf8), now: now, previous: future)
        XCTAssertEqual(current.generating, 0)
    }
}

extension LocalToolsTests {
    func testReportingChangesBypassTheSlowInterval() {
        var tool = LocalTool(.studio)
        tool.enabled = true
        tool[sharing: .loaded] = true
        var base = Config()
        base.agents.localTools = [tool]
        let edits: [(Bool, (inout Config) -> Void)] = [
            (false, { $0.agents.localTools[0].alias = "Sample" }),
            (false, { $0.agents.localTools.append(LocalTool(.custom)) }),
            (true, { $0.agents.localTools[0].enabled = false }),
            (true, { $0.agents.localTools[0][sharing: .loaded] = false }),
            (true, { $0.agents.localTools.removeAll() }),
            (true, { $0.share.activity = false }),
            (true, { $0.tokens.codex = "" }),
            (true, { $0.limits.claudeAccount = 2 }),
            (true, { $0.share.sessionNames = true })
        ]
        for (expected, edit) in edits {
            var next = base
            edit(&next)
            XCTAssertEqual(PublicationSchedule.needsRefresh(from: base, to: next), expected)
            XCTAssertEqual(PublicationSchedule.needsRefresh(from: next, to: base), expected)
        }
    }
}

extension LocalToolsTests {
    private func reading(_ tool: LocalTool, _ offset: Double, _ count: Int?,
                         failure: LocalTool.Failure? = nil) -> LocalTool.Reading {
        let sample = ModelSample(provider: tool.provider, sampled: now + offset,
                                 loaded: count, processing: count, generating: count)
        return .init(id: tool.id, provider: tool.provider, port: tool.port, sample: sample, failure: failure)
    }

    func testObservedZeroTransitions() {
        var tool = LocalTool(.custom)
        tool.enabled = true
        tool.alertField = .generating
        var tracker = LocalToolAlerts()
        // Sample time, observation time, measured jobs, failure, quiet hours, expected notification.
        let rows: [(Double, Double, Int?, Bool, Bool, Bool)] = [
            (0, 0, 0, false, false, false),
            (30, 30, 3, false, false, false),
            (60, 60, 2, false, false, false),
            (90, 90, 0, false, false, true),
            (90, 91, 0, false, false, false),
            (60, 92, 2, false, false, false),
            (120, 120, 0, false, false, false),
            (150, 150, 2, false, false, false),
            (180, 180, 0, false, true, false),
            (210, 210, 0, false, false, false),
            (240, 240, 1, false, false, false),
            (240, 250, 1, true, false, false),
            (270, 270, 0, false, false, false),
            (300, 300, 1, false, false, false),
            (310, 310, nil, false, false, false),
            (330, 330, 0, false, false, false),
            (360, 360, 1, false, false, false),
            (420, 420, 0, false, false, false),
            (450, 450, 1, false, false, false),
            (480, 510, 0, false, false, false),
            (520, 520, 2, false, false, false),
            (550, 550, 0, false, false, true)
        ]
        for (timestamp, observed, count, failed, quiet, expected) in rows {
            let sample = reading(tool, timestamp, count, failure: failed ? .unreachable : nil)
            let events = tracker.observe([sample], sources: [tool], at: now + observed, quiet: quiet)
            XCTAssertEqual(events, expected ? [.generating] : [], "sample \(timestamp)")
        }
    }

    func testLocalReminderScopeAndOptIn() throws {
        for (provider, fields) in [(ModelProvider.ollama, [LocalTool.Count.loaded]), (.studio, [.loaded]),
                                   (.llama, [.processing]), (.custom, [.loaded, .processing, .generating])] {
            var tool = LocalTool(provider)
            XCTAssertNil(tool.alertField)
            XCTAssertEqual(tool.alertOptions, fields)
            tool.enabled = true
            let baseline = tool
            for field in fields {
                tool.alertField = field
                XCTAssertEqual(try JSONDecoder().decode(LocalTool.self, from: JSONEncoder().encode(tool)).alertField, field)
                XCTAssertFalse(tool.publishesCounts)
                XCTAssertEqual(tool.probeConfiguration, baseline.probeConfiguration)
                var tracker = LocalToolAlerts()
                let first = reading(tool, 0, 1)
                let last = reading(tool, 30, 0)
                XCTAssertTrue(tracker.observe([first], sources: [tool], at: now, quiet: false).isEmpty)
                tracker.configure([baseline])
                XCTAssertTrue(tracker.observe([last], sources: [tool], at: now + 30, quiet: false).isEmpty)
                var second = tool
                second.id = UUID()
                let both = [tool, second]
                let active = both.map { reading($0, 60, 1) }
                let inactive = both.map { reading($0, 90, 0) }
                XCTAssertTrue(tracker.observe(active, sources: both, at: now + 60, quiet: false).isEmpty)
                XCTAssertEqual(tracker.observe(inactive, sources: both, at: now + 90, quiet: false), [field])
                tracker.configure([])
                XCTAssertTrue(tracker.observe(active, sources: both, at: now + 60, quiet: false).isEmpty)
                second.port += 1
                XCTAssertTrue(tracker.observe([reading(second, 90, 0)], sources: [second], at: now + 90, quiet: false).isEmpty)
            }
            tool.notifyOnZero = "unsupported"
            XCTAssertNil(tool.alertField)
        }
    }
}

/// The session intercepts every URL before any socket is opened. Never use an installed model.
private final class LocalModelFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let fixture = request.value(forHTTPHeaderField: "X-Test-Case")
        let path: String = switch fixture {
        case "studio": "/api/v1/models"
        case "llama": "/metrics"
        case "custom": "/deskdash/status"
        default: "/api/ps"
        }
        guard let url = request.url, url.host == "127.0.0.1", url.path == path,
              url.query == nil, url.user == nil, url.password == nil,
              request.httpMethod == "GET", request.httpBody == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil,
              request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let code: Int
        var headers = [String: String]()
        var data = Data(#"{"models":[{"name":"sample"}]}"#.utf8)
        var origin = url
        switch fixture {
        case "studio":
            code = 200
            data = Data(#"{"models":[{"key":"private-a","loaded_instances":[]},{"key":"private-b","loaded_instances":[{"id":"private-instance"}]}]}"#.utf8)
        case "llama":
            code = 200
            data = Data("llamacpp:requests_processing 2\n".utf8)
        case "custom":
            code = 200
            data = Data(#"{"timestamp":\#(Date().timeIntervalSince1970 - 2),"generating":1,"processing":3,"name":"private-model"}"#.utf8)
        case "ok": code = 200
        case "forbidden": code = 403
        case "auth": code = 401
        case "unavailable": code = 503
        case "redirect": code = 302
        case "unexpected": code = 200; origin = url.appendingPathComponent("other")
        case "declared": code = 200; headers["Content-Length"] = "524289"
        case "streamed": code = 200; data = Data(repeating: 32, count: 524289)
        case "malformed": code = 200; data = Data("{}".utf8)
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let response = HTTPURLResponse(url: origin, statusCode: code, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension LocalToolsTests {
    @MainActor
    func testIsolatedProviderTransportAndRecovery() async throws {
        var tool = LocalTool(.ollama)
        tool.enabled = true
        tool[sharing: .loaded] = true
        let cases: [(String, LocalTool.Failure?)] = [
            ("ok", nil), ("auth", .auth), ("forbidden", .auth), ("redirect", .invalid),
            ("unexpected", .invalid), ("unavailable", .unreachable), ("timeout", .unreachable),
            ("declared", .invalid), ("streamed", .invalid), ("malformed", .invalid), ("ok", nil)
        ]
        var previous: LocalTool.Reading?
        for (fixture, expected) in cases {
            let config = LocalTool.sessionConfiguration()
            XCTAssertNil(config.urlCredentialStorage)
            XCTAssertNil(config.httpCookieStorage)
            XCTAssertNil(config.urlCache)
            XCTAssertEqual(config.timeoutIntervalForResource, 4)
            config.protocolClasses = [LocalModelFixture.self]
            config.httpAdditionalHeaders = ["X-Test-Case": fixture]
            let transport = URLSession(configuration: config, delegate: ProviderRequest.NoRedirect(), delegateQueue: nil)
            defer { transport.invalidateAndCancel() }
            let result = await tool.probe(previous: previous, using: transport)
            XCTAssertEqual(result.failure, expected, fixture)
            XCTAssertEqual(result.sample?.loaded, 1, fixture)
            if expected != nil { XCTAssertEqual(result.sample, previous?.sample, fixture) }
            XCTAssertEqual(LocalTool.shared([tool], [result], at: Date()) != nil, expected == nil, fixture)
            previous = result
        }
    }
}

private actor SuspendedModelProbe {
    private var pending: [Int: CheckedContinuation<Int, Never>] = [:]
    private(set) var calls = 0
    private(set) var inheritedSample = false

    func run(_ source: LocalTool, _ previous: LocalTool.Reading?) async -> LocalTool.Reading {
        calls += 1
        let key = calls
        inheritedSample = inheritedSample || previous != nil
        // Simulate a response that ignores cancellation until the test releases it.
        let count = await withCheckedContinuation { pending[key] = $0 }
        return LocalTool.Reading(id: source.id, provider: source.provider, port: source.port,
                                 sample: ModelSample(provider: source.provider, sampled: Date(), loaded: count))
    }

    func waitForProbe(_ n: Int) async throws {
        for _ in 0..<200 {
            if calls >= n { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = try XCTUnwrap(pending[n], "Missing probe \(n)")
    }

    func finish(_ index: Int, count: Int) { pending.removeValue(forKey: index)?.resume(returning: count) }
}

extension LocalToolsTests {
    @MainActor
    func testWakeAndRevocationDiscardLateProbes() async throws {
        var source = LocalTool(.ollama)
        source.enabled = true
        source[sharing: .loaded] = true
        var cfg = Config()
        cfg.agents.localTools = [source]
        let dashboard = Dashboard(config: cfg)
        let gate = SuspendedModelProbe()
        let service = AgentsService(dash: dashboard) { await gate.run($0, $1) }
        service.reconfigure(from: cfg.agents)
        try await gate.waitForProbe(1)
        let old = try XCTUnwrap(service.probing)
        dashboard.toolReadings = [.init(id: source.id, provider: source.provider, port: source.port,
                                        sample: ModelSample(provider: source.provider, sampled: Date(), loaded: 4))]
        service.resumeTools()
        XCTAssertTrue(dashboard.toolReadings.isEmpty)
        try await gate.waitForProbe(2)
        await gate.finish(2, count: 1)
        for _ in 0..<200 where dashboard.toolReadings.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        await gate.finish(1, count: 5)
        await old.value
        let inherited = await gate.inheritedSample
        XCTAssertFalse(inherited)
        XCTAssertEqual(LocalTool.shared([source], dashboard.toolReadings, at: Date())?.first?.loaded, 1)
        service.resumeTools()
        try await gate.waitForProbe(3)
        let active = try XCTUnwrap(service.probing)
        dashboard.config.agents.localTools = []
        service.reconfigure(from: cfg.agents)
        await gate.finish(3, count: 2)
        await active.value
        XCTAssertTrue(dashboard.toolReadings.isEmpty)
        service.resumeTools()
        XCTAssertNil(service.probing)
    }
}

extension LocalToolsTests {
    @MainActor
    func testProviderResponsesOnlyPublishSelectedEvidence() async throws {
        let rows: [(ModelProvider, String, ModelProvider.Count, Int)] = [
            (.ollama, "ok", .loaded, 1), (.studio, "studio", .available, 2),
            (.studio, "studio", .loaded, 1), (.llama, "llama", .processing, 2),
            (.custom, "custom", .generating, 1)
        ]
        for (provider, fixture, field, count) in rows {
            var source = LocalTool(provider)
            source.alias = "private-alias"
            source.enabled = true
            let config = LocalTool.sessionConfiguration()
            config.protocolClasses = [LocalModelFixture.self]
            config.httpAdditionalHeaders = ["X-Test-Case": fixture]
            let transport = URLSession(configuration: config, delegate: ProviderRequest.NoRedirect(), delegateQueue: nil)
            defer { transport.invalidateAndCancel() }
            let reading = await source.probe(previous: nil, using: transport)
            let clock = Date()
            XCTAssertNil(reading.failure, fixture)
            XCTAssertNil(LocalTool.shared([source], [reading], at: clock))
            source[sharing: field] = true
            let sample = try XCTUnwrap(LocalTool.shared([source], [reading], at: clock)?.first)
            let bytes = try JSONEncoder().encode(sample)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            XCTAssertEqual(Set(fields.keys), ["provider", "sampled", field.rawValue])
            XCTAssertEqual(fields[field.rawValue] as? Int, count)
            XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("private-"))
            source[sharing: field] = false
            XCTAssertNil(LocalTool.shared([source], [reading], at: clock))
        }
    }
}

extension LocalToolsTests {
    @MainActor
    func testUnchangedProbeKeepsItsTimestampAcrossOtherSourceChanges() async throws {
        var retained = LocalTool(.custom)
        retained.enabled = true
        retained[sharing: .generating] = true
        var removed = LocalTool(.ollama)
        removed.enabled = true
        var cfg = Config()
        cfg.agents.localTools = [retained, removed]
        let dashboard = Dashboard(config: cfg)
        let sample = ModelSample(provider: .custom, sampled: now, generating: 1)
        let retainedReading = LocalTool.Reading(id: retained.id, provider: .custom, port: retained.port, sample: sample)
        let gate = SuspendedModelProbe()
        let service = AgentsService(dash: dashboard) { await gate.run($0, $1) }
        service.reconfigure(from: cfg.agents)
        try await gate.waitForProbe(2)
        let old = try XCTUnwrap(service.probing)
        dashboard.toolReadings = [retainedReading, .init(id: removed.id, provider: .ollama, port: removed.port)]
        dashboard.config.agents.localTools = [retained]
        service.reconfigure(from: cfg.agents)
        XCTAssertEqual(dashboard.toolReadings, [retainedReading])
        try await gate.waitForProbe(3)
        let inherited = await gate.inheritedSample
        XCTAssertTrue(inherited)
        let late = Data(#"{"timestamp":999,"generating":0}"#.utf8)
        XCTAssertThrowsError(try retained.parse(late, now: now + 1, previous: dashboard.toolReadings.first?.sample))
        await gate.finish(2, count: 7)
        await gate.finish(1, count: 3)
        await old.value
        XCTAssertEqual(dashboard.toolReadings, [retainedReading])
        let active = try XCTUnwrap(service.probing)
        retained.port += 1
        dashboard.config.agents.localTools = [retained]
        service.reconfigure(from: cfg.agents)
        XCTAssertTrue(dashboard.toolReadings.isEmpty)
        try await gate.waitForProbe(4)
        let changed = try XCTUnwrap(service.probing)
        dashboard.config.agents.localTools = []
        service.reconfigure(from: cfg.agents)
        await gate.finish(3, count: 1)
        await gate.finish(4, count: 1)
        await active.value
        await changed.value
        XCTAssertTrue(dashboard.toolReadings.isEmpty)
    }
}

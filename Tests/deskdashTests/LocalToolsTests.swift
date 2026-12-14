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
            (.studio, #"{"models":[{"key":"a"}]}"#),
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

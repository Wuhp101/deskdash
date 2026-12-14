import Foundation
import XCTest
@testable import deskdash

final class PrivacyDefaultsTests: XCTestCase {
    func testDefaultOutboundChoices() throws {
        for json in ["{}", #"{"music":{},"markets":{},"weather":{},"share":{}}"#] {
            let settings = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
            XCTAssertFalse(settings.music.artwork)
            XCTAssertTrue(settings.markets.symbols.isEmpty)
            XCTAssertNil(settings.weather.coordinates)
            XCTAssertTrue(settings.telegram.channels.isEmpty)
            XCTAssertFalse(settings.share.sessionNames)
            XCTAssertTrue(settings.share.folder.isEmpty)
        }
    }

    func testExplicitChoicesSurviveUpgrade() throws {
        let json = #"{"music":{"artwork":true},"markets":{"symbols":["EXAMPLE"]},"share":{"sessionNames":true}}"#
        let settings = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        XCTAssertTrue(settings.music.artwork)
        XCTAssertEqual(settings.markets.symbols, ["EXAMPLE"])
        XCTAssertTrue(settings.share.sessionNames)
    }

    func testPublishingChoicesAndRedaction() throws {
        let raw = #"""
        {"id":"sample","name":"Example","written":1800000000000,
         "system":{"cpu":0.31,"cores":10,"load":2.1,"thermal":0,"memoryUsed":9e9,"memoryTotal":16e9,
          "pressure":1,"swapUsed":0,"volumes":[{"name":"private-disk","others":["private-alias"],"isInternal":true,
          "total":500,"free":200}],"cpuHistory":[],"memoryHistory":[],"temperatureHistory":[],"top":[{"name":"private-process","cpu":0.1}]},
         "agents":{"working":1},"tokens":{"today":4,"week":10},
         "sessions":[{"kind":"example","name":"private-session","project":"private-project","state":"working",
          "since":1800000000000,"detail":"private-tool"}],
         "meters":[{"id":"example","name":"Built in","kind":"window","value":50},
                   {"id":"other","name":"private-custom","kind":"balance","value":20,"source":"private-file"}]}
        """#
        let original = try RemoteStatus.coder().1.decode(RemoteStatus.self, from: Data(raw.utf8))
        XCTAssertEqual(original.system?.top.count, 1)
        XCTAssertEqual(original.sessions?.count, 1)
        XCTAssertEqual(original.meters?.all.count, 2)
        let standard = Config.Share().outgoing(original)
        XCTAssertEqual(standard.system?.volumes.first?.free, 200)
        XCTAssertEqual(standard.agents?.working, 1)
        XCTAssertEqual(standard.tokens?.today, 4)
        XCTAssertEqual(standard.meters?.all.map(\.id), ["example"])
        let encoded = try standard.encodedReport(delivery: .direct)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("private-"))
        for allowed in [false, true] {
            let config = Config.Share(sessionNames: true, systemMetrics: false, activity: allowed,
                                      usage: false, allowances: false, customMeters: true)
            let output = config.outgoing(original)
            XCTAssertNil(output.system)
            XCTAssertNil(output.tokens)
            XCTAssertEqual(output.sessions?.count, allowed ? 1 : nil)
            XCTAssertNil(output.sessions?.first?.detail)
            XCTAssertEqual(output.meters?.all.map(\.id), ["other"])
            XCTAssertNil(output.meters?.all.first?.source)
        }
    }
}

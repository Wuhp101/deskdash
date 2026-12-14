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
}

import Foundation
import XCTest
@testable import deskdash

final class WidgetConfigFileTests: XCTestCase {
    func testInvalidSettingsStayIntact() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for body in ["{", "[]", "{share:null}", "{share:{publish:null}}", "{share:{activity:1}}",
                     "{share:{publish:'false'}}"] {
            let bytes = Data(body.utf8)
            try bytes.write(to: file, options: .atomic)
            var settings = ConfigFile.load(from: file)
            XCTAssertTrue(settings.needsReload, body)
            settings.set("weather", "enabled", false)
            settings.save()
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    func testStaleWindowCannotRestorePublishing() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for initial in [false, true] {
            if initial { try Data("{}".utf8).write(to: file, options: .atomic) }
            var first = ConfigFile.load(from: file)
            var other = ConfigFile.load(from: file)
            first.set("share", "publish", false)
            first.save()
            XCTAssertFalse(first.needsReload)
            other.set("weather", "enabled", true)
            other.save()
            XCTAssertTrue(other.needsReload)
            XCTAssertEqual(ConfigFile.load(from: file).value("share", "publish") as? Bool, false)
        }
    }

    @MainActor func testFolderChangeAndJSON5RoundTrip() throws {
        for (automatic, before, after) in [(false, true, false), (true, true, true), (true, false, false)] {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let input = """
            { // optional section
              share: {publish: \(before), folder: 'sample', name: 'Lab // A,}',},
              example: { numbers: [1, 2.5, null], enabled: true, },
            }
            """
            try Data(input.utf8).write(to: file)
            var settings = ConfigFile.load(from: file)
            XCTAssertFalse(settings.needsReload)
            settings.clearFolder(automaticAvailable: automatic)
            settings.save()
            settings.set("weather", "enabled", false)
            settings.save()
            XCTAssertFalse(settings.needsReload)
            let loaded = ConfigStore(path: file.path).load()
            XCTAssertNil(loaded.error)
            XCTAssertEqual(loaded.config?.share.name, "Lab // A,}")
            XCTAssertEqual(loaded.config?.share.folder, "")
            XCTAssertEqual(loaded.config?.share.publish, after)
            XCTAssertEqual(loaded.config?.weather.enabled, false)
            let values = ConfigFile.load(from: file).value("example", "numbers") as? [Any]
            XCTAssertEqual(values?.count, 3)
            XCTAssertEqual(values?[1] as? Double, 2.5)
            XCTAssertTrue(values?.last is NSNull)
        }
    }
}

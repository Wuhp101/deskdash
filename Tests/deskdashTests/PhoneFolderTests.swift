import Foundation
import XCTest
@testable import deskdash

/// RemoteFolder.phoneFolder: the deskdash iPhone app's own iCloud folder, as macOS keeps it in ~/Library/Mobile Documents.
final class PhoneFolderTests: XCTestCase {
    func testFindsTheIPhonesFolder() throws {
        // (folders in Mobile Documents, each with Documents inside unless it ends in "!", what is found)
        let cases: [([String], String?)] = [
            ([], nil),
            (["com~apple~CloudDocs", "iCloud~com~example~notes"], nil),
            (["iCloud~com~example~deskdash"], "iCloud~com~example~deskdash"),
            (["iCloud~com~example~deskdash!"], nil),  // no Documents yet: the iPhone has not used it
            (["iCloud~com~example~deskdashx", "iCloud~org~other~deskdash"], "iCloud~org~other~deskdash"),
            (["iCloud~b~deskdash", "iCloud~a~deskdash"], "iCloud~a~deskdash"),  // more than one: the same one each time
        ]
        for (folders, expected) in cases {
            let home = FileManager.default.temporaryDirectory.appendingPathComponent("phone-folder-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: home) }
            let root = home.appendingPathComponent("Library/Mobile Documents")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for name in folders {
                let bare = name.hasSuffix("!")
                let dir = root.appendingPathComponent(bare ? String(name.dropLast()) : name)
                try FileManager.default.createDirectory(at: bare ? dir : dir.appendingPathComponent("Documents"),
                                                        withIntermediateDirectories: true)
            }
            setenv("DESKDASH_HOME", home.path, 1)
            defer { unsetenv("DESKDASH_HOME") }
            XCTAssertEqual(RemoteFolder.phoneFolder?.deletingLastPathComponent().lastPathComponent, expected, "\(folders)")
            XCTAssertEqual(RemoteFolder.shared("~/x"), "~/x", "a folder set stays the folder")
            XCTAssertEqual(RemoteFolder.shared(""), RemoteFolder.phoneFolder?.path ?? "", "\(folders)")
        }
    }
}

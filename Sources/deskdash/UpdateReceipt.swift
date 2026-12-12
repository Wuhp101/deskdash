import Foundation

// Private iCloud Drive channel, separate from the folders a Mac can share with other people.
// No machine name, paths, command output or credentials in a receipt.
struct UpdateReceipt: Codable, Equatable, Sendable {
    enum Outcome: String, Codable { case installed, restored, failed, waiting, paused }
    let outcome: Outcome
    let build: Int
    let checked: Date

    static func channel(home: String) -> URL {
        URL(fileURLWithPath: home).appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/deskdash Updates")
    }

    static func file(home: String, id: String) -> URL? {
        guard id.range(of: "^[0-9a-f]{16}$", options: .regularExpression) != nil, id.count == 16 else { return nil }
        return channel(home: home).appendingPathComponent("receipts/\(id).json")
    }

    static func read(home: String, id: String) -> Self? {
        guard let url = file(home: home, id: id), let data = try? Data(contentsOf: url),
              let receipt = try? JSONDecoder().decode(Self.self, from: data), receipt.build >= 0,
              receipt.checked.timeIntervalSince1970.isFinite else { return nil }
        return receipt
    }
}

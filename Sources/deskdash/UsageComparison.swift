import Foundation

/// One normalized provider export, supplied locally. No account identifiers, prices or raw prompts.
struct UsageComparison: Sendable {
    let source: TokenAgent
    let zone: TimeZone
    static let header = "day,new_input,cache_read,output,total"
    static let limit = 64 * 1024

    init(source: String, zone: String) throws {
        guard let tool = TokenAgent(rawValue: source),
              zone == "UTC" || TimeZone.knownTimeZoneIdentifiers.contains(zone),
              let timeZone = TimeZone(identifier: zone) else {
            throw OptionError(Words.t("Expected claude, codex, gemini or muse and UTC or a named time zone."))
        }
        self.source = tool
        self.zone = timeZone
    }

    static func read(_ input: FileHandle) throws -> Data {
        var data = Data()
        while let bytes = try input.read(upToCount: limit + 1 - data.count), !bytes.isEmpty {
            data.append(bytes)
            guard data.count <= limit else { throw OptionError(Words.t("Comparison input exceeds 64 KiB.")) }
        }
        return data
    }

    static func parse(_ data: Data) throws -> [Int: TokenCount] {
        guard data.count <= limit, let text = String(data: data, encoding: .utf8) else {
            throw OptionError(Words.t("Expected UTF-8 input up to 64 KiB."))
        }
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        guard lines.count > 1, lines.first == header else {
            throw OptionError(Words.t("Expected %@ and one row per day.", header))
        }
        var rows = [Int: TokenCount]()
        for (index, line) in lines.dropFirst().enumerated() {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            func number(_ field: Substring) -> Int? {
                field.utf8.allSatisfy { (48...57).contains($0) } ? Int(field) : nil
            }
            guard fields.count == 5, let day = LocalDay.day(key: String(fields[0])), rows[day] == nil,
                  let input = number(fields[1]), let cached = number(fields[2]),
                  let output = number(fields[3]), let total = number(fields[4]),
                  input <= total, cached <= total - input, output == total - input - cached else {
                throw OptionError(Words.t("Invalid or duplicate usage row %d. Check date, fields and total.", index + 2))
            }
            rows[day] = TokenCount(input: input, cached: cached, output: output)
        }
        return rows
    }

    struct Result {
        let report: String
        let status: Int32
    }

    func compare(_ data: Data, config: Config.Tokens) async throws -> Result {
        let rows = try Self.parse(data)
        let isolated = Config.Tokens(claude: source == .claude ? config.claude : "",
                                     codex: source == .codex ? config.codex : "",
                                     gemini: source == .gemini ? config.gemini : "",
                                     muse: source == .muse ? config.muse : "", history: "")
        let scanner = TokenScanner(isolated, comparisonZone: zone)
        let scan = await scanner.refresh(save: false)
        var lines = ["\(source.rawValue) · \(zone.identifier) · " + Words.t("Configured source only"),
                     "day  evidence  new-input  cache-read  output  total"]
        if let warning = scan.scanWarning { lines.append(warning) }
        var different = 0
        var unavailable = 0
        for day in rows.keys.sorted() {
            guard let provider = rows[day] else { continue }
            let date = LocalDay.key(day)
            func format(_ count: TokenCount) -> String {
                "\(count.input)  \(count.cached)  \(count.output)  \(count.total)"
            }
            lines.append("\(date)  provider  \(format(provider))")
            guard scan.unreadFolders == 0, scan.unreadLogs == 0, let logs = scan.on(day).agents[source.rawValue], logs.total > 0 else {
                lines.append("\(date)  logs  unavailable")
                unavailable += 1
                continue
            }
            lines.append("\(date)  logs  \(format(logs))")
            lines.append("\(date)  logs-minus-provider  \(format(logs - provider))")
            if logs != provider { different += 1 }
        }
        lines.append(Words.t("Equal: %d. Different: %d. Unavailable: %d.", rows.count - different - unavailable, different, unavailable))
        lines.append(Words.t("Check account and tool scope separately. Equal counts cannot verify billing or coverage."))
        return Result(report: lines.joined(separator: "\n"), status: unavailable > 0 ? 3 : different > 0 ? 1 : 0)
    }
}

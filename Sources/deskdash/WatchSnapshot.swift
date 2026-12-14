import Foundation

/// A paired display needs only anonymous timing evidence. Never encode RemoteStatus itself.
struct WatchSnapshot: Codable, Equatable, Sendable {
    private struct Sample: Codable, Equatable, Sendable {
        let written: Date
        let every: Double?
    }
    private let samples: [Sample]

    init(visible: [RemoteStatus], at now: Date) {
        var latest: [String: RemoteStatus] = [:]
        for mac in visible where mac.plausible(at: now) && now.timeIntervalSince(mac.written) <= RemoteStatus.forgetAfter {
            if let old = latest[mac.id], !mac.preferred(over: old) { continue }
            latest[mac.id] = mac
        }
        samples = latest.values.map { Sample(written: $0.written, every: $0.every) }
            .sorted { $0.written > $1.written }
    }

    struct Counts: Equatable {
        var recent = 0
        var delayed = 0
        var old = 0
        var skew = 0
        var total: Int { recent + delayed + old + skew }
    }

    /// Age samples on the wrist even if the paired phone cannot refresh.
    func counts(at now: Date) -> Counts {
        var result = Counts()
        for sample in samples where now.timeIntervalSince(sample.written) <= RemoteStatus.forgetAfter {
            let mac = RemoteStatus(id: "", name: "", written: sample.written, every: sample.every)
            if !mac.plausible(at: now) { result.skew += 1 }
            else if !mac.offline(at: now) { result.recent += 1 }
            else if mac.reportDelayed(at: now) { result.delayed += 1 }
            else { result.old += 1 }
        }
        return result
    }
}

extension WatchSnapshot {
    static let key = "deskdash.timing.v1"

    static func reports(_ macs: [RemoteStatus], from source: PhoneReportScope?, active: PhoneReportScope,
                        hidden: [String], at now: Date) -> Self {
        let allowed = active.accepts(source) ? macs.filter { !hidden.contains($0.id) } : []
        return Self(visible: allowed, at: now)
    }

    // A malformed or oversized replacement must clear the old display, never retain it.
    var payload: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(self), data.count <= 48 * 1024 else { return Data() }
        return data
    }

    static func receive(_ data: Data?) -> Self {
        if let data, data.count <= 48 * 1024, let decoded = try? JSONDecoder().decode(Self.self, from: data) {
            return decoded
        }
        return Self(visible: [], at: Date())
    }
}

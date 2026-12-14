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

import Foundation

/// Local diagnostics only. Never print paths, IDs, labels, measurements or arbitrary input.
@main
struct VerifyFleet {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 4, let expected = Int(args[1]), (1...1000).contains(expected),
              args[2].range(of: "^[0-9a-f]{7,40}$", options: .regularExpression) != nil,
              args[3].range(of: "^[0-9]+([.][0-9]+){0,2}$", options: .regularExpression) != nil else {
            print("usage: sh scripts/verify-fleet.sh MAC_COUNT REVISION PHONE_BUILD")
            exit(2)
        }
        guard let folder = RemoteFolder.phoneFolder else {
            print("container=unavailable")
            exit(3)
        }
        let revision = args[2], version = args[3], home = WidgetFeed.home
        let target = UpdateReceipt.target(home: home)
        let scan = RemoteFolder.scan(folder, ownID: nil, download: false)
        let seen = PhoneSeen.read(from: folder)
        let now = Date()
        var direct = 0, relayed = 0, delayed = 0, matched = 0, confirmed = 0
        for mac in scan.macs {
            guard !mac.offline(at: now) else { delayed += 1; continue }
            if mac.phoneDelivery == .relayed { relayed += 1 }
            guard mac.phoneDelivery == .direct else { continue }
            direct += 1
            guard mac.build?.commit == revision else { continue }
            matched += 1
            if let target, let receipt = UpdateReceipt.read(home: home, id: mac.id, now: now),
               receipt.build == target, mac.confirms(receipt, at: now) { confirmed += 1 }
        }
        let reader = seen?.current(at: now) == true
        let mobile = seen?.build == revision && seen?.version == version
        let counts = seen?.counts
        let coverage = seen?.macs == expected && counts?.direct == expected && counts?.matchingDirect == expected
            && counts?.unversionedDirect == 0 && counts?.relayed == 0 && counts?.stale == 0
            && counts?.unknown == 0 && counts?.pending == 0 && counts?.problems == 0
        let complete = scan.listed && scan.problems.isEmpty && scan.downloading.isEmpty
            && scan.decodedFiles.count == expected && scan.macs.count == expected
            && confirmed == expected && reader && mobile && coverage && target == UpdateReceipt.target(home: home)
        print("target=\(target.map(String.init) ?? "unknown") expected=\(expected) reports=\(scan.macs.count) pending=\(scan.downloading.count) errors=\(scan.problems.count)")
        print("direct=\(direct) relayed=\(relayed) delayed=\(delayed) matching_direct=\(matched) installed_and_running=\(confirmed)")
        print("phone_recent=\(reader) phone_matches=\(mobile) phone_coverage=\(coverage)")
        print("snapshot=\(complete ? "consistent" : "unconfirmed")")
        exit(complete ? 0 : 3)
    }
}

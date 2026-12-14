import SwiftUI

/// One report for both apps. A late sample is history, never a live reading.
struct DeviceReport: View {
    let mac: RemoteStatus?
    let now: Date
    let back: () -> Void

    #if os(iOS)
    @Environment(\.verticalSizeClass) private var heightClass
    private var compact: Bool { heightClass == .compact }
    #else
    private let compact = false
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 16) {
            HStack {
                Button(action: back) {
                    Label(Words.t("Return"), systemImage: "chevron.left")
                        .font(.headline).frame(minHeight: 40).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Spacer()
                if let mac {
                    Label(mac.offline(at: now) ? (mac.reportDelayed(at: now) ? Words.t("Delayed") : Words.t("No update"))
                          : Words.t("Recent report"), systemImage: mac.offline(at: now) ? "clock" : "checkmark.circle.fill")
                        .font(.subheadline.bold()).foregroundStyle(mac.offline(at: now) ? Color.orange : .mint)
                }
            }
            if let mac {
                ScrollView {
                    VStack(alignment: .leading, spacing: compact ? 7 : 14) {
                        let header = compact ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                        header {
                            Text(mac.name).font(.dash(compact ? 21 : 26, .heavy))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(Words.t("Last report %@", mac.written.formatted(.dateTime.month().day().hour().minute().second().locale(Words.locale))))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let received = mac.observedAt {
                            let time = received.formatted(.dateTime.month().day().hour().minute().second().locale(Words.locale))
                            let route = switch mac.phoneDelivery {
                            case .direct: Words.t("Direct report")
                            case .relayed: Words.t("Relayed report")
                            case nil: Words.t("Delivery unknown")
                            }
                            HStack(spacing: 8) {
                                Text(route).fontWeight(.semibold)
                                Text(Words.t("First read %@", time)).monospacedDigit()
                            }
                            .font(.footnote).foregroundStyle(.secondary)
                        }
                        if mac.offline(at: now) {
                            Label(Words.t("No recent report. Check sleep and iCloud sync. Values below are from the last report."), systemImage: "clock")
                                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                        if let system = mac.system {
                            metrics(system).opacity(mac.offline(at: now) ? 0.72 : 1)
                        }
                        let facts = compact ? AnyLayout(HStackLayout(alignment: .top, spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
                        facts {
                            if let temp = mac.system?.temperature {
                                fact(Words.t("[tile] Temperature"), value: String(format: "%.0f °C", temp))
                            }
                            if let disk = mac.system?.volumes.first(where: \.isInternal), disk.total > 0 {
                                fact(Words.t("Storage"), value: Words.t("%@ free", ByteCountFormatter.string(fromByteCount: Int64(exactly: disk.free.rounded()) ?? 0, countStyle: .file)))
                            }
                            if let battery = mac.battery {
                                fact(Words.t("Battery"), value: (battery.onPower ? "⚡︎ " : "") + percent(battery.level))
                            }
                            if let a = mac.agents, !mac.offline(at: now) {
                                fact(Words.t("Agents"), value: Words.t("%d waiting", a.waiting) + " · " + Words.t("%d working", a.working))
                            }
                        }.monospacedDigit()
                        ForEach(Array((mac.models ?? []).prefix(8).enumerated()), id: \.offset) { _, sample in
                            let title = HStack {
                                Text(verbatim: sample.provider.rawValue).bold()
                                Text(sample.sampled, style: .time).foregroundStyle(.secondary)
                            }
                            let detail = Text(sample.current(now) && !mac.offline(at: now)
                                              ? sample.summary : Words.t("Sample expired or clock mismatch"))
                            ViewThatFits(in: .horizontal) {
                                HStack { title.fixedSize(); Spacer(); detail.fixedSize() }
                                VStack(alignment: .leading, spacing: 3) { title; detail }
                            }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(.bottom, 12)
                }
            } else {
                ContentUnavailableView(Words.t("No reports"), systemImage: "desktopcomputer")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, compact ? 5 : 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 0.045, green: 0.069, blue: 0.10))
        .fontDesign(.rounded)
        .environment(\.colorScheme, .dark)
    }

    private func fact(_ title: String, value: String) -> some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout())
        return layout {
            Text(title).foregroundStyle(.secondary)
            if !compact { Spacer() }
            Text(value).fontWeight(.semibold).multilineTextAlignment(.trailing)
        }.font(.dash(compact ? 13 : 15, .medium)).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func percent(_ value: Double?) -> String {
        value.map { $0.formatted(.percent.precision(.fractionLength(0)).locale(Words.locale)) } ?? "—"
    }

    private func metrics(_ s: WidgetFeed.System) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { charts(s) }
            VStack { charts(s) }
        }
    }

    @ViewBuilder private func charts(_ s: WidgetFeed.System) -> some View {
        metric(Words.t("CPU"), s.cpu, s.cpuHistory, ReportSignal.load(s.cpu).tint)
        metric(Words.t("Memory"), s.reportedMemory, s.memoryHistory, s.memorySignal.tint)
    }

    private func metric(_ title: String, _ value: Double?, _ samples: [Double?], _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let top = compact ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            top {
                Text(title).font(.headline)
                if compact { Spacer() }
                Text(percent(value)).font(.dash(compact ? 23 : 32)).monospacedDigit().foregroundStyle(color)
            }
            if samples.compactMap({ $0 }).count > 1 {
                GeometryReader { g in
                    Path { path in
                        var join = false
                        for (i, sample) in samples.enumerated() {
                            guard let sample else { join = false; continue }
                            let p = CGPoint(x: g.size.width * CGFloat(i) / CGFloat(samples.count - 1),
                                            y: g.size.height * (1 - min(1, max(0, sample))))
                            if join { path.addLine(to: p) } else { path.move(to: p) }
                            join = true
                        }
                    }.stroke(color, lineWidth: 2)
                }.frame(height: compact ? 28 : 42).accessibilityHidden(true)
                Text(Words.t("10-minute history")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 176, maxWidth: .infinity, alignment: .leading)
        .padding(compact ? 9 : 15).background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
    }
}

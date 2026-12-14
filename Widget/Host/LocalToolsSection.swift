import SwiftUI

extension SettingsModel {
    var localTools: [LocalTool] {
        get {
            guard let raw = config.value("agents", "localTools"),
                  let data = try? JSONSerialization.data(withJSONObject: raw, options: [.fragmentsAllowed]),
                  let result = try? JSONDecoder().decode([LocalTool].self, from: data) else { return [] }
            return result
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue),
                  let raw = try? JSONSerialization.jsonObject(with: data) else { return }
            config.set("agents", "localTools", raw)
            config.save()
        }
    }
}

struct LocalToolsSection: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var feed = PreviewFeed.shared

    var body: some View {
        Section {
            ForEach(model.localTools) { source in
                LocalToolRow(source: Binding(get: {
                    model.localTools.first { $0.id == source.id } ?? source
                }, set: { value in
                    guard let index = model.localTools.firstIndex(where: { $0.id == value.id }) else { return }
                    model.localTools[index] = value
                }), reading: feed.sample ? nil : feed.entry.feed?.toolReadings?.first { $0.matches(source) }) {
                    model.localTools.removeAll { $0.id == source.id }
                }
            }
            Menu(Words.t("Add local source")) {
                ForEach(ModelProvider.allCases, id: \.self) { provider in
                    Button(provider.rawValue) { model.localTools.append(LocalTool(provider)) }
                }
            }.disabled(model.localTools.count >= 8)
        } header: {
            Text(Words.t("Local models"))
        } footer: {
            Note(Words.t("Checks run on this Mac every 30 seconds when enabled. Loaded models may be idle. Sharing requires activity sharing."))
        }
    }
}

@MainActor
private final class ProbeState: ObservableObject {
    @Published var result: LocalTool.Reading?
    @Published var busy = false
    private var task: Task<Void, Never>?

    func reset() {
        task?.cancel()
        busy = false
        result = nil
    }

    func check(_ source: LocalTool, previous: LocalTool.Reading?) {
        let baseline = result ?? previous
        reset()
        busy = true
        task = Task {
            let reading = await source.probe(previous: baseline)
            guard !Task.isCancelled else { return }
            result = reading
            busy = false
        }
    }
}

private struct LocalToolRow: View {
    @Binding var source: LocalTool
    let reading: LocalTool.Reading?
    let remove: () -> Void
    @StateObject private var probe = ProbeState()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $source.enabled) {
                Text(verbatim: source.alias.isEmpty ? source.provider.rawValue : source.alias + " · " + source.provider.rawValue).bold()
            }
            HStack {
                TextField(Words.t("Local alias"), text: $source.alias)
                TextField(Words.t("Local port"), value: $source.port, format: .number.grouping(.never))
                    .frame(width: 110)
            }.textFieldStyle(.roundedBorder)
            Text(verbatim: "127.0.0.1:\(source.port)\(source.provider.path)").font(.caption.monospaced())
            Text(source.provider.capability).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(Words.t("Test connection")) { probe.check(source, previous: reading) }
                    .disabled(probe.busy || source.url == nil)
                if probe.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(Words.t("Remove source"), role: .destructive, action: remove)
            }
            if source.url == nil {
                Text(LocalTool.Failure.invalid.message).foregroundStyle(.orange)
            } else if let result = probe.result ?? (source.enabled ? reading : nil) {
                if let failure = result.failure { Text(failure.message).foregroundStyle(.orange) }
                if let sample = result.sample {
                    TimelineView(.periodic(from: .now, by: 5)) { context in
                        VStack(alignment: .leading) {
                            Text(Words.t("Last sample %@", MacsTab.ago(sample.sampled, context.date)))
                            if sample.current(context.date), result.failure == nil { Text(sample.summary) }
                            else if result.failure == nil { Text(Words.t("Sample expired or clock mismatch")) }
                        }
                    }
                }
            }
            Picker(Words.t("Notify when count drops to zero"), selection: $source.alertField) {
                Text(Words.t("Off")).tag(LocalTool.Count?.none)
                ForEach(source.alertOptions, id: \.self) { field in
                    Text(field.metric).tag(Optional(field))
                }
            }
            if source.alertField != nil {
                Text(Words.t("While monitoring, macOS can show a silent notification. Zero does not confirm success."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(Words.t("Shared counts include provider and sample time")).font(.caption).foregroundStyle(.secondary)
            ForEach(source.capabilities, id: \.self) { field in
                Toggle(field.title, isOn: $source[sharing: field])
            }
        }
        .onChange(of: source) { _, _ in probe.reset() }
        .onChange(of: reading) { _, _ in if !probe.busy { probe.reset() } }
        .onDisappear { probe.reset() }
    }
}


private extension ModelProvider {
    var capability: String {
        switch self {
        case .ollama: Words.t("Reports loaded models only")
        case .studio: Words.t("Reports available and loaded models")
        case .llama: Words.t("Reports requests in progress when metrics are enabled")
        case .custom: Words.t("Requires a Unix timestamp and at least one count")
        }
    }
}

private extension LocalTool.Count {
    var metric: String {
        switch self {
        case .loaded: Words.t("Loaded models")
        case .generating: Words.t("Active generations")
        case .processing: Words.t("Active requests")
        case .available: Words.t("Off")
        }
    }

    var title: String {
        switch self {
        case .available: Words.t("Share available model count")
        case .loaded: Words.t("Share loaded model count")
        case .processing: Words.t("Share active request count")
        case .generating: Words.t("Share generation count")
        }
    }
}

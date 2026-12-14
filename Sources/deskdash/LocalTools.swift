import Foundation

enum ModelProvider: String, Codable, CaseIterable, Sendable {
    case ollama = "Ollama", studio = "LM Studio", llama = "llama.cpp", custom = "JSON"
    enum Count: String, CaseIterable, Sendable {
        case available, loaded, processing, generating
    }

    var capabilities: [Count] {
        switch self {
        case .ollama: [.loaded]
        case .studio: [.available, .loaded]
        case .llama: [.processing]
        case .custom: Count.allCases
        }
    }

    var port: Int {
        switch self {
        case .ollama: 11434
        case .studio: 1234
        case .llama: 8080
        case .custom: 9090
        }
    }
    var path: String {
        switch self {
        case .ollama: "/api/ps"
        case .studio: "/api/v1/models"
        case .llama: "/metrics"
        case .custom: "/deskdash/status"
        }
    }
}

/// The only model data allowed in a device report. No endpoint, alias, prompt or model identifier.
struct ModelSample: Codable, Equatable, Sendable {
    let provider: ModelProvider
    let sampled: Date
    var available: Int?
    var loaded: Int?
    var processing: Int?
    var generating: Int?

    /// Validate the evidence before displaying or relaying a synced report. A client
    /// can share just one count. A missing count never implies zero.
    func supported(at written: Date) -> Bool {
        guard sampled <= written else { return false }
        let fields: [(ModelProvider.Count, Int?)] = [(.available, available), (.loaded, loaded),
                                                   (.processing, processing), (.generating, generating)]
        if let available, let loaded, loaded > available { return false }
        var found = false
        for (field, value) in fields {
            guard let value else { continue }
            guard provider.capabilities.contains(field), (0...1_000_000).contains(value) else { return false }
            found = true
        }
        return found
    }

    func current(_ now: Date) -> Bool {
        (0...90).contains(now.timeIntervalSince(sampled))
    }

    var summary: String {
        [available.map { Words.t("%d available models", $0) },
         loaded.map { Words.t("%d loaded models", $0) },
         processing.map { Words.t("%d requests in progress", $0) },
         generating.map { Words.t("%d generating", $0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

#if os(macOS)
struct LocalTool: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var provider: ModelProvider
    var port: Int
    var alias = ""
    var enabled = false
    var share = false
    // Keep the legacy all-or-nothing switch off after a field edit, including on downgrade.
    var sharedCounts: [String]?
    var notifyOnZero: String?

    var alertOptions: [Count] { capabilities.filter { $0 != .available } }

    var alertField: Count? {
        get { alertOptions.first { $0.rawValue == notifyOnZero } }
        set { notifyOnZero = newValue.flatMap { alertOptions.contains($0) ? $0.rawValue : nil } }
    }

    typealias Count = ModelProvider.Count
    var capabilities: [Count] { provider.capabilities }

    subscript(sharing field: Count) -> Bool {
        get {
            guard capabilities.contains(field) else { return false }
            if let sharedCounts { return sharedCounts.contains(field.rawValue) }
            return share && (provider != .custom || field == .generating)
        }
        set {
            guard capabilities.contains(field) else { return }
            sharedCounts = capabilities.filter { $0 == field ? newValue : self[sharing: $0] }.map(\.rawValue)
            share = false
        }
    }

    var publishesCounts: Bool {
        enabled && url != nil && capabilities.contains { self[sharing: $0] }
    }

    /// Renaming a source or changing its sharing rules must not cause another request.
    var probeConfiguration: Self {
        var result = self
        result.alias = ""
        result.share = false
        result.sharedCounts = nil
        result.notifyOnZero = nil
        return result
    }

    init(_ provider: ModelProvider) {
        self.provider = provider
        port = provider.port
    }

    var url: URL? {
        guard (1024...65535).contains(port) else { return nil }
        return URL(string: "http://127.0.0.1:\(port)\(provider.path)")
    }

    enum Failure: Error, Codable, Sendable {
        case invalid, unreachable, auth, expired
        var message: String {
            switch self {
            case .invalid: Words.t("Check the port and response format")
            case .unreachable: Words.t("No response from the local service")
            case .auth: Words.t("Requires authentication")
            case .expired: Words.t("Sample expired or clock mismatch")
            }
        }
    }

    struct Reading: Codable, Equatable, Sendable {
        let id: UUID
        let provider: ModelProvider
        let port: Int
        var sample: ModelSample?
        var failure: Failure?

        func matches(_ source: LocalTool) -> Bool {
            id == source.id && provider == source.provider && port == source.port
        }
    }

    static func shared(_ sources: [Self], _ readings: [Reading], at now: Date) -> [ModelSample]? {
        let samples = sources.prefix(8).compactMap { source -> ModelSample? in
            guard source.publishesCounts,
                  let reading = readings.first(where: { $0.matches(source) }),
                  reading.failure == nil, var sample = reading.sample,
                  sample.provider == source.provider, sample.current(now) else { return nil }
            if !source[sharing: .available] { sample.available = nil }
            if !source[sharing: .loaded] { sample.loaded = nil }
            if !source[sharing: .processing] { sample.processing = nil }
            if !source[sharing: .generating] { sample.generating = nil }
            guard [sample.available, sample.loaded, sample.processing, sample.generating].contains(where: { $0 != nil }) else { return nil }
            return sample
        }
        return samples.isEmpty ? nil : samples
    }

    func parse(_ data: Data, now: Date, previous: ModelSample? = nil) throws -> ModelSample {
        guard data.count <= 524288 else { throw Failure.invalid }
        let decoder = JSONDecoder()
        switch provider {
        case .ollama:
            struct Response: Decodable {
                struct Model: Decodable { let name: String }
                let models: [Model]
            }
            let list = try decoder.decode(Response.self, from: data).models
            guard list.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw Failure.invalid }
            return ModelSample(provider: provider, sampled: now, loaded: Set(list.map(\.name)).count)
        case .studio:
            struct Response: Decodable {
                struct Model: Decodable {
                    struct Instance: Decodable { let id: String }
                    let key: String
                    let loaded_instances: [Instance]
                }
                let models: [Model]
            }
            let list = try decoder.decode(Response.self, from: data).models
            guard list.allSatisfy({ model in
                !model.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                model.loaded_instances.allSatisfy { !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }) else { throw Failure.invalid }
            return ModelSample(provider: provider, sampled: now, available: Set(list.map(\.key)).count,
                               loaded: Set(list.filter { !$0.loaded_instances.isEmpty }.map(\.key)).count)
        case .llama:
            guard let text = String(data: data, encoding: .utf8) else { throw Failure.invalid }
            let rows = text.split(whereSeparator: \.isNewline).map { $0.split(whereSeparator: \.isWhitespace) }
                .filter { $0.first == "llamacpp:requests_processing" }
            guard rows.count == 1, rows[0].count == 2, let number = Double(rows[0][1]),
                  let count = Int(exactly: number), (0...1_000_000).contains(count) else { throw Failure.invalid }
            return ModelSample(provider: provider, sampled: now, processing: count)
        case .custom:
            struct Payload: Decodable {
                let timestamp: Double
                let available, loaded, processing, generating: Int?
            }
            let result = try decoder.decode(Payload.self, from: data)
            let counts = [result.available, result.loaded, result.processing, result.generating].compactMap { $0 }
            guard !counts.isEmpty, counts.allSatisfy({ (0...1_000_000).contains($0) }) else { throw Failure.invalid }
            if let available = result.available, let loaded = result.loaded, loaded > available { throw Failure.invalid }
            let sample = ModelSample(provider: provider, sampled: Date(timeIntervalSince1970: result.timestamp),
                                     available: result.available, loaded: result.loaded,
                                     processing: result.processing, generating: result.generating)
            guard sample.current(now) else { throw Failure.expired }
            // The source clock is authoritative. A repeated observation cannot change its values.
            if let previous, previous.provider == provider, previous.current(now),
               sample.sampled <= previous.sampled, sample != previous { throw Failure.expired }
            return sample
        }
    }

    static func sessionConfiguration() -> URLSessionConfiguration {
        let config = ProviderRequest.configuration()
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForResource = 4
        return config
    }

    private static let session = URLSession(configuration: sessionConfiguration(),
                                            delegate: ProviderRequest.NoRedirect(), delegateQueue: nil)

    func probe(previous: Reading? = nil) async -> Reading {
        await probe(previous: previous, using: Self.session)
    }

    func probe(previous: Reading?, using transport: URLSession) async -> Reading {
        var result = Reading(id: id, provider: provider, port: port)
        if let previous, previous.matches(self) { result.sample = previous.sample }
        do {
            guard let url else { throw Failure.invalid }
            try Task.checkCancellation()
            let (bytes, response) = try await transport.bytes(from: url)
            defer { bytes.task.cancel() }
            guard response.url == url else { throw Failure.invalid }
            let code = (response as? HTTPURLResponse)?.statusCode
            if code == 401 || code == 403 { throw Failure.auth }
            if let code, (500...599).contains(code) { throw Failure.unreachable }
            guard code == 200, response.expectedContentLength <= 524288 else { throw Failure.invalid }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 524288 else { throw Failure.invalid }
                data.append(byte)
            }
            try Task.checkCancellation()
            do { result.sample = try parse(data, now: Date(), previous: result.sample) }
            catch let error as Failure { throw error }
            catch { throw Failure.invalid }
        } catch let error as Failure { result.failure = error }
        catch { result.failure = .unreachable }
        return result
    }
}

/// A zero count describes a measurement, never the outcome of a job.
struct LocalToolAlerts {
    private struct Observation {
        let source: LocalTool
        let field: LocalTool.Count
        let sampled: Date
        let observed: Date
        let count: Int
    }
    private var observations: [UUID: Observation] = [:]

    mutating func configure(_ sources: [LocalTool]) {
        observations = observations.filter { id, old in
            sources.prefix(8).contains {
                $0.id == id && $0.enabled && $0.alertField == old.field && $0.probeConfiguration == old.source
            }
        }
    }

    mutating func observe(_ readings: [LocalTool.Reading], sources: [LocalTool],
                          at now: Date, quiet: Bool) -> Set<LocalTool.Count> {
        var events = Set<LocalTool.Count>()
        var next: [UUID: Observation] = [:]
        for tool in sources.prefix(8) where tool.enabled {
            guard let field = tool.alertField, tool.url != nil,
                  let reading = readings.first(where: { $0.matches(tool) }), reading.failure == nil,
                  let sample = reading.sample, sample.provider == tool.provider, sample.current(now) else { continue }
            let value: Int? = switch field {
            case .available: nil
            case .loaded: sample.loaded
            case .generating: sample.generating
            case .processing: sample.processing
            }
            guard let count = value, count >= 0 else { continue }
            let current = Observation(source: tool.probeConfiguration, field: field, sampled: sample.sampled, observed: now, count: count)
            next[tool.id] = current
            guard let old = observations[tool.id], old.source == current.source, old.field == field else { continue }
            let elapsed = sample.sampled.timeIntervalSince(old.sampled)
            if elapsed <= 0 {
                next[tool.id] = old.sampled > now ? current : old
                continue
            }
            // A missed poll, sleep or a delayed report breaks continuity.
            if !quiet, elapsed <= 45, (0...45).contains(now.timeIntervalSince(old.observed)),
               now.timeIntervalSince(old.sampled) <= 90, old.count > 0, count == 0 {
                events.insert(field)
            }
        }
        observations = next
        return events
    }
}
#endif

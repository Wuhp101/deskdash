import Foundation

enum ModelProvider: String, Codable, CaseIterable, Sendable {
    case ollama = "Ollama", studio = "LM Studio", llama = "llama.cpp", custom = "JSON"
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

    enum Count: String, CaseIterable {
        case available, loaded, processing, generating
    }

    var capabilities: [Count] {
        switch provider {
        case .ollama: [.loaded]
        case .studio: [.available, .loaded]
        case .llama: [.processing]
        case .custom: Count.allCases
        }
    }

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
            guard list.allSatisfy({ !$0.name.isEmpty }) else { throw Failure.invalid }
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
            guard list.allSatisfy({ !$0.key.isEmpty }) else { throw Failure.invalid }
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

    private static let session: URLSession = {
        let config = ProviderRequest.configuration()
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForResource = 4
        return URLSession(configuration: config, delegate: ProviderRequest.NoRedirect(), delegateQueue: nil)
    }()

    func probe(previous: Reading? = nil) async -> Reading {
        var result = Reading(id: id, provider: provider, port: port)
        if let previous, previous.matches(self) { result.sample = previous.sample }
        do {
            guard let url else { throw Failure.invalid }
            let (bytes, response) = try await Self.session.bytes(from: url)
            let code = (response as? HTTPURLResponse)?.statusCode
            if code == 401 || code == 403 { throw Failure.auth }
            guard code == 200, response.expectedContentLength <= 524288 else { throw Failure.invalid }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 524288 else { throw Failure.invalid }
                data.append(byte)
            }
            do { result.sample = try parse(data, now: Date(), previous: result.sample) }
            catch let error as Failure { throw error }
            catch { throw Failure.invalid }
        } catch let error as Failure { result.failure = error }
        catch { result.failure = .unreachable }
        return result
    }
}
#endif

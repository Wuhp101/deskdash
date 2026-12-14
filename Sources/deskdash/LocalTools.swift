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
            guard source.enabled, source.share,
                  let reading = readings.first(where: { $0.matches(source) }),
                  reading.failure == nil, let sample = reading.sample, sample.current(now) else { return nil }
            return sample
        }
        return samples.isEmpty ? nil : samples
    }

    func parse(_ data: Data, now: Date) throws -> ModelSample {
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
                let generating: Int
            }
            let result = try decoder.decode(Payload.self, from: data)
            guard (0...1_000_000).contains(result.generating) else { throw Failure.invalid }
            let sample = ModelSample(provider: provider, sampled: Date(timeIntervalSince1970: result.timestamp),
                                     generating: result.generating)
            guard sample.current(now) else { throw Failure.expired }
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
            do { result.sample = try parse(data, now: Date()) }
            catch let error as Failure { throw error }
            catch { throw Failure.invalid }
        } catch let error as Failure { result.failure = error }
        catch { result.failure = .unreachable }
        return result
    }
}
#endif

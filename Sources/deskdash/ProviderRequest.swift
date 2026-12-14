#if os(macOS)
import Foundation

/// Each optional integration can contact only its own endpoints. Keep authentication headers,
/// location searches and media lookups out of the shared session, persistent caches and redirects.
enum ProviderRequest: CaseIterable, Sendable {
    case geocoding, forecast, yahoo, hyperliquid, finnhub, telegram, dyson, spotify, music

    func allows(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        switch self {
        case .geocoding: return host == "geocoding-api.open-meteo.com"
        case .forecast: return host == "api.open-meteo.com"
        case .yahoo: return host == "query1.finance.yahoo.com"
        case .hyperliquid: return host == "api.hyperliquid.xyz"
        case .finnhub: return host == "finnhub.io"
        case .telegram: return host == "t.me"
        case .dyson: return host == "appapi.cp.dyson.com"
        case .spotify: return ["open.spotify.com", "i.scdn.co", "image-cdn-ak.spotifycdn.com",
                               "image-cdn-fa.spotifycdn.com"].contains(host)
        case .music: return host == "itunes.apple.com" || host.hasSuffix(".mzstatic.com")
        }
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return config
    }

    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session = URLSession(configuration: configuration(), delegate: NoRedirect(), delegateQueue: nil)

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        guard let url = request.url, allows(url) else { throw URLError(.unsupportedURL) }
        let result = try await Self.session.data(for: request)
        try Task.checkCancellation()
        if let http = result.1 as? HTTPURLResponse, (300..<400).contains(http.statusCode) {
            throw URLError(.redirectToNonExistentLocation)
        }
        return result
    }

    static func marketStream() -> URLSessionWebSocketTask {
        session.webSocketTask(with: URL(string: "wss://api.hyperliquid.xyz/ws")!)
    }
}
#endif

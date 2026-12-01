import Foundation

enum SteamWebAPIError: Error, Equatable, LocalizedError {
    case invalidKey
    case invalidSteamID
    /// 401/403: Valve refused the key.
    case keyRejected
    case rateLimited
    /// The profile's game details aren't visible to the key's owner.
    case profileHidden
    case server(Int)
    case network(String)
    case malformed

    var errorDescription: String? {
        switch self {
        case .invalidKey: L10n.string("steam_owned.error.invalid_key")
        case .invalidSteamID: L10n.string("steam_owned.error.invalid_steamid")
        case .keyRejected: L10n.string("steam_owned.error.key_rejected")
        case .rateLimited: L10n.string("steam_owned.error.rate_limited")
        case .profileHidden: L10n.string("steam_owned.error.profile_hidden")
        case .server(let code): L10n.string("steam_owned.error.server", String(code))
        case .network(let reason): L10n.string("steam_owned.error.network", reason)
        case .malformed: L10n.string("steam_owned.error.malformed")
        }
    }
}

/// The one Steam Web API call Fable makes: `IPlayerService/GetOwnedGames`,
/// only when the user asks, with the user's own key.
///
/// Valve's API takes the key in the query string, so the request is built to
/// leave no trace of it: an ephemeral session (no disk cache, no cookies, no
/// stored credentials), redirects refused (the key never follows a redirect to
/// another host), and the URL is never logged or put in an error message.
struct SteamWebAPIClient: Sendable {
    static let host = "api.steampowered.com"

    let session: URLSession

    init(session: URLSession = SteamWebAPIClient.makeSession()) {
        self.session = session
    }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 40
        return URLSession(configuration: config)
    }

    /// The request, validated. Pure, so tests can see exactly what would go out.
    static func ownedGamesRequest(key: String, steamID: String) throws -> URLRequest {
        guard SteamOwnedGames.isValidAPIKey(key) else { throw SteamWebAPIError.invalidKey }
        guard SteamOwnedGames.isValidSteamID(steamID) else { throw SteamWebAPIError.invalidSteamID }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/IPlayerService/GetOwnedGames/v1/"
        components.queryItems = [
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "steamid", value: steamID),
            URLQueryItem(name: "include_appinfo", value: "1"),
            URLQueryItem(name: "include_played_free_games", value: "1"),
            URLQueryItem(name: "format", value: "json"),
        ]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// Maps an HTTP answer to games or a typed error.
    static func interpret(status: Int, body: Data) throws -> [SteamOwnedGame] {
        switch status {
        case 200:
            guard let result = try? SteamOwnedGames.parseOwnedGames(body) else { throw SteamWebAPIError.malformed }
            switch result {
            case .games(let games): return games
            case .hidden: throw SteamWebAPIError.profileHidden
            }
        case 401, 403: throw SteamWebAPIError.keyRejected
        case 429: throw SteamWebAPIError.rateLimited
        default: throw SteamWebAPIError.server(status)
        }
    }

    func ownedGames(key: String, steamID: String) async throws -> [SteamOwnedGame] {
        let request = try Self.ownedGamesRequest(key: key, steamID: steamID)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: NoRedirects())
        } catch let error as URLError {
            // URLError's description can carry the failing URL — keep only the code.
            throw SteamWebAPIError.network(Self.describe(error.code))
        }
        guard let http = response as? HTTPURLResponse, http.url?.host == Self.host else {
            throw SteamWebAPIError.malformed
        }
        return try Self.interpret(status: http.statusCode, body: data)
    }

    private static func describe(_ code: URLError.Code) -> String {
        switch code {
        case .notConnectedToInternet: "offline"
        case .timedOut: "timed out"
        case .cannotFindHost, .dnsLookupFailed: "can't reach Steam"
        case .secureConnectionFailed, .serverCertificateUntrusted: "secure connection failed"
        default: "URL error \(code.rawValue)"
        }
    }
}

/// Refuses every redirect, so the key-bearing request goes to
/// api.steampowered.com and nowhere else.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

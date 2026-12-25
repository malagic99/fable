import Foundation

/// What a project has released on GitHub, for the two update checks. Asks
/// without an account, which GitHub allows 60 times an hour per network.
struct GitHubReleases: Sendable {
    typealias Load = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    struct Release: Decodable, Sendable {
        struct Asset: Decodable, Sendable {
            let name: String
            let browser_download_url: URL
            let digest: String?
        }
        let tagName: String
        let name: String?
        let page: URL?
        let body: String?
        let draft: Bool?
        let prerelease: Bool?
        let publishedAt: Date?
        let assets: [Asset]

        /// "v1.4.5" → "1.4.5". Nil for any other kind of tag, such as
        /// "dxmt-0.80-fable.2": it can't be compared, and it isn't an app.
        var version: String? { VersionCompare.plainVersion(tagName) }

        private enum CodingKeys: String, CodingKey {
            case tagName = "tag_name", name, page = "html_url", body, draft, prerelease
            case publishedAt = "published_at", assets
        }

        /// Only the tag has to be there. What else is missing or unreadable is
        /// nil, and whoever needs it leaves the release out.
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            tagName = try fields.decode(String.self, forKey: .tagName)
            name = try? fields.decode(String.self, forKey: .name)
            page = try? fields.decode(URL.self, forKey: .page)
            body = try? fields.decode(String.self, forKey: .body)
            draft = try? fields.decode(Bool.self, forKey: .draft)
            prerelease = try? fields.decode(Bool.self, forKey: .prerelease)
            publishedAt = (try? fields.decode(String.self, forKey: .publishedAt))
                .flatMap { try? Date($0, strategy: .iso8601) }
            assets = ((try? fields.decode([Lossy<Asset>].self, forKey: .assets)) ?? []).compactMap(\.value)
        }
    }

    /// One entry that can't be read doesn't cost the others.
    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    static let pageSize = 100

    let repo: String
    var load: Load = { try await URLSession.shared.data(for: $0) }

    /// The release GitHub calls the latest: never a draft or a pre-release,
    /// however many of those are newer. Nil when there is none.
    func latest() async throws -> Release? {
        do {
            return try JSONDecoder().decode(Release.self, from: try await get("releases/latest"))
        } catch UpdateError.badStatus(404) {
            return nil
        } catch is DecodingError {
            throw UpdateError.unexpectedAnswer
        }
    }

    /// The releases on one page of the list, newest first, and whether there
    /// may be another page. The first one has the number 1.
    func list(page: Int) async throws -> (releases: [Release], hasMore: Bool) {
        let data = try await get("releases?per_page=\(Self.pageSize)&page=\(page)")
        let (releases, entries) = try Self.decodeList(data)
        return (releases, entries >= Self.pageSize)
    }

    /// The releases in an answer that can be read, and how many entries it had.
    static func decodeList(_ data: Data) throws -> (releases: [Release], entries: Int) {
        guard let entries = try? JSONDecoder().decode([Lossy<Release>].self, from: data) else {
            throw UpdateError.unexpectedAnswer
        }
        let releases = entries.compactMap(\.value)
        // Not one of them: GitHub's format has changed.
        guard entries.isEmpty || !releases.isEmpty else { throw UpdateError.unexpectedAnswer }
        return (releases, entries.count)
    }

    private func get(_ path: String) async throws -> Data {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/\(path)") else {
            throw UpdateError.unexpectedAnswer
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Fable", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await load(request)
        guard let http = response as? HTTPURLResponse else { throw UpdateError.unexpectedAnswer }
        if http.statusCode == 200 { return data }
        if let until = Self.limitedUntil(http, now: .now) { throw UpdateError.tooManyRequests(until: until) }
        throw UpdateError.badStatus(http.statusCode)
    }

    /// When GitHub takes requests again, if this answer says that there were
    /// too many. Never more than an hour from now, the time its limit runs:
    /// a wrong date must not end the checks for good.
    static func limitedUntil(_ response: HTTPURLResponse, now: Date) -> Date? {
        let wait = response.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0) }
        let used = response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
        guard response.statusCode == 429 || (response.statusCode == 403 && (used || wait != nil)) else { return nil }
        let reset = response.value(forHTTPHeaderField: "X-RateLimit-Reset")
            .flatMap { TimeInterval($0) }.map { Date(timeIntervalSince1970: $0) }
        let hour = now.addingTimeInterval(3600)
        let until = wait.map { now.addingTimeInterval($0) } ?? reset ?? hour
        return until > now ? min(until, hour) : now.addingTimeInterval(60)
    }
}

enum UpdateError: LocalizedError, Equatable {
    case badStatus(Int)
    case tooManyRequests(until: Date)
    /// GitHub answered, but not with what it should.
    case unexpectedAnswer
    /// There may be a newer Wine, but no file that Fable knows and can check.
    case noKnownWineFile

    var errorDescription: String? {
        switch self {
        case .badStatus(let code): L10n.string("update.error.status", String(code))
        case .tooManyRequests(let until):
            L10n.string("update.error.too_many_requests", until.formatted(date: .omitted, time: .shortened))
        case .unexpectedAnswer: L10n.string("update.error.unexpected_answer")
        case .noKnownWineFile: L10n.string("update.error.no_known_wine_file")
        }
    }
}

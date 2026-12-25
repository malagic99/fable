import Foundation
import Testing
@testable import Fable

/// Both update checks against a stand-in for GitHub. The answers have the
/// fields GitHub documents, but they are made up, not recorded.
@MainActor
@Suite struct GitHubReleasesTests {
    /// Answers by path and query, and remembers what it was asked.
    private actor GitHub {
        struct Answer { var status = 200; var body = "[]"; var headers: [String: String] = [:] }
        private let answers: [String: Answer]
        private(set) var asked: [String] = []

        init(_ answers: [String: Answer]) { self.answers = answers }

        func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
            let url = try #require(request.url)
            #expect(url.host() == "api.github.com")
            // Everything after /repos/<owner>/<project>/
            let path = url.pathComponents.dropFirst(4).joined(separator: "/") + (url.query().map { "?\($0)" } ?? "")
            asked.append(path)
            let answer = answers[path] ?? Answer(status: 404, body: #"{"message": "Not Found", "status": "404"}"#)
            return (Data(answer.body.utf8), HTTPURLResponse(
                url: url, statusCode: answer.status, httpVersion: "HTTP/2", headerFields: answer.headers)!)
        }

        nonisolated var load: GitHubReleases.Load { { try await self.answer($0) } }
    }

    private static let firstPage = "releases?per_page=100&page=1"
    private static let secondPage = "releases?per_page=100&page=2"
    private static let sha = String(repeating: "a1", count: 32)

    private static func release(
        _ tag: String, of repo: String = "malagic99/fable", prerelease: Bool = false, draft: Bool = false,
        published: String = "2026-11-02T18:04:11Z", files: [String] = [], digest: String? = "sha256:\(sha)"
    ) -> String {
        let assets = files.enumerated().map { index, file in
            """
            {"url": "https://api.github.com/repos/\(repo)/releases/assets/\(index)", "id": \(index), "name": "\(file)",
             "label": null, "content_type": "application/x-xz", "state": "uploaded", "size": 187654321,
             "digest": \(digest.map { "\"\($0)\"" } ?? "null"), "download_count": 12, "created_at": "\(published)",
             "browser_download_url": "https://github.com/\(repo)/releases/download/\(tag)/\(file)"}
            """
        }
        return """
            {"url": "https://api.github.com/repos/\(repo)/releases/1", "id": 1, "tag_name": "\(tag)",
             "html_url": "https://github.com/\(repo)/releases/tag/\(tag)", "target_commitish": "main",
             "name": "\(tag)", "draft": \(draft), "prerelease": \(prerelease), "immutable": false,
             "created_at": "\(published)", "published_at": \(draft ? "null" : "\"\(published)\""),
             "author": {"login": "someone", "id": 1, "site_admin": false},
             "assets": [\(assets.joined(separator: ","))], "body": "Notes"}
            """
    }

    private static func list(_ releases: [String]) -> GitHub.Answer {
        .init(body: "[" + releases.joined(separator: ",") + "]")
    }

    // MARK: Fable

    private func newestFable(_ answers: [String: GitHub.Answer]) async throws -> String? {
        try await AppUpdateChecker.fetchLatestRelease(
            from: GitHubReleases(repo: "malagic99/fable", load: GitHub(answers).load)).version
    }

    /// The bug: with ten pre-releases after it, the stable one wasn't seen.
    @Test
    func preReleasesCannotHideAStableRelease() async throws {
        let betas = (1...12).map { Self.release("v1.6.\($0)", prerelease: true) }
        #expect(try await newestFable([Self.firstPage: Self.list(betas + [Self.release("v1.5.0")])]) == "1.5.0")
        // Nor can more than a whole page of them.
        let page = Self.list((1...100).map { Self.release("review-v0.\($0)", prerelease: true) })
        #expect(try await newestFable([Self.firstPage: page, "releases/latest": .init(body: Self.release("v1.5.0"))]) == "1.5.0")
        #expect(try await newestFable([Self.firstPage: page, Self.secondPage: Self.list([Self.release("v1.5.0")])]) == "1.5.0")
    }

    @Test
    func theHighestVersionWinsAndOtherReleasesAreLeftOut() async throws {
        let mixed = Self.list([
            Self.release("dxmt-0.90-fable.1"), Self.release("v1.4.9"), Self.release("v1.6.0-beta"),
            Self.release("v1.7.0", draft: true), Self.release("v1.5.0"),
        ])
        #expect(try await newestFable([Self.firstPage: mixed, "releases/latest": .init(body: Self.release("v1.4.9"))]) == "1.5.0")
        #expect(try await newestFable([Self.firstPage: mixed, "releases/latest": .init(body: Self.release("dxmt-0.90-fable.1"))]) == "1.5.0")
    }

    @Test
    func oneOfTheTwoAnswersIsEnough() async throws {
        let stable = Self.release("v1.5.0")
        let broken = GitHub.Answer(status: 502, body: "<html>Bad gateway</html>")
        #expect(try await newestFable(["releases/latest": .init(body: stable), Self.firstPage: broken]) == "1.5.0")
        #expect(try await newestFable(["releases/latest": broken, Self.firstPage: Self.list([stable])]) == "1.5.0")
        // The connection broke in between.
        let latest = GitHub(["releases/latest": .init(body: stable)])
        let breaking = GitHubReleases(repo: "malagic99/fable") { request in
            guard request.url?.lastPathComponent == "latest" else { throw URLError(.networkConnectionLost) }
            return try await latest.answer(request)
        }
        #expect(try await AppUpdateChecker.fetchLatestRelease(from: breaking).version == "1.5.0")
        // One unreadable entry doesn't cost the others.
        #expect(try await newestFable([Self.firstPage: Self.list([#"{"tag_name": 7}"#, "null", stable])]) == "1.5.0")
    }

    /// Never "up to date" when nobody knows.
    @Test(arguments: [
        #"{"message": "Something else"}"#, "<html>Sign in to the hotel's network</html>", "", "[]", "[1, 2]",
        #"[{"tag_name": "nightly", "html_url": "https://github.com/malagic99/fable", "draft": false, "prerelease": false}]"#,
    ])
    func anAnswerThatMakesNoSenseIsAnError(body: String) async throws {
        await #expect(throws: UpdateError.unexpectedAnswer) {
            try await newestFable([Self.firstPage: .init(body: body), "releases/latest": .init(body: body)])
        }
        let checker = AppUpdateChecker(github: GitHubReleases(repo: "o/r", load: GitHub([Self.firstPage: .init(body: body)]).load))
        await checker.check()
        #expect(checker.available == nil)
        #expect(checker.lastError == UpdateError.unexpectedAnswer.localizedDescription)
    }

    @Test
    func theCheckerOffersTheStableRelease() async throws {
        let checker = AppUpdateChecker(github: GitHubReleases(repo: "malagic99/fable", load: GitHub([
            Self.firstPage: Self.list([Self.release("v9999.1.0", prerelease: true), Self.release("v9999.0.0")]),
        ]).load))
        await checker.check()
        #expect(checker.available?.version == "9999.0.0")
        #expect(checker.available?.url.absoluteString == "https://github.com/malagic99/fable/releases/tag/v9999.0.0")
        #expect(checker.lastError == nil)
    }

    @Test
    func afterTooManyRequestsGitHubIsLeftAlone() async throws {
        let reset = Int(Date.now.timeIntervalSince1970) + 1800
        let limited = GitHub.Answer(status: 403, body: #"{"message": "API rate limit exceeded"}"#,
                                    headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "\(reset)"])
        let github = GitHub(["releases/latest": limited, Self.firstPage: limited])
        let checker = AppUpdateChecker(github: GitHubReleases(repo: "malagic99/fable", load: github.load))
        await checker.check()
        #expect(await github.asked == ["releases/latest"])
        let said = checker.lastError
        #expect(said == UpdateError.tooManyRequests(until: Date(timeIntervalSince1970: TimeInterval(reset))).localizedDescription)
        await checker.checkIfDue(force: true)
        #expect(await github.asked.count == 1)
        #expect(checker.lastError == said)
    }

    @Test
    func aLimitNeverLastsLongerThanAnHour() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func until(_ status: Int, _ headers: [String: String]) throws -> TimeInterval? {
            let url = try #require(URL(string: "https://api.github.com"))
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
            return GitHubReleases.limitedUntil(response, now: now)?.timeIntervalSince(now)
        }
        #expect(try until(429, ["Retry-After": "90"]) == 90)
        #expect(try until(403, ["Retry-After": "90"]) == 90)
        #expect(try until(429, [:]) == 3600)
        #expect(try until(403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "9900000000"]) == 3600)
        #expect(try until(403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1700000000"]) == 60)
        // Refused for another reason.
        #expect(try until(403, ["X-RateLimit-Remaining": "41"]) == nil)
        #expect(try until(500, [:]) == nil)
    }

    // MARK: Wine

    private static let wineRepo = "Gcenx/macOS_Wine_builds"

    private static func wine(_ version: String, flavour: String = "devel", suffix: String = "macos-x64.tar.xz",
                             prerelease: Bool = false, published: String = "2026-11-02T18:04:11Z",
                             digest: String? = "sha256:\(sha)") -> String {
        release(version, of: wineRepo, prerelease: prerelease, published: published, files: [
            "wine-\(flavour)-\(version)-\(suffix)", "wine-staging-\(version)-\(suffix)",
        ], digest: digest)
    }

    private func check(_ answers: [String: GitHub.Answer], installed: String? = nil) async throws -> (manager: UpdateManager, github: GitHub) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "FableUpdates-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        if let installed {
            try FileManager.default.createDirectory(at: folder.appending(path: "wine/\(installed)"), withIntermediateDirectories: true)
        }
        let github = GitHub(answers)
        let manager = UpdateManager(
            componentManager: ComponentManager(componentsDirectory: folder, downloadsDirectory: folder),
            catalog: try .loadBundled(), load: github.load)
        await manager.checkForUpdates()
        return (manager, github)
    }

    /// The bug: the name looked for was one the project no longer uses.
    @Test
    func theWineLookedForIsTheOneFableInstalls() throws {
        let wine = try #require(try VersionCatalog.loadBundled().wine)
        let source = try #require(UpdateManager.Source(wine))
        #expect(source == .init(repo: Self.wineRepo, assetPrefix: "wine-devel-", assetSuffix: "-macos-x64.tar.xz", displayName: "Wine Devel"))
    }

    @Test
    func aNewerWineIsFound() async throws {
        let (manager, _) = try await check([Self.firstPage: Self.list([
            Self.wine("11.23", prerelease: true), Self.wine("11.21"), Self.wine("11.20"), Self.wine("11.0_2", flavour: "stable"),
        ])], installed: "11.10_1")
        let update = try #require(manager.available["wine"])
        #expect(update.version == "11.21")
        #expect(update.sha256 == Self.sha)
        #expect(update.url.absoluteString
            == "https://github.com/\(Self.wineRepo)/releases/download/11.21/wine-devel-11.21-macos-x64.tar.xz")
        #expect(manager.lastError == nil)
    }

    @Test(arguments: ["11.10_1", "11.21", "11.30", "12.0"])
    func anOlderOrTheSameWineIsNeverOffered(installed: String) async throws {
        let releases = installed == "11.10_1" ? [Self.wine("11.10"), Self.wine("11.9")] : [Self.wine("11.21"), Self.wine("11.20")]
        let (manager, _) = try await check([Self.firstPage: Self.list(releases)], installed: installed)
        #expect(manager.available.isEmpty)
        #expect(manager.lastError == nil)
    }

    /// The highest version counts, not the one released last.
    @Test
    func aLateFixForAnOlderWineDoesNotHideTheNewest() async throws {
        let (manager, _) = try await check([Self.firstPage: Self.list([Self.wine("11.12_1"), Self.wine("11.21")])], installed: "11.10_1")
        #expect(manager.available["wine"]?.version == "11.21")
    }

    @Test
    func aNewerWineThatCannotBeUsedIsSaidNotOffered() async throws {
        let old = Self.wine("11.10")
        let unusable = [
            Self.wine("11.21", suffix: "darwin-x86_64.tar.xz"), Self.wine("11.21", digest: nil),
            Self.wine("11.21", digest: "sha256:abcd"),
            // Its file is of another version than it says.
            Self.release("11.21", of: Self.wineRepo, files: ["wine-devel-11.9-macos-x64.tar.xz"]),
            // Not from the project's own releases.
            Self.wine("11.21").replacing("https://github.com/Gcenx/", with: "https://example.com/Gcenx/"),
        ]
        for newer in unusable {
            let (manager, _) = try await check([Self.firstPage: Self.list([newer, old])], installed: "11.10_1")
            #expect(manager.available.isEmpty)
            #expect(manager.lastError == UpdateError.noKnownWineFile.localizedDescription)
        }
        // Every file has another name, the old ones too.
        let (renamed, _) = try await check([Self.firstPage: Self.list([Self.wine("11.21", flavour: "dev")])], installed: "11.10_1")
        #expect(renamed.lastError == UpdateError.noKnownWineFile.localizedDescription)
        // Two newer ones without such a file: the name has changed since.
        let (since, _) = try await check([Self.firstPage: Self.list(
            [Self.wine("11.21", flavour: "dev"), Self.wine("11.20", flavour: "dev"), old])], installed: "11.10_1")
        #expect(since.lastError == UpdateError.noKnownWineFile.localizedDescription)
        // Nothing but pre-releases, with the names Fable knows.
        let (early, _) = try await check([Self.firstPage: Self.list(
            [Self.wine("11.21", prerelease: true), Self.wine("11.10", prerelease: true)])], installed: "11.10_1")
        #expect(early.available.isEmpty)
        #expect(early.lastError == nil)
        // Of these, there is nothing to say yet.
        let recent = Date.now.addingTimeInterval(-3600).formatted(.iso8601)
        for quiet in [Self.wine("12.0", flavour: "stable"), Self.wine("11.22", published: recent), Self.wine("11.22", prerelease: true)] {
            let (manager, _) = try await check([Self.firstPage: Self.list([quiet, old])], installed: "11.10_1")
            #expect(manager.available.isEmpty)
            #expect(manager.lastError == nil)
        }
    }

    @Test
    func furtherPagesAreReadOnlyWhenNeeded() async throws {
        let others = Self.list((1...100).map { Self.wine("10.\($0)", flavour: "stable") })
        let (manager, github) = try await check(
            [Self.firstPage: others, Self.secondPage: Self.list([Self.wine("11.21")])], installed: "11.10_1")
        #expect(manager.available["wine"]?.version == "11.21")
        #expect(await github.asked == [Self.firstPage, Self.secondPage])

        let full = Self.list((1...100).map { Self.wine("10.\($0)") })
        let (_, once) = try await check([Self.firstPage: full], installed: "11.10_1")
        #expect(await once.asked == [Self.firstPage])

        // It gives up at some point.
        let endless = Dictionary(uniqueKeysWithValues: (1...9).map { ("releases?per_page=100&page=\($0)", others) })
        let (_, patient) = try await check(endless, installed: "11.10_1")
        #expect(await patient.asked.count == 3)
    }

    @Test
    func wineChecksStopWhenGitHubSaysSo() async throws {
        let limited = GitHub.Answer(status: 429, body: "", headers: ["Retry-After": "600"])
        let (manager, github) = try await check([Self.firstPage: limited])
        await manager.checkForUpdates()
        #expect(await github.asked.count == 1)
        #expect(manager.available.isEmpty)
        #expect(manager.lastError != nil)

        let (failing, _) = try await check([Self.firstPage: .init(status: 500, body: "")])
        #expect(failing.lastError == UpdateError.badStatus(500).localizedDescription)
        let (strange, _) = try await check([Self.firstPage: .init(body: "<html></html>")])
        #expect(strange.lastError == UpdateError.unexpectedAnswer.localizedDescription)
    }

    /// The version becomes the name of a folder.
    @Test
    func onlyPlainVersionsAreVersions() {
        for (tag, version) in [("v1.4.5", "1.4.5"), ("11.0_1", "11.0_1"), ("11.10", "11.10"), ("12", "12")] {
            #expect(VersionCompare.plainVersion(tag) == version)
        }
        for tag in ["", "v", "11.12-rc1", "dxmt-0.80-fable.2", "../11.12", "11.12/..", "11.12\n", "11..12", "latest", "١١.١"] {
            #expect(VersionCompare.plainVersion(tag) == nil, "\(tag)")
        }
    }
}

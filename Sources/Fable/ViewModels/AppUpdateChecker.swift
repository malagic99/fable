import Foundation
import SwiftUI

/// Polls GitHub releases for a newer Fable build and surfaces it as a
/// banner. Signing/notarization is out of scope — this just points the
/// user at the release page; install is a manual download until we have
/// a Developer ID.
@MainActor
final class AppUpdateChecker: ObservableObject {
    struct Release: Hashable, Sendable {
        let tagName: String
        /// "v0.2.0" → "0.2.0".
        let version: String
        let displayName: String
        let url: URL
        let body: String
    }

    @Published private(set) var available: Release?
    @Published private(set) var isChecking = false
    @Published private(set) var lastChecked: Date?
    @Published private(set) var lastError: String?

    /// User dismissed this version's banner — don't show it again until
    /// a newer one ships. Backed by UserDefaults so it survives relaunch.
    @AppStorage("appUpdateSkippedVersion") private var skippedVersion: String = ""

    static let repo = "malagic99/fable"

    private let github: GitHubReleases
    /// GitHub takes no more requests before then.
    private var pausedUntil: Date?

    init(github: GitHubReleases = GitHubReleases(repo: AppUpdateChecker.repo)) {
        self.github = github
    }

    /// `CFBundleShortVersionString`. Falls back to "0" so the comparator
    /// always treats released builds as newer in dev builds.
    nonisolated static let currentVersion: String = {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"
    }()

    /// Once an hour at most, unless `force` is true.
    func checkIfDue(force: Bool = false) async {
        if !force, let lastChecked, Date().timeIntervalSince(lastChecked) < 3600 {
            return
        }
        await check()
    }

    func check() async {
        guard !isChecking else { return }
        isChecking = true
        lastError = nil
        defer {
            isChecking = false
            lastChecked = .now
        }

        do {
            if let pausedUntil, pausedUntil > .now { throw UpdateError.tooManyRequests(until: pausedUntil) }
            applyResult(try await Self.fetchLatestRelease(from: github))
        } catch {
            if case UpdateError.tooManyRequests(let until) = error { pausedUntil = until }
            // Network failure / 404 / private repo are all "unknown" —
            // don't pester the user, just remember the error for the
            // Settings tab to surface if asked.
            lastError = error.localizedDescription
            available = nil
        }
    }

    func dismissBanner() {
        // Dismiss for this session only — the next launch will check again.
        available = nil
    }

    func skipThisVersion() {
        if let available {
            skippedVersion = available.version
        }
        available = nil
    }

    /// Open in the user's default browser. The download link is the
    /// release page itself, since asset names will change over time.
    func openInBrowser() {
        guard let available else { return }
        NSWorkspace.shared.open(available.url)
    }

    // MARK: Internals

    private func applyResult(_ release: Release?) {
        guard let release else {
            available = nil
            return
        }
        guard VersionCompare.isNewer(release.version, than: Self.currentVersion) else {
            available = nil
            return
        }
        if release.version == skippedVersion {
            available = nil
            return
        }
        available = release
    }

    /// The newest stable release, however many pre-releases came after it.
    ///
    /// Asks for the latest release and for the list. The first alone would do
    /// if nobody ever marked the wrong release as the latest one. The list
    /// alone stopped at its 10 newest entries before, so that pre-releases
    /// could push the stable one out.
    nonisolated static func fetchLatestRelease(from github: GitHubReleases) async throws -> Release {
        var found: [GitHubReleases.Release] = []
        var failure: (any Error)?
        do {
            if let latest = try await github.latest() { found.append(latest) }
        } catch let error as UpdateError {
            // Asking on would only make it longer.
            if case .tooManyRequests = error { throw error }
            failure = error
        }
        do {
            for page in 1...3 {
                let (releases, hasMore) = try await github.list(page: page)
                found += releases
                if newestStable(in: found) != nil || !hasMore { break }
            }
        } catch {
            failure = error
        }
        if let newest = newestStable(in: found) { return newest }
        // "Up to date" would be a guess.
        throw failure ?? UpdateError.unexpectedAnswer
    }

    /// Pure parsing step.
    nonisolated static func parseLatest(fromReleasesJSON data: Data) throws -> Release? {
        newestStable(in: try GitHubReleases.decodeList(data).releases)
    }

    /// The highest version among the full releases. Other things are released
    /// in the same place (DXMT builds, test apps): their tags aren't versions.
    nonisolated private static func newestStable(in releases: [GitHubReleases.Release]) -> Release? {
        releases.compactMap { release -> Release? in
            guard release.draft != true, release.prerelease != true,
                  let version = release.version, let page = release.page else { return nil }
            return Release(tagName: release.tagName, version: version, displayName: release.name ?? release.tagName,
                           url: page, body: release.body ?? "")
        }
        .max { VersionCompare.isNewer($1.version, than: $0.version) }
    }
}

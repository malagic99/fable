import Foundation

/// Checks GitHub for newer component releases and installs them.
/// Checksums come from GitHub's own asset digests, so updates stay
/// verified even though they're newer than the pinned versions.json.
///
/// That digest proves the download arrived intact, not who published it:
/// it comes from the same release as the file. Wine publishes no
/// signatures, so there is no second source to check against. What Fable
/// can do instead: offer only full releases (no pre-releases or drafts),
/// only files hosted by that project's own releases, and only once a
/// release has been public for ``minimumReleaseAge`` — long enough for a
/// bad release from a hijacked account to be noticed and pulled first.
///
/// Where to look and what the file is called come from versions.json, from
/// the address of the Wine that Fable installs (see ``Source``). The name used
/// to be written here too, and nobody noticed when the project changed it.
///
/// DXMT isn't checked: Fable ships its own patched native-mode build
/// (scripts/build-dxmt.sh), and upstream's builtin release doesn't work the
/// way Fable loads DXMT. It moves with versions.json instead.
@MainActor
final class UpdateManager: ObservableObject {
    /// Newer-than-installed components found by the last check.
    @Published private(set) var available: [String: VersionCatalog.Component] = [:]
    @Published private(set) var isChecking = false
    @Published private(set) var lastChecked: Date?
    @Published private(set) var lastError: String?

    /// How long a release must have been public before it's offered.
    nonisolated static let minimumReleaseAge: TimeInterval = 7 * 24 * 60 * 60

    let componentManager: ComponentManager
    let catalog: VersionCatalog

    private let load: GitHubReleases.Load?
    /// GitHub takes no more requests before then.
    private var pausedUntil: Date?

    /// - `load`: stands in for the network in tests.
    init(componentManager: ComponentManager, catalog: VersionCatalog, load: GitHubReleases.Load? = nil) {
        self.componentManager = componentManager
        self.catalog = catalog
        self.load = load
    }

    /// The version currently on disk for a component, if any.
    func installedVersion(of id: String) -> String? {
        componentManager.newestInstalledDirectory(for: id)?.lastPathComponent
    }

    // MARK: Checking

    func checkForUpdates() async {
        isChecking = true
        lastError = nil
        defer {
            isChecking = false
            lastChecked = .now
        }

        do {
            if let pausedUntil, pausedUntil > .now { throw UpdateError.tooManyRequests(until: pausedUntil) }
            guard let wine = catalog.wine, let source = Source(wine) else { throw UpdateError.noKnownWineFile }
            var github = GitHubReleases(repo: source.repo)
            if let load { github.load = load }
            let update = try await Self.findUpdate(
                from: source, on: github, newerThan: installedVersion(of: WineManager.componentID) ?? wine.version)
            available = update.map { [WineManager.componentID: $0] } ?? [:]
        } catch {
            if case UpdateError.tooManyRequests(let until) = error { pausedUntil = until }
            lastError = error.localizedDescription
        }
    }

    /// Installs an available update (or anything else) through the
    /// component manager.
    func install(_ component: VersionCatalog.Component, id: String) async throws {
        try await componentManager.install(id: id, component: component)
        available[id] = nil
    }

    // MARK: GitHub

    /// Where a component is released and what its files are called, read off
    /// the address in versions.json:
    /// `…/<repo>/releases/download/<tag>/<prefix><version><suffix>`.
    struct Source: Equatable {
        let repo: String
        let assetPrefix: String
        let assetSuffix: String
        let displayName: String
    }

    /// The newest release that is newer than `current` and can be installed,
    /// or nil when there is none. Throws when it can't tell.
    nonisolated static func findUpdate(
        from source: Source, on github: GitHubReleases, newerThan current: String, now: Date = .now
    ) async throws -> VersionCatalog.Component? {
        var seen: [GitHubReleases.Release] = []
        var newest: VersionCatalog.Component?
        for page in 1...3 {
            let (releases, hasMore) = try await github.list(page: page)
            seen += releases
            newest = component(in: seen, from: source, now: now)
            // What comes after it is older.
            if newest != nil || !hasMore { break }
        }
        if let newest, VersionCompare.isNewer(newest.version, than: current) { return newest }
        // One with such a file under another name, or without a checksum,
        // must not pass for "up to date". A single newer release without any
        // such file can be of another kind (the stable Wine). When there are
        // more, the project has most likely changed the name.
        let newer = seen.filter { release in
            release.version.map { VersionCompare.isNewer($0, than: current) } == true && isOldEnough(release, now: now)
        }
        let missed = newer.count > 1 || newer.contains { $0.assets.contains { $0.name.hasPrefix(source.assetPrefix) } }
        // Pre-releases and recent ones aren't offered, but they show that the
        // name is still the right one.
        let nameIsUsed = seen.contains { release in
            release.assets.contains { source.matches($0.name, version: release.version ?? "") }
        }
        if missed || !nameIsUsed { throw UpdateError.noKnownWineFile }
        return nil
    }

    /// Pure parsing step, separated for testability.
    nonisolated static func component(
        fromReleasesJSON data: Data,
        repo: String,
        assetPrefix: String,
        assetSuffix: String,
        displayName: String,
        now: Date = .now
    ) throws -> VersionCatalog.Component? {
        component(
            in: try GitHubReleases.decodeList(data).releases,
            from: Source(repo: repo, assetPrefix: assetPrefix, assetSuffix: assetSuffix, displayName: displayName),
            now: now)
    }

    /// A full release that has been public for a while.
    nonisolated private static func isOldEnough(_ release: GitHubReleases.Release, now: Date) -> Bool {
        // Pre-releases and drafts are for testers, not everyone. A missing
        // flag counts as set, and one of unknown age as too new.
        guard release.prerelease == false, release.draft == false, let published = release.publishedAt else { return false }
        return now.timeIntervalSince(published) >= minimumReleaseAge
    }

    /// The highest version with a file that Fable knows and can verify.
    nonisolated private static func component(
        in releases: [GitHubReleases.Release], from source: Source, now: Date
    ) -> VersionCatalog.Component? {
        let ownDownloads = "https://github.com/\(source.repo)/releases/download/".lowercased()
        return releases.compactMap { release -> VersionCatalog.Component? in
            guard let version = release.version, isOldEnough(release, now: now) else { return nil }
            guard let asset = release.assets.first(where: { source.matches($0.name, version: version) }) else { return nil }
            // Only the project's own release files, over HTTPS.
            guard asset.browser_download_url.absoluteString.lowercased().hasPrefix(ownDownloads) else { return nil }
            // No SHA-256 digest from GitHub = nothing to verify the download
            // against, so it isn't offered (older assets predate digests).
            guard let digest = asset.digest, digest.hasPrefix("sha256:"),
                  case let sha256 = String(digest.dropFirst("sha256:".count)),
                  ChecksumVerifier.isPinned(sha256)
            else { return nil }
            return VersionCatalog.Component(
                name: source.displayName, version: version, url: asset.browser_download_url, sha256: sha256)
        }
        .max { VersionCompare.isNewer($1.version, than: $0.version) }
    }
}

extension UpdateManager.Source {
    init?(_ component: VersionCatalog.Component) {
        let parts = component.url.pathComponents  // "/", owner, project, "releases", "download", tag, file
        guard component.url.scheme == "https", component.url.host() == "github.com",
              parts.count == 7, parts[3] == "releases", parts[4] == "download",
              let version = VersionCompare.plainVersion(parts[5]),
              let place = parts[6].range(of: version), place.lowerBound > parts[6].startIndex else { return nil }
        self.init(repo: "\(parts[1])/\(parts[2])", assetPrefix: String(parts[6][..<place.lowerBound]),
                  assetSuffix: String(parts[6][place.upperBound...]), displayName: component.name)
    }

    /// Whether a release's file is this component in that very version. The
    /// project's second build of one, "11.0_1", may be called "11.0" in there.
    func matches(_ file: String, version: String) -> Bool {
        guard file.count > assetPrefix.count + assetSuffix.count,
              file.hasPrefix(assetPrefix), file.hasSuffix(assetSuffix) else { return false }
        let inName = file.dropFirst(assetPrefix.count).dropLast(assetSuffix.count)
        return inName == version || version.hasPrefix(inName + "_")
    }
}

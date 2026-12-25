import Foundation

/// What a backend picker offers, and what it says about each entry.
///
/// The list is grouped, not filtered by guesswork: the main group is what
/// suits most games on any Apple Silicon Mac, "other engines" holds the
/// specialist and legacy ones. The notes beside each entry say what is
/// installed and what has been proven on this Mac, and for DXVK that it
/// failed elsewhere.
enum BackendChoices {
    /// The free flagship first, then DirectX 10/11 over Metal, then Wine's own
    /// Direct3D for older games.
    static let main: [GraphicsBackend] = [.sikarugir, .dxmt, .off]

    /// Specialist and legacy engines. CrossOver is listed only when it's
    /// installed, since it's the user's own paid copy.
    static func other(crossOverInstalled: Bool) -> [GraphicsBackend] {
        [.sikarugir11, .dxvk, .gptk] + (crossOverInstalled ? [.crossover] : [])
    }

    /// The two groups for a picker. A backend already chosen (`current`)
    /// always appears, even one the groups would leave out (CrossOver after
    /// it was uninstalled).
    static func groups(current: GraphicsBackend?, crossOverInstalled: Bool) -> (main: [GraphicsBackend], other: [GraphicsBackend]) {
        var other = other(crossOverInstalled: crossOverInstalled)
        if let current, !main.contains(current), !other.contains(current) { other.append(current) }
        return (main, other)
    }

    /// What the latest engine test says about a backend's engine on this Mac.
    enum EngineTest: Equatable {
        /// Every rung passed, up to a frame shown in a window.
        case checked
        /// A rung failed.
        case failed

        /// Nil when there's no result, or one that proves nothing either way
        /// (unsupported, not reached, or from before the window rung).
        init?(_ result: CanaryResult?) {
            guard let result else { return nil }
            if result.provesRuntime { self = .checked } else if result.hasFailure { self = .failed } else { return nil }
        }
    }

    /// The picker line: the backend's name and, after a separator, what
    /// applies on this Mac — its engine test, for DXVK without one that it
    /// failed in Fable's, or that it needs a one-time install first.
    static func label(_ backend: GraphicsBackend, engineTest: EngineTest?, needsInstall: Bool = false) -> String {
        var notes: [String] = []
        switch engineTest {
        case .checked: notes.append(L10n.string("backend.note.checked"))
        case .failed: notes.append(L10n.string("backend.note.test_failed"))
        case nil:
            // None of the versions tried could draw: `dxvk-needs-geometry-shaders`
            // in docs/known-issues.json. A test on this Mac says more.
            if backend == .dxvk { notes.append(L10n.string("backend.note.failed_elsewhere")) }
        }
        if needsInstall { notes.append(L10n.string("backend.note.needs_install")) }
        return ([backend.displayName] + notes).joined(separator: " · ")
    }
}

/// The backend Fable recommends for one game, and why. Built from what the
/// compatibility banner already knows — a recipe, then markers in the game's
/// folder, then Fable's default — and shown with its reason; applying it is
/// always the user's click.
struct BackendRecommendation: Equatable {
    enum Reason: Equatable {
        /// A tested setup for this game (by recipe name) uses it.
        case recipe(String)
        /// One that a file brought, or that Fable has no play to back, does.
        case unconfirmedRecipe(String)
        /// The game's folder shows something (a finding's title) that needs
        /// a modern DirectX 12 path.
        case marker(String)
        /// Nothing specific: Fable's default for most games.
        case flagship
    }

    let backend: GraphicsBackend
    let reason: Reason

    /// Finding ids that mean a modern DirectX 12 path — the same set
    /// ``SmartBackendSelector`` acts on.
    static let modernMarkers: Set<String> = ["streamline", "directstorage", "denuvo-heuristic"]

    /// Nil when a known blocker means no backend will help.
    ///
    /// Sikarugir counts as available even before it's on disk: Play downloads
    /// it (``GameLauncher/prepareEngine(for:in:onOtherEngine:)``), so the free flagship is
    /// recommended even when CrossOver is installed.
    static func make(
        recipe: GameRecipe?, findings: [CompatibilityFinding], crossOverAvailable: Bool
    ) -> BackendRecommendation? {
        if findings.contains(where: { $0.severity == .knownBlocker }) { return nil }
        if let recipe {
            return BackendRecommendation(
                backend: recipe.backend,
                reason: recipe.isConfirmed ? .recipe(recipe.name) : .unconfirmedRecipe(recipe.name))
        }
        guard let backend = CompatibilityScanner.recommendedBackend(
            for: findings, crossOverAvailable: crossOverAvailable, sikarugirAvailable: true)
        else { return nil }
        if let marker = findings.first(where: { modernMarkers.contains($0.id) }) {
            return BackendRecommendation(backend: backend, reason: .marker(marker.title))
        }
        return BackendRecommendation(backend: backend, reason: .flagship)
    }

    var text: String {
        switch reason {
        case .recipe:
            L10n.string("backend.recommended.recipe", backend.shortName)
        case .unconfirmedRecipe:
            L10n.string("backend.recommended.unconfirmed_recipe", backend.shortName)
        case .marker(let title):
            L10n.string("backend.recommended.marker", backend.shortName, title)
        case .flagship:
            L10n.string("backend.recommended.flagship", backend.shortName)
        }
    }
}

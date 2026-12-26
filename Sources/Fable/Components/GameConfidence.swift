import SwiftUI

/// The at-a-glance verdict a cover carries in the Gamer interface: will this
/// game run? Synthesized from what Fable already knows — the recipe catalogs
/// (a match in Fable's own means someone verified this exact setup) and the quirk system's
/// anti-cheat findings. Honest by construction: no signal → unknown, never a
/// fake green.
enum GameConfidence: Equatable, Hashable, CaseIterable {
    /// A known-good recipe matches this game.
    case verified
    /// A tested setup exists, on another backend than this one.
    case caveat
    /// Its anti-cheat only stands in the way online: single-player may work.
    /// The list says nothing about the rest of the game, so neither does this.
    case limited
    /// A known blocker — kernel anti-cheat that won't run under Wine.
    case blocked
    /// Real tracked sessions on THIS Mac, the last without a crash. Claims
    /// exactly what we know — "it ran" — not "it's perfect": a game can
    /// accumulate playtime while rendering wrong (Absolute Drift's white
    /// screen taught that), so this never upgrades to verified on its own.
    case played
    /// The engine this game runs on passed Fable's engine test on this Mac,
    /// up to showing a frame in a window — the runtime is proven, the game
    /// isn't. Below `played`: real play outranks a synthetic test.
    case engineChecked
    /// No signal either way.
    case unknown

    /// Tracked playtime below this is a launch attempt, not evidence.
    static let playedEvidenceSeconds: Double = 15 * 60

    /// Why a verdict was reached — shown beside it, because a label alone
    /// asks to be trusted and this is what lets a player check it.
    enum Evidence: Equatable {
        case blocker(String)
        case caveat(String)
        /// A tested setup, and this bottle runs it.
        case recipe(name: String, backend: GraphicsBackend)
        /// A tested setup exists, but for a different backend than this one.
        case recipeForOtherBackend(tested: GraphicsBackend, current: GraphicsBackend)
        /// Tracked play on this Mac (on `engine`, when known).
        case played(seconds: Double, engine: String?)
        /// As `played`, but the game was updated since it last ran well. An
        /// update rarely breaks a game, so the label stays, and this says it.
        case playedBeforeUpdate(seconds: Double, engine: String)
        /// The last run crashed, and the version on the disk isn't the one
        /// that ran well here.
        case crashedSinceUpdate
        /// The bottle's engine (`engine`) passed every rung of the engine test,
        /// the window rung included, on `date`.
        case engineChecked(engine: String, date: Date)
        /// The bottle's engine failed the engine test at `step` (a rung id).
        case engineTestFailed(step: CanaryRung.ID)
        /// Someone shared a setup for this game, or Fable's own has no play to
        /// back it. The game wasn't played here.
        case unconfirmedRecipe(name: String, backend: GraphicsBackend)
        /// Nothing to go on. `secondsElsewhere` is play on a different engine
        /// than the one in use now — real, but not evidence for this one.
        case none(secondsHere: Double, secondsElsewhere: Double, crashed: Bool)

        var text: String {
            switch self {
            case .blocker(let title), .caveat(let title):
                return title
            case .recipe(_, let backend):
                return L10n.string("evidence.recipe", backend.shortName)
            case .recipeForOtherBackend(let tested, let current):
                return L10n.string("evidence.recipe_other_backend", tested.shortName, current.shortName)
            case .played(let seconds, let engine):
                let time = Self.duration(seconds)
                if let engine {
                    return L10n.string("evidence.played_on", time, BottleRuntime.displayName(forEngineKey: engine))
                }
                return L10n.string("evidence.played", time)
            case .playedBeforeUpdate(let seconds, let engine):
                return L10n.string(
                    "evidence.played_before_update", Self.duration(seconds), BottleRuntime.displayName(forEngineKey: engine))
            case .crashedSinceUpdate:
                return L10n.string("evidence.crashed_since_update")
            case .engineChecked(let engine, let date):
                return L10n.string(
                    "evidence.engine_checked", BottleRuntime.displayName(forEngineKey: engine),
                    date.formatted(date: .abbreviated, time: .omitted))
            case .engineTestFailed(let step):
                return L10n.string("evidence.engine_test_failed", L10n.string("canary.rung.\(step.rawValue)"))
            case .unconfirmedRecipe(_, let backend):
                return L10n.string("evidence.unconfirmed_recipe", backend.shortName)
            case .none(let here, let elsewhere, let crashed):
                if crashed { return L10n.string("evidence.crashed") }
                if elsewhere >= GameConfidence.playedEvidenceSeconds {
                    return L10n.string("evidence.played_other_engine", Self.duration(elsewhere))
                }
                if here + elsewhere > 0 { return L10n.string("evidence.little_play", Self.duration(here + elsewhere)) }
                return L10n.string("evidence.none")
            }
        }

        static func duration(_ seconds: Double) -> String {
            let formatter = DateComponentsFormatter()
            formatter.unitsStyle = .abbreviated
            formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
            return formatter.string(from: max(60, seconds)) ?? "\(Int(seconds / 60)) min"
        }
    }

    struct Assessment: Equatable {
        let confidence: GameConfidence
        let evidence: Evidence
    }

    /// The verdict with its reason, for one game in one bottle.
    @MainActor
    static func assessment(
        _ game: Game, in bottle: Bottle, recipes: UserRecipeStore, quirks: QuirkService,
        stats: GameStatsStore.Stats? = nil, bottles: URL = AppPaths.bottles,
        engineTest: @MainActor (GraphicsBackend, String) -> CanaryResult? = {
            CanaryStore.latestCached(backend: $0, engineKey: $1)
        }
    ) -> Assessment {
        let backend = game.graphicsBackend ?? bottle.graphicsBackend
        // No recipe was tested on an engine this Fable doesn't know.
        let recipe = bottle.unknownBackend(for: game) != nil ? nil
            : recipes.bestRecipe(forExecutablePath: game.executablePath)
        let engineKey = bottle.runtime?.engineKey(for: backend)
        let testedKey = EngineCanary.testedKey(
            engineKey: engineKey, backend: backend,
            driveC: bottles.appending(path: "\(bottle.id.uuidString)/prefix/drive_c", directoryHint: .isDirectory))
        return assessment(
            recipe: recipe, backend: backend,
            findings: quirks.findings(forGameNamed: game.name), stats: stats,
            engineKey: engineKey, testedKey: testedKey,
            engineTest: testedKey.flatMap { engineTest(backend, $0) })
    }

    /// Pure, so the rules are tested without a bottle. A blocker always wins
    /// (an anti-cheat that won't run trumps a recipe for the game around
    /// it); then its limits online; then a tested recipe; then real observed sessions;
    /// otherwise unknown — with two honesty rules on top:
    ///
    /// A recipe only earns `verified` when the game runs on the backend the
    /// recipe was tested on. Otherwise the green tick would vouch for a setup
    /// nobody tried — Ace Combat 8 is verified on Sikarugir 11 and crashes at
    /// Denuvo's first check on Wine 10. It reads as "works with tweaks": the
    /// tweak is switching backend.
    ///
    /// A recipe that isn't confirmed only gives a reason, never a label.
    ///
    /// A crash only counts on the backend it happened on, and play time only on
    /// the engine in use now. A bottle moved to a
    /// newer engine has not been played there.
    ///
    /// An engine test (`engineTest`, the latest one for this backend and
    /// engine) lifts an otherwise untested game to `engineChecked` only when
    /// it reached a frame shown in a window — a test that stopped at device
    /// creation passed a DXMT that couldn't draw (v1.3.11) — and only for the
    /// engine the bottle uses (`testedKey`, or `engineKey` if left out). A failed test is named in the
    /// reason. A crash on this Mac outranks both.
    static func assessment(
        recipe: GameRecipe?, backend: GraphicsBackend?, findings: [CompatibilityFinding],
        stats: GameStatsStore.Stats? = nil, engineKey: String? = nil,
        testedKey: String? = nil, engineTest: CanaryResult? = nil
    ) -> Assessment {
        if let blocker = findings.first(where: { $0.severity == .knownBlocker }) {
            return Assessment(confidence: .blocked, evidence: .blocker(blocker.title))
        }
        if let caveat = findings.first(where: { $0.severity == .caveat }) {
            return Assessment(confidence: .limited, evidence: .caveat(caveat.title))
        }
        if let recipe, recipe.isConfirmed {
            guard let backend, backend != recipe.backend else {
                return Assessment(
                    confidence: .verified,
                    evidence: .recipe(name: recipe.name, backend: recipe.backend))
            }
            return Assessment(
                confidence: .caveat,
                evidence: .recipeForOtherBackend(tested: recipe.backend, current: backend))
        }
        let crashed = stats?.crashed(on: backend) ?? false
        let here = stats?.evidenceSeconds(onEngine: engineKey, backend: backend) ?? 0
        let wasUpdated = stats?.wasUpdated(sinceOn: engineKey) ?? false
        if here >= playedEvidenceSeconds, !crashed {
            if wasUpdated, let engineKey {
                return Assessment(confidence: .played, evidence: .playedBeforeUpdate(seconds: here, engine: engineKey))
            }
            return Assessment(confidence: .played, evidence: .played(seconds: here, engine: engineKey))
        }
        if !crashed, let engineKey, let engineTest, engineTest.engineKey == testedKey ?? engineKey {
            if engineTest.provesRuntime {
                return Assessment(
                    confidence: .engineChecked,
                    evidence: .engineChecked(engine: engineKey, date: engineTest.date))
            }
            if engineTest.hasFailure, let step = engineTest.firstProblem?.id {
                return Assessment(confidence: .unknown, evidence: .engineTestFailed(step: step))
            }
        }
        if crashed, wasUpdated { return Assessment(confidence: .unknown, evidence: .crashedSinceUpdate) }
        let elsewhere = max(0, (stats?.totalSeconds ?? 0) - here)
        if let recipe, !crashed, here + elsewhere == 0 {
            return Assessment(
                confidence: .unknown, evidence: .unconfirmedRecipe(name: recipe.name, backend: recipe.backend))
        }
        return Assessment(
            confidence: .unknown,
            evidence: .none(secondsHere: here, secondsElsewhere: elsewhere, crashed: crashed))
    }

    var tint: Color {
        switch self {
        case .verified: .green
        case .caveat, .limited: .orange
        case .blocked: .red
        case .played: .blue
        case .engineChecked: .teal
        case .unknown: .secondary
        }
    }

    var label: String {
        L10n.string("confidence.\(String(describing: self))")
    }
}

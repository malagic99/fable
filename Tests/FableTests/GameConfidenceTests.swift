import Foundation
import Testing
@testable import Fable

/// The cover wall's confidence verdict + the interface-style setting.
@Suite struct GameConfidenceTests {
    /// The rules through the one function the app uses. `hasRecipe` stands
    /// for a recipe whose backend isn't known to differ from the game's.
    private func assess(
        hasRecipe: Bool, findings: [CompatibilityFinding], stats: GameStatsStore.Stats? = nil
    ) -> GameConfidence {
        let recipe = GameRecipe(
            name: "R", executables: ["r.exe"], backend: .sikarugir, metalFX: false, frameRateCap: nil, note: "")
        return GameConfidence.assessment(
            recipe: hasRecipe ? recipe : nil, backend: nil, findings: findings, stats: stats).confidence
    }


    private func finding(_ severity: CompatibilityFinding.Severity) -> CompatibilityFinding {
        CompatibilityFinding(id: "t", severity: severity, title: "t", detail: "d", suggestion: "s")
    }

    @Test
    func blockerAlwaysWins() {
        // Even a verified recipe can't outrank a kernel anti-cheat blocker.
        #expect(assess(hasRecipe: true, findings: [finding(.knownBlocker)]) == .blocked)
        #expect(assess(hasRecipe: false, findings: [finding(.knownBlocker), finding(.caveat)]) == .blocked)
    }

    @Test
    func caveatBeatsRecipe() {
        #expect(assess(hasRecipe: true, findings: [finding(.caveat)]) == .limited)
    }

    @Test
    func recipeEarnsVerified() {
        #expect(assess(hasRecipe: true, findings: []) == .verified)
        #expect(assess(hasRecipe: true, findings: [finding(.info)]) == .verified)
    }

    @Test
    func noSignalIsHonestlyUnknown() {
        #expect(assess(hasRecipe: false, findings: []) == .unknown)
        #expect(assess(hasRecipe: false, findings: [finding(.info)]) == .unknown)
    }

    @Test
    func realSessionsEarnPlayedButNeverVerified() {
        var stats = GameStatsStore.Stats()
        stats.totalSeconds = 3600

        // An hour of tracked play, no crashes → "played on this Mac".
        #expect(assess(hasRecipe: false, findings: [], stats: stats) == .played)
        // A recipe still outranks observation (a recipe says HOW it works;
        // playtime only says THAT it ran — see Absolute Drift's white screen).
        #expect(assess(hasRecipe: true, findings: [], stats: stats) == .verified)
        // Findings outrank observation too.
        #expect(assess(hasRecipe: false, findings: [finding(.knownBlocker)], stats: stats) == .blocked)

        // A few launch attempts aren't evidence.
        stats.totalSeconds = 120
        #expect(assess(hasRecipe: false, findings: [], stats: stats) == .unknown)

        // Crash signatures poison the claim — it ran, but not cleanly.
        stats.totalSeconds = 7200
        stats.crashSignatures = ["sikarugir": "int3"]
        #expect(assess(hasRecipe: false, findings: [], stats: stats) == .unknown)

        // No stats at all (the pre-tracking world) stays unknown.
        #expect(assess(hasRecipe: false, findings: [], stats: nil) == .unknown)
    }
}

/// The "engine checked" level: a passed engine test lifts an untested game,
/// and nothing more.
@Suite struct EngineCheckedConfidenceTests {
    let engine = "sikarugir11=11.0_1"

    private func test(
        engine: String?, rungs: [CanaryRung.ID] = CanaryRung.ID.allCases, failing: CanaryRung.ID? = nil
    ) -> CanaryResult {
        CanaryResult(
            backend: .sikarugir11, engineKey: engine, manifestID: nil,
            date: Date(timeIntervalSince1970: 1_796_000_000), durationSeconds: 30,
            rungs: rungs.map { CanaryRung(id: $0, status: $0 == failing ? .failed : .passed, detail: nil) },
            fableVersion: "1.3.14")
    }

    private func assess(
        _ engineTest: CanaryResult?, engineKey: String? = "sikarugir11=11.0_1",
        stats: GameStatsStore.Stats? = nil, findings: [CompatibilityFinding] = []
    ) -> GameConfidence.Assessment {
        GameConfidence.assessment(
            recipe: nil, backend: .sikarugir11, findings: findings, stats: stats,
            engineKey: engineKey, engineTest: engineTest)
    }

    @Test
    func aPassedEngineTestOnTheBottlesEngineEarnsEngineChecked() {
        let result = assess(test(engine: engine))
        #expect(result.confidence == .engineChecked)
        #expect(result.evidence == .engineChecked(engine: engine, date: Date(timeIntervalSince1970: 1_796_000_000)))
        // It is shown as its own health state, not as "played" or "untested".
        #expect(Health.resolve(confidence: .engineChecked) == .engineChecked)
    }

    /// The DXMT lesson: a test that never showed a frame proves nothing.
    @Test
    func aTestFromBeforeTheWindowRungDoesNotCount() {
        let old = test(engine: engine, rungs: CanaryRung.ID.allCases.filter { $0 != .present })
        #expect(old.allPassed)
        #expect(!old.provesRuntime)
        #expect(assess(old).confidence == .unknown)
        #expect(assess(old).evidence == .none(secondsHere: 0, secondsElsewhere: 0, crashed: false))
    }

    @Test
    func aTestOfAnotherEngineDoesNotCount() {
        #expect(assess(test(engine: "sikarugir11=11.0_0")).confidence == .unknown)
        // A bottle with no engine recorded yet can't be matched to any test.
        #expect(assess(test(engine: engine), engineKey: nil).confidence == .unknown)
    }

    @Test
    func aFailedTestStaysUntestedAndSaysWhere() {
        let result = assess(test(engine: engine, failing: .present))
        #expect(result.confidence == .unknown)
        #expect(result.evidence == .engineTestFailed(step: .present))
    }

    @Test
    func playCrashesAndFindingsOutrankTheEngineTest() {
        var stats = GameStatsStore.Stats()
        stats.totalSeconds = 3600
        #expect(assess(test(engine: engine), stats: stats).confidence == .played)

        stats.totalSeconds = 120
        stats.crashSignatures = ["sikarugir11": "int3"]
        let crashed = assess(test(engine: engine), stats: stats)
        #expect(crashed.confidence == .unknown)
        #expect(crashed.evidence == .none(secondsHere: 120, secondsElsewhere: 0, crashed: true))

        let blocker = CompatibilityFinding(id: "t", severity: .knownBlocker, title: "t", detail: "d", suggestion: "s")
        #expect(assess(test(engine: engine), findings: [blocker]).confidence == .blocked)
    }

    @Test
    func noEngineTestKeepsTheOldVerdict() {
        #expect(assess(nil).confidence == .unknown)
        #expect(assess(nil).evidence == .none(secondsHere: 0, secondsElsewhere: 0, crashed: false))
    }

    /// Grouped by health, it gets its own section, between played and untested.
    @Test
    func itSortsBetweenPlayedAndUntested() {
        let order = GameConfidence.allCases
        let played = order.firstIndex(of: .played)!
        let checked = order.firstIndex(of: .engineChecked)!
        let unknown = order.firstIndex(of: .unknown)!
        #expect(played < checked && checked < unknown)
    }
}

/// Interface style: persistence default + round-trip.
@Suite struct InterfaceStyleTests {

    @Test
    func configsWithoutTheFieldDecodeToClassic() throws {
        // An existing user's config predates the field — no surprise change.
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(decoded.interfaceStyle == .classic)
    }

    @Test
    func gamerChoiceSurvivesARoundTrip() throws {
        var settings = AppSettings()
        settings.interfaceStyle = .gamer
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.interfaceStyle == .gamer)
    }

    /// The README promises games first, and only a new Fable may change to it.
    @Test @MainActor
    func onlyANewFableStartsOnTheGames() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "NewFable-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = folder.appending(path: "config.json")
        for (bottles, finished) in [(true, false), (false, true)] {
            let used = SettingsManager(configURL: config)
            used.startOnGamesIfNew(hasBottles: bottles, setupFinished: finished)
            #expect(used.settings.interfaceStyle == .classic)
            #expect(!FileManager.default.fileExists(atPath: config.path))
        }
        SettingsManager(configURL: config).startOnGamesIfNew(hasBottles: false, setupFinished: false)
        // The next start, with a bottle and the first setup behind it.
        let next = SettingsManager(configURL: config)
        next.startOnGamesIfNew(hasBottles: true, setupFinished: true)
        #expect(next.settings.interfaceStyle == .gamer)
        // Their own choice stays, also when the first setup is run again.
        next.settings.interfaceStyle = .classic
        let again = SettingsManager(configURL: config)
        again.startOnGamesIfNew(hasBottles: false, setupFinished: false)
        #expect(again.settings.interfaceStyle == .classic)
    }
}

/// Tile sizing clamp — a stored scale never escapes the usable range.
@Suite struct TileMetricsTests {
    @Test
    func scaleClampsToRange() {
        #expect(TileMetrics.clamp(0.1) == TileMetrics.range.lowerBound)
        #expect(TileMetrics.clamp(9.0) == TileMetrics.range.upperBound)
        #expect(TileMetrics.clamp(1.0) == 1.0)
    }

    @Test
    func biggerScaleMeansBiggerTiles() {
        #expect(TileMetrics.coverMin(1.5) > TileMetrics.coverMin(1.0))
        #expect(TileMetrics.cardMin(1.5) > TileMetrics.cardMin(1.0))
    }

    @Test
    func anOutOfRangeStoredScaleDecodesClamped() throws {
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"tileScale": 99}"#.utf8))
        #expect(decoded.tileScale == TileMetrics.range.upperBound)
    }
}

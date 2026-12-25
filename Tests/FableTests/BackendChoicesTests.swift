import Foundation
import Testing
@testable import Fable

@Suite struct BackendChoicesTests {
    @Test
    func theMainGroupIsTheFlagshipThenDXMTThenBuiltIn() {
        let groups = BackendChoices.groups(current: nil, crossOverInstalled: false)
        #expect(groups.main == [.sikarugir, .dxmt, .off])
        #expect(groups.other == [.sikarugir11, .dxvk, .gptk])
        // Every backend is offered somewhere once CrossOver is installed.
        let all = BackendChoices.groups(current: nil, crossOverInstalled: true)
        #expect(Set(all.main + all.other) == Set(GraphicsBackend.allCases))
    }

    @Test
    func crossOverIsListedOnlyWhenInstalledOrAlreadyChosen() {
        #expect(!BackendChoices.groups(current: nil, crossOverInstalled: false).other.contains(.crossover))
        #expect(BackendChoices.groups(current: nil, crossOverInstalled: true).other.contains(.crossover))
        // A bottle still on CrossOver after it was uninstalled keeps seeing it.
        #expect(BackendChoices.groups(current: .crossover, crossOverInstalled: false).other.contains(.crossover))
        // No duplicates when the current backend is already listed.
        let groups = BackendChoices.groups(current: .dxmt, crossOverInstalled: false)
        #expect(groups.main.filter { $0 == .dxmt }.count == 1 && !groups.other.contains(.dxmt))
    }

    private func result(_ rungs: [CanaryRung.ID], failing: CanaryRung.ID? = nil, status: CanaryStatus = .failed) -> CanaryResult {
        CanaryResult(
            backend: .sikarugir, engineKey: "sikarugir=WS12WineSikarugir10.0_4", manifestID: nil, date: .now,
            durationSeconds: 1,
            rungs: rungs.map { CanaryRung(id: $0, status: $0 == failing ? status : .passed, detail: nil) },
            fableVersion: nil)
    }

    @Test
    func theEngineTestNoteClaimsOnlyWhatTheTestShowed() {
        #expect(BackendChoices.EngineTest(result(CanaryRung.ID.allCases)) == .checked)
        #expect(BackendChoices.EngineTest(result(CanaryRung.ID.allCases, failing: .present)) == .failed)
        // Not reached, or from before the window rung: no note either way.
        #expect(BackendChoices.EngineTest(result(CanaryRung.ID.allCases, failing: .present, status: .skipped)) == nil)
        #expect(BackendChoices.EngineTest(result(CanaryRung.ID.allCases.filter { $0 != .present })) == nil)
        #expect(BackendChoices.EngineTest(nil) == nil)
    }

    @Test
    func theLabelKeepsTheNameAndAddsNotes() {
        let plain = BackendChoices.label(.sikarugir, engineTest: nil)
        #expect(plain == GraphicsBackend.sikarugir.displayName)
        let noted = BackendChoices.label(.dxvk, engineTest: .failed, needsInstall: true)
        #expect(noted.hasPrefix(GraphicsBackend.dxvk.displayName + " · "))
        #expect(noted.components(separatedBy: " · ").count == 3)
    }

    @Test
    func dxvkSaysThatItFailedUntilATestOnThisMacSaysMore() {
        let warning = L10n.string("backend.note.failed_elsewhere")
        #expect(warning != "backend.note.failed_elsewhere")
        #expect(BackendChoices.label(.dxvk, engineTest: nil).hasSuffix(" · " + warning))
        for test in [BackendChoices.EngineTest.checked, .failed] {
            #expect(!BackendChoices.label(.dxvk, engineTest: test).contains(warning))
        }
        #expect(GraphicsBackend.allCases.filter { BackendChoices.label($0, engineTest: nil).contains(warning) } == [.dxvk])
    }

    private func finding(_ id: String, _ severity: CompatibilityFinding.Severity = .caveat) -> CompatibilityFinding {
        CompatibilityFinding(id: id, severity: severity, title: "T-\(id)", detail: "d", suggestion: "s")
    }

    @Test
    func aRecipeIsRecommendedWithItsReason() {
        let recipe = GameRecipe(
            name: "Ace Combat 8", executables: ["ac8.exe"], backend: .sikarugir11, metalFX: true,
            frameRateCap: nil, note: "")
        let rec = BackendRecommendation.make(recipe: recipe, findings: [], crossOverAvailable: false)
        #expect(rec == BackendRecommendation(backend: .sikarugir11, reason: .recipe("Ace Combat 8")))
        // One from a file isn't called tested.
        let shared = try? JSONDecoder().decode(GameRecipe.self, from: JSONEncoder().encode(recipe))
        let fromFile = BackendRecommendation.make(recipe: shared, findings: [], crossOverAvailable: false)
        #expect(fromFile?.reason == .unconfirmedRecipe("Ace Combat 8"))
        #expect(fromFile?.text != rec?.text)
    }

    @Test
    func aModernMarkerIsNamedAsTheReason() {
        let rec = BackendRecommendation.make(
            recipe: nil, findings: [finding("info", .info), finding("directstorage")], crossOverAvailable: false)
        #expect(rec == BackendRecommendation(backend: .sikarugir, reason: .marker("T-directstorage")))
    }

    /// Never the legacy GPTK engine just because Sikarugir isn't on disk yet:
    /// Play downloads it.
    @Test
    func withNothingSpecificTheFlagshipIsRecommended() {
        let rec = BackendRecommendation.make(recipe: nil, findings: [], crossOverAvailable: false)
        #expect(rec == BackendRecommendation(backend: .sikarugir, reason: .flagship))
    }

    @Test
    func aKnownBlockerRecommendsNothing() {
        let recipe = GameRecipe(
            name: "R", executables: ["r.exe"], backend: .sikarugir, metalFX: false, frameRateCap: nil, note: "")
        #expect(BackendRecommendation.make(
            recipe: recipe, findings: [finding("eac", .knownBlocker)], crossOverAvailable: true) == nil)
    }
}

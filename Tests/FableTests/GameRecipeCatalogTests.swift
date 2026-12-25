import Foundation
import Testing
@testable import Fable

/// The data-driven per-game recipe catalog — the seed of Fable's
/// compatibility knowledge base.
@Suite struct GameRecipeCatalogTests {

    @Test
    func matchesByExecutableBasenameCaseInsensitively() {
        // Full Windows path, mixed case — matches on the basename.
        let r = GameRecipeCatalog.recipe(forExecutablePath: #"Program Files (x86)\Steam\steamapps\common\Balatro\Balatro.exe"#)
        #expect(r?.name == "Balatro")
        #expect(r?.backend == .sikarugir)
    }

    @Test
    func deathloopRecipePrescribesCapAndMetalFX() {
        let r = try? #require(GameRecipeCatalog.recipe(forExecutablePath: "DEATHLOOP.exe"))
        #expect(r?.backend == .sikarugir)
        #expect(r?.performance.frameRateCap == 60)
        #expect(r?.performance.metalFXUpscaling == true)
    }

    @Test
    func unknownGameHasNoRecipe() {
        #expect(GameRecipeCatalog.recipe(forExecutablePath: "SomeRandomGame.exe") == nil)
        #expect(GameRecipeCatalog.recipe(forExecutablePath: "") == nil)
    }

    @Test
    func recipeSurfacesAsAnInfoFindingWithConfigSummary() {
        let r = try? #require(GameRecipeCatalog.recipe(forExecutablePath: "deathloop.exe"))
        let finding = try? #require(r?.finding)
        #expect(finding?.severity == .info)
        #expect(finding?.title.contains("DEATHLOOP") == true)
        #expect(finding?.suggestion.contains("Sikarugir") == true)
    }

    /// A recipe says "Tested:", and no DXVK that was tested could draw.
    @Test
    func noRecipeUsesDXVK() {
        #expect(GameRecipeCatalog.all.allSatisfy { $0.backend != .dxvk })
    }

    @Test
    func readyOrNotMatchesBothLauncherAndShippingExe() {
        // UE4 games run through a launcher exe AND a -Win64-Shipping exe;
        // the recipe (seeded from the real tested bottle: sikarugir override,
        // 120 cap + MetalFX, ~4 h tracked) must match either.
        for exe in ["ReadyOrNot.exe", #"Binaries\Win64\ReadyOrNot-Win64-Shipping.exe"#] {
            let r = GameRecipeCatalog.recipe(forExecutablePath: exe)
            #expect(r?.name == "Ready or Not", "no match for \(exe)")
            #expect(r?.backend == .sikarugir)
            #expect(r?.performance.metalFXUpscaling == true)
        }
    }

    @Test
    func stalker2MatchesBothLauncherAndShippingExe() {
        for exe in ["Stalker2.exe", #"Stalker2\Binaries\Win64\Stalker2-Win64-Shipping.exe"#] {
            let r = GameRecipeCatalog.recipe(forExecutablePath: exe)
            #expect(r?.name == "S.T.A.L.K.E.R. 2", "no match for \(exe)")
            #expect(r?.backend == .sikarugir)
            #expect(r?.performance.metalFXUpscaling == true)
            #expect(r?.performance.frameRateCap == 60)
            #expect(r?.dependencies == ["vcredist-x64", "vcredist-x86"])
        }
    }

    @Test
    func aceCombat7IsKnownToRunOnSikarugir() {
        let r = GameRecipeCatalog.recipe(forExecutablePath: "Ace7Game.exe")
        #expect(r?.name == "ACE COMBAT 7: SKIES UNKNOWN")
        #expect(r?.backend == .sikarugir)
        // Only the backend is recorded so far — the summary must not claim
        // a cap or MetalFX nobody has measured.
        #expect(r?.configSummary == "\(L10n.string("recipe.suggested")) \(GraphicsBackend.sikarugir.shortName).")
        // Nor that it was tested: no play is recorded.
        #expect(r?.isConfirmed == false)
        #expect(r?.finding.title.hasPrefix("Known") == false)
        #expect(GameRecipeCatalog.all.filter { !$0.isConfirmed }.count == 1)
    }

    @Test
    func recipeDependenciesSurfaceInConfigSummary() {
        let r = GameRecipeCatalog.recipe(forExecutablePath: "Stalker2.exe")
        #expect(r?.configSummary.contains("Needs:") == true)
        #expect(r?.configSummary.contains("Visual C++") == true)
    }

    @Test
    func recipesWithoutDependenciesOmitNeedsLine() {
        let r = GameRecipeCatalog.recipe(forExecutablePath: "Balatro.exe")
        #expect(r?.dependencies.isEmpty == true)
        #expect(r?.configSummary.contains("Needs:") == false)
    }

    @Test
    func aceCombat3RemixRecipePinsXboxControllers() throws {
        let r = try #require(GameRecipeCatalog.recipe(forExecutablePath: #"Program Files\ac3r-3d98f42\AC3R.exe"#))
        #expect(r.backend == .sikarugir)
        #expect(r.performance.frameRateCap == 60)
        // XInput only: Fable switches PlayStation pads to Xbox mode for it,
        // so the note no longer sends anyone to the bottle's toggle.
        #expect(r.controllerMode == .xbox)
        #expect(r.note.contains("XInput"))
    }

    @Test
    func everyRecipeHasUniqueExecutablesAndANote() {
        var seen = Set<String>()
        for recipe in GameRecipeCatalog.all {
            #expect(!recipe.note.isEmpty)
            #expect(!recipe.executables.isEmpty)
            for exe in recipe.executables {
                #expect(exe == exe.lowercased())   // stored lowercased for matching
                #expect(seen.insert(exe).inserted)  // no two recipes claim one exe
            }
        }
    }
}

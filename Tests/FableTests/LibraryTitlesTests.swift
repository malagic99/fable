import Foundation
import Testing
@testable import Fable

/// One tile per game across bottles: what counts as the same game, and which
/// bottle Play uses.
@Suite struct LibraryTitlesTests {
    private let wine10 = Bottle(name: "Steam Ready")
    private let wine11 = Bottle(name: "Steam Ready (Wine 11 test)")

    private let controlPath = "Program Files (x86)/Steam/steamapps/common/Control/Control_DX12.exe"

    private func entry(_ name: String, _ path: String, in bottle: Bottle, appID: Int? = nil) -> LibraryEntry {
        LibraryEntry(game: Game(name: name, executablePath: path, steamAppID: appID), bottle: bottle)
    }

    // MARK: Identity

    @Test
    func sameExecutableInTwoBottlesIsOneTitle() {
        let titles = LibraryTitles.titles([
            entry("CONTROL Resonant", controlPath, in: wine10),
            entry("CONTROL Resonant", controlPath, in: wine11),
        ])
        #expect(titles.count == 1)
        #expect(titles[0].entries.map(\.bottle.id) == [wine10.id, wine11.id])
    }

    @Test
    func steamClientsInTwoBottlesStayApart() {
        // Each bottle's Steam is its own account and library (scan 2026-12-04).
        let path = "Program Files (x86)/Steam/Steam.exe"
        let titles = LibraryTitles.titles([entry("Steam", path, in: wine10), entry("Steam", path, in: wine11)])
        #expect(titles.count == 2)
    }

    @Test
    func aStoreAppIDMergesCopiesAtDifferentPaths() {
        // Auto-added Steam games carry their app id, so a copy installed at
        // another path (another library folder, say) is still the same game.
        var a = Game(name: "Hades", executablePath: "Program Files (x86)/Steam/steamapps/common/Hades/x64/Hades.exe")
        a.storeAppID = 1145360
        var b = Game(name: "Hades", executablePath: "Games/SteamLibrary/steamapps/common/Hades/x64/Hades.exe")
        b.storeAppID = 1145360
        let titles = LibraryTitles.titles([LibraryEntry(game: a, bottle: wine10), LibraryEntry(game: b, bottle: wine11)])
        #expect(titles.count == 1)
    }

    @Test
    func pathMatchingIgnoresCaseAndSlashStyle() {
        let titles = LibraryTitles.titles([
            entry("A", controlPath, in: wine10),
            entry("A", controlPath.uppercased().replacingOccurrences(of: "/", with: "\\"), in: wine11),
        ])
        #expect(titles.count == 1)
    }

    @Test
    func theSameNameAloneNeverMerges() {
        let titles = LibraryTitles.titles([
            entry("Demo", "Games/One/demo.exe", in: wine10),
            entry("Demo", "Games/Two/demo.exe", in: wine11),
        ])
        #expect(titles.count == 2)
    }

    @Test
    func steamAppIDWinsOverThePath() {
        let titles = LibraryTitles.titles([
            entry("Balatro", "a/balatro.exe", in: wine10, appID: 2379780),
            entry("Balatro", "b/other.exe", in: wine11, appID: 2379780),
            entry("Balatro", "a/balatro.exe", in: wine11),   // no app id: matched by path, separately
        ])
        #expect(titles.count == 2)
        #expect(titles[0].key == "steam:2379780")
        #expect(titles[0].entries.count == 2)
    }

    @Test
    func twoCopiesInsideOneBottleStayApart() {
        let titles = LibraryTitles.titles([
            entry("Game", "g.exe", in: wine10),
            entry("Game (windowed)", "g.exe", in: wine10),
            entry("Game", "g.exe", in: wine11),
        ])
        #expect(titles.count == 2)
        #expect(titles[0].entries.count == 2)   // first copy in each bottle
        #expect(titles[1].entries.count == 1)   // the second copy in wine10
        #expect(titles[1].key == "exe:g.exe#1")
    }

    // MARK: Default bottle

    private var control: LibraryTitles.Title {
        LibraryTitles.titles([
            entry("CONTROL Resonant", controlPath, in: wine10),
            entry("CONTROL Resonant", controlPath, in: wine11),
        ])[0]
    }

    @Test
    func theUsersPickWins() {
        let chosen = LibraryTitles.choose(
            control, preferredBottle: wine10.id,
            lastPlayed: { $0.bottle.id == wine11.id ? Date() : nil },
            confidence: { _ in .unknown })
        #expect(chosen.bottle.id == wine10.id)
    }

    @Test
    func aPickForAGoneBottleFallsBack() {
        let chosen = LibraryTitles.choose(
            control, preferredBottle: UUID(),
            lastPlayed: { $0.bottle.id == wine11.id ? Date() : nil },
            confidence: { _ in .unknown })
        #expect(chosen.bottle.id == wine11.id)
    }

    @Test
    func lastPlayedBeatsVerdict() {
        let chosen = LibraryTitles.choose(
            control, preferredBottle: nil,
            lastPlayed: { $0.bottle.id == wine11.id ? Date(timeIntervalSince1970: 100) : nil },
            confidence: { $0.bottle.id == wine10.id ? .verified : .unknown })
        #expect(chosen.bottle.id == wine11.id)
    }

    @Test
    func neverPlayedFallsToTheStrongestVerdict() {
        let chosen = LibraryTitles.choose(
            control, preferredBottle: nil,
            lastPlayed: { _ in nil },
            confidence: { $0.bottle.id == wine10.id ? .blocked : .engineChecked })
        #expect(chosen.bottle.id == wine11.id)
    }

    @Test
    func aTieKeepsWallOrder() {
        let chosen = LibraryTitles.choose(
            control, preferredBottle: nil, lastPlayed: { _ in nil }, confidence: { _ in .unknown })
        #expect(chosen.bottle.id == wine10.id)
    }

    @Test
    func verdictRankingIsStrongestFirst() {
        let ordered = GameConfidence.allCases.sorted { LibraryTitles.rank($0) < LibraryTitles.rank($1) }
        #expect(ordered == [.verified, .played, .engineChecked, .caveat, .limited, .unknown, .blocked])
    }

    @Test
    func thePickSurvivesAConfigRoundTrip() throws {
        var settings = AppSettings()
        settings.preferredBottleByTitle["exe:\(controlPath.lowercased())"] = wine11.id.uuidString
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.preferredBottleByTitle == settings.preferredBottleByTitle)
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).preferredBottleByTitle.isEmpty)
    }
}

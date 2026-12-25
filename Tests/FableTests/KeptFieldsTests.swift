import Foundation
import Testing
@testable import Fable

/// Saving a bottle keeps what another version of Fable wrote into its file.
@MainActor
struct KeptFieldsTests {
    /// A bottles folder of its own, with one bottle in it.
    @MainActor
    private final class Place {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "fable-kept-\(UUID().uuidString)", directoryHint: .isDirectory)
        let id: UUID

        init(_ change: (inout [String: Any]) -> Void) throws {
            var bottle = KeptFieldsTests.full
            bottle.id = UUID()
            id = bottle.id
            var json = try KeptFieldsTests.json(bottle)
            change(&json)
            try FileManager.default.createDirectory(at: file().deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: json).write(to: file())
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        func file(_ other: UUID? = nil) -> URL { folder.appending(path: "\((other ?? id).uuidString)/bottle.json") }
        func manager() -> BottleManager { BottleManager(bottlesDirectory: folder) }
        func saved(_ other: UUID? = nil) throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file(other))) as? [String: Any])
        }
    }

    /// Every field set to something else than a new bottle has.
    private static let full: Bottle = {
        var game = Game(
            name: "G", executablePath: "Games/G/g.exe", arguments: "-a", environment: ["A": "1"], graphicsBackend: .gptk)
        game.triggerProfile = TriggerProfile()
        game.steamAppID = 7
        game.storeAppID = 8
        game.controllerMode = ControllerMode.allCases.first { $0 != .automatic } ?? .automatic
        var bottle = Bottle(name: "B", windowsVersion: .win11, status: .ready, graphicsBackend: .sikarugir)
        bottle.games = [game]
        bottle.dxmtConfig.maxFrameRate = 60
        bottle.performance.metalHUD = true
        bottle.installedWinetricksVerbs = ["corefonts", "vcrun2022"]
        bottle.retinaMode = true
        bottle.playStationPadsAsXInput = true
        bottle.runtime = BottleRuntime(pins: ["wine": "1.0"]).recordingLaunch(backend: .off, versions: ["wine": "1.0"])
        bottle.steamSyncedAppIDs = [1, 2, 3]
        bottle.steamShelvedGames = [ShelvedGame(appID: 9, game: Game(name: "S", executablePath: "s.exe"), isMain: true)]
        return bottle
    }()

    private static func json(_ value: some Encodable) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    private func object(_ json: [String: Any], _ path: String...) throws -> [String: Any] {
        var json = json
        for name in path {
            let value = (json[name] as? [Any])?.first ?? json[name]
            json = try #require(value as? [String: Any], "\(name)")
        }
        return json
    }

    /// Changes the object at `path` in `json`; a list stands for its first.
    private func change(_ json: inout [String: Any], at path: [String], _ edit: (inout [String: Any]) -> Void) {
        guard let name = path.first else { return edit(&json) }
        let rest = Array(path.dropFirst())
        if var list = json[name] as? [Any], var first = list.first as? [String: Any] {
            change(&first, at: rest, edit)
            list[0] = first
            json[name] = list
        } else if var inside = json[name] as? [String: Any] {
            change(&inside, at: rest, edit)
            json[name] = inside
        }
    }

    // MARK: Fields nobody here knows

    private nonisolated static let places: [[String]] = [
        [], ["games"], ["runtime"], ["runtime", "lastLaunch"], ["dxmtConfig"], ["performance"], ["triggerProfile"],
        ["triggerProfile", "left"], ["games", "triggerProfile"], ["steamShelvedGames"], ["steamShelvedGames", "game"],
    ]

    @Test(arguments: places)
    func aFieldFromAnotherFableIsKept(at path: [String]) throws {
        let place = try Place { json in
            change(&json, at: path) { $0["later"] = ["deep": [1, 2.5, "x", true, NSNull()]] }
        }
        let manager = place.manager()
        #expect(manager.unreadableBottles.isEmpty)
        try manager.renameBottle(place.id, to: "Renamed")
        // Also when something beside it changes.
        try manager.setTriggerProfile(TriggerProfile(left: TriggerEffect(mode: .feedback)), for: place.id)
        try manager.setPerformance(PerformanceOptions(metalFXUpscaling: true), for: place.id)
        try manager.setRetinaMode(false, for: place.id)

        var json = try place.saved()
        #expect(json["name"] as? String == "Renamed")
        for name in path { json = try object(json, name) }
        let later = try #require(json["later"] as? [String: Any])
        #expect((later["deep"] as? [Any])?.count == 5)
        #expect((later["deep"] as? [Any])?[1] as? Double == 2.5)
        #expect((later["deep"] as? [Any])?[3] as? Bool == true)
    }

    /// Reading and writing back changes nothing at all.
    @Test
    func savingAnUnchangedBottleWritesTheSameFields() throws {
        let place = try Place { $0["later"] = 1 }
        let before = try place.saved() as NSDictionary
        let manager = place.manager()
        try manager.renameBottle(place.id, to: "B")
        func sorted(_ json: NSDictionary) -> NSDictionary {   // sets are written in any order
            let copy = NSMutableDictionary(dictionary: json)
            for name in ["installedWinetricksVerbs", "steamSyncedAppIDs"] {
                copy[name] = (json[name] as? [Any])?.map { "\($0)" }.sorted()
            }
            return copy
        }
        #expect(sorted(try place.saved() as NSDictionary) == sorted(before))
    }

    /// What the user took away doesn't come back out of the old file.
    @Test
    func aClearedFieldStaysCleared() throws {
        let place = try Place { json in
            self.change(&json, at: ["games"]) { $0["later"] = 1 }
        }
        var manager = place.manager()
        var game = try #require(manager.bottles.first?.games.first)
        game.graphicsBackend = nil
        game.triggerProfile = nil
        game.arguments = ""
        try manager.updateGame(game, in: place.id)
        try manager.setRuntime(nil, for: place.id)
        try manager.setPerformance(PerformanceOptions(), for: place.id)

        let json = try place.saved(), saved = try object(json, "games")
        #expect(saved["graphicsBackend"] == nil && saved["triggerProfile"] == nil && json["runtime"] == nil)
        #expect(saved["later"] as? Int == 1)
        manager = place.manager()
        #expect(manager.bottles.first?.games.first?.graphicsBackend == nil)
        #expect(manager.bottles.first?.performance == PerformanceOptions())
        try manager.removeGame(game.id, from: place.id)
        #expect((try place.saved()["games"] as? [Any])?.isEmpty == true)
    }

    /// From Fable 1.0. It is in newer fields now, and must not come back.
    @Test
    func aRetiredFieldIsNotKept() throws {
        let place = try Place { $0["dxmtEnabled"] = true; $0["graphicsBackend"] = nil }
        let manager = place.manager()
        #expect(manager.bottles.first?.graphicsBackend == .dxmt)
        try manager.setGraphics(backend: .off, for: place.id)
        #expect(try place.saved()["dxmtEnabled"] == nil)
    }

    // MARK: Values nobody here knows

    /// (where, field, what the bottle shows meanwhile)
    private nonisolated static let values: [([String], String)] = [
        ([], "graphicsBackend"), ([], "windowsVersion"), ([], "runtime"), (["games"], "graphicsBackend"),
        (["games"], "controllerMode"), (["games"], "triggerProfile"), (["dxmtConfig"], "logLevel"), (["dxmtConfig"], "maxFrameRate"),
        (["performance"], "frameRateCap"), (["performance"], "metalHUD"), (["triggerProfile", "right"], "mode"),
        (["runtime"], "policy"), (["runtime"], "lastLaunch"), ([], "performance"), ([], "steamShelvedGames"),
    ]

    @Test(arguments: values)
    func aValueFromAnotherFableIsKeptAndHidesNothing(at path: [String], field: String) throws {
        let place = try Place { json in change(&json, at: path) { $0[field] = "fromLater" } }
        let manager = place.manager()
        #expect(manager.bottles.count == 1 && manager.unreadableBottles.isEmpty)
        try manager.renameBottle(place.id, to: "Renamed")
        // Opening the bottle's page, and a second time through a new Fable.
        let prefix = place.folder.appending(path: "\(place.id.uuidString)/prefix", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        try "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion] 1\n\"CurrentBuildNumber\"=\"22631\"\n"
            .write(to: prefix.appending(path: "system.reg"), atomically: true, encoding: .utf8)
        manager.reconcileWindowsVersion(for: place.id)
        try place.manager().renameBottle(place.id, to: "Again")

        var json = try place.saved()
        #expect(json["name"] as? String == "Again")
        for name in path { json = try object(json, name) }
        #expect(json[field] as? String == "fromLater")
    }

    @Test
    func choosingAnotherValueReplacesTheUnknownOne() throws {
        let place = try Place { json in
            json["graphicsBackend"] = "metal5"
            change(&json, at: ["games"]) { $0["graphicsBackend"] = "metal5" }
            change(&json, at: ["performance"]) { $0["frameRateCap"] = "auto" }
        }
        let manager = place.manager()
        var game = try #require(manager.bottles.first?.games.first)
        #expect(manager.bottles.first?.unknownBackend == "metal5" && game.unknownBackend == "metal5")
        // Also when it is what stood in for it.
        try manager.setGraphics(backend: .off, for: place.id)
        game.graphicsBackend = .sikarugir
        try manager.updateGame(game, in: place.id)
        game = try #require(manager.bottles.first?.games.first)
        game.graphicsBackend = nil
        try manager.updateGame(game, in: place.id)
        try manager.setPerformance(PerformanceOptions(frameRateCap: 30), for: place.id)

        let json = try place.saved()
        #expect(json["graphicsBackend"] as? String == "off")
        #expect(try object(json, "games")["graphicsBackend"] == nil)
        #expect(try object(json, "performance")["frameRateCap"] as? Int == 30)
        #expect(manager.bottles.first?.unknownBackend == nil)
    }

    /// What was chosen since stays, also when it is changed again before Fable
    /// quits: the old file's value must not return when a choice is cleared.
    @Test
    func aReplacedUnknownValueDoesntReturnWhenTheNewOneIsCleared() throws {
        let place = try Place { json in
            json["performance"] = ["frameRateCap": "auto"]
            change(&json, at: ["games"]) { $0["controllerMode"] = "later" }
            change(&json, at: ["runtime"]) { $0["policy"] = "later" }
        }
        let manager = place.manager()
        try manager.setPerformance(PerformanceOptions(frameRateCap: 30), for: place.id)
        try manager.setPerformance(PerformanceOptions(), for: place.id)
        for mode in [ControllerMode.allCases.first { $0 != .automatic }, .automatic] {
            var game = try #require(manager.bottles.first?.games.first)
            game.controllerMode = try #require(mode)
            try manager.updateGame(game, in: place.id)
        }
        for policy in [BottleRuntime.Policy.followNewest, .pinned] {
            var runtime = try #require(manager.bottles.first?.runtime)
            runtime.policy = policy
            try manager.setRuntime(runtime, for: place.id)
        }

        let json = try place.saved()
        #expect(try object(json, "performance")["frameRateCap"] == nil)
        #expect(try object(json, "games")["controllerMode"] as? String == "automatic")
        #expect(try object(json, "runtime")["policy"] as? String == "pinned")
    }

    /// `null` is a value too, and must not hide the bottle.
    @Test
    func aNullFromAnotherFableIsKept() throws {
        let place = try Place { json in
            json["later"] = NSNull()
            json["graphicsBackend"] = NSNull()
            change(&json, at: ["games"]) { $0["later"] = NSNull(); $0["graphicsBackend"] = NSNull() }
        }
        let manager = place.manager()
        #expect(manager.unreadableBottles.isEmpty)
        try manager.renameBottle(place.id, to: "Renamed")
        #expect(try place.saved()["later"] is NSNull)
        #expect(try object(place.saved(), "games")["later"] is NSNull)
    }

    /// It only looks untouched from here.
    @Test
    func anAutomaticPresetLeavesAnUnknownSettingAlone() throws {
        let place = try Place { $0["performance"] = ["metalHUD": false, "frameRateCap": "auto"] }
        let manager = place.manager()
        #expect(!manager.applyPerformanceIfDefault(PerformanceOptions(frameRateCap: 60), for: place.id))
        #expect(manager.bottles.first?.performance == PerformanceOptions())
    }

    /// It says whether the bottle can be used, so no guess is made.
    @Test
    func anUnknownStatusKeepsTheBottleOut() throws {
        let place = try Place { $0["status"] = "moving" }
        let manager = place.manager()
        #expect(manager.bottles.isEmpty)
        #expect(manager.unreadableBottles == [.init(folder: place.id.uuidString, reason: .unreadableSettings, name: "B")])
    }

    // MARK: Copies

    @Test
    func aDuplicateKeepsThemAndAnImportToo() throws {
        let place = try Place { json in
            json["later"] = 1
            json["runtime"] = "fromLater"
            change(&json, at: ["games"]) { $0["later"] = 2 }
        }
        let manager = place.manager()
        let clone = try manager.cloneBottle(place.id, newName: "Copy")
        #expect(try place.saved(clone.id)["later"] as? Int == 1)
        #expect(try object(place.saved(clone.id), "games")["later"] as? Int == 2)
        // It is the same Windows folder, so on the same engine.
        #expect(try place.saved(clone.id)["runtime"] as? String == "fromLater")

        let scratch = place.folder.appending(path: ".scratch", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch.appending(path: "prefix"), withIntermediateDirectories: true)
        let imported = try manager.importBottle(.init(
            manifest: manifest(), bottle: try #require(manager.bottle(with: place.id)),
            workingDirectory: scratch))
        let json = try place.saved(imported.id)
        #expect(json["later"] as? Int == 1)
        // The other Mac's engines mean nothing here.
        #expect(json["runtime"] == nil && !imported.engineRecordIsUnreadable)
    }

    private func manifest() -> BottleArchive.Manifest {
        BottleArchive.Manifest(
            schemaVersion: BottleArchive.Manifest.currentSchemaVersion, fableVersion: "1", exportedAt: .now,
            originalBottleID: UUID(), originalBottleName: "Imported",
            components: .init(wine: nil, dxmt: nil, gptk: nil, winetricks: nil), prefixChecksum: "")
    }

    /// A friend gets nothing Fable can't account for, but does get told which
    /// engine the bottle needs.
    @Test
    func aDonorBottleCarriesNoUnknownFields() throws {
        let place = try Place { json in
            json["later"] = "private"
            json["graphicsBackend"] = "metal5"
            change(&json, at: ["runtime"]) { $0["later"] = "private" }
            change(&json, at: ["runtime", "lastLaunch"]) { $0["later"] = "private" }
            change(&json, at: ["steamShelvedGames", "game"]) { $0["later"] = "private" }
            change(&json, at: ["games"]) { $0["later"] = "private" }
            change(&json, at: ["triggerProfile"]) { $0["later"] = "private" }
        }
        let bottle = try #require(place.manager().bottles.first)
        let text = String(decoding: try JSONEncoder().encode(BottleArchive.donorBottle(bottle)), as: UTF8.self)
        #expect(!text.contains("private"))
        #expect(text.contains(#""graphicsBackend":"metal5""#))
    }

    /// An archive writes dates another way than bottle.json does.
    @Test
    func aFullExportKeepsThemAndItsDates() throws {
        let place = try Place { json in
            json["later"] = 1
            change(&json, at: ["runtime"]) { $0["later"] = 1 }
        }
        let bottle = try #require(place.manager().bottles.first)
        let archived = try JSONDecoder.fable().decode(Bottle.self, from: JSONEncoder.fablePretty().encode(bottle))
        #expect(archived.kept == bottle.kept && !archived.kept.isEmpty)
        #expect(archived.runtime?.kept == bottle.runtime?.kept)
        #expect(archived.runtime?.lastLaunch != nil)
        #expect(abs(archived.createdAt.timeIntervalSince(bottle.createdAt)) < 1)
    }

    @Test
    func undoBringsThemBack() async throws {
        let place = try Place { $0["later"] = 1; $0["graphicsBackend"] = "metal5" }
        let manager = place.manager()
        try FileManager.default.createDirectory(
            at: place.folder.appending(path: "\(place.id.uuidString)/prefix"), withIntermediateDirectories: true)
        try manager.takeRestorePoint(place.id, reason: .engineMove)
        try manager.setGraphics(backend: .gptk, for: place.id)
        try await manager.undoToRestorePoint(place.id)
        #expect(try place.saved()["graphicsBackend"] as? String == "metal5")
        #expect(try place.saved()["later"] as? Int == 1)
    }

    /// It used to count as none, and the next one replaced it: the only way
    /// back to an older Wine, gone.
    @Test
    func aRestorePointFromAnotherFableIsNotReplaced() throws {
        let place = try Place { _ in }
        let manager = place.manager(), home = place.folder.appending(path: place.id.uuidString)
        try FileManager.default.createDirectory(at: home.appending(path: "prefix"), withIntermediateDirectories: true)
        try manager.takeRestorePoint(place.id, reason: .dxvkInstall)
        let file = RestorePoints.folder(in: home).appending(path: RestorePoints.metadataName)
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json["reason"] = ["backendSwitch": ["from": "sikarugir", "to": "metal5"]]
        try JSONSerialization.data(withJSONObject: json).write(to: file)

        #expect(manager.restorePoint(for: place.id)?.reason == .other)
        #expect(try !manager.takeRestorePoint(place.id, reason: .dxvkInstall))
        #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("metal5"))
    }

    // MARK: Nothing forgotten

    /// These write their fields by hand, so a new one can be left out.
    @Test
    func everyFieldIsWrittenAndReadAgain() throws {
        func check<Value: Codable & Equatable>(_ value: Value, _ keys: [any CodingKey]) throws {
            let fields = Mirror(reflecting: value).children.compactMap(\.label).filter { $0 != "kept" }
            #expect(Set(fields) == Set(keys.map(\.stringValue)), "\(Value.self)")
            #expect(Set(try Self.json(value).keys) == Set(fields), "\(Value.self)")
            #expect(try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(value)) == value)
        }
        let bottle = Self.full, runtime = try #require(bottle.runtime)
        try check(bottle, Bottle.CodingKeys.allCases)
        try check(bottle.games[0], Game.CodingKeys.allCases)
        try check(try #require(bottle.steamShelvedGames?.first), ShelvedGame.CodingKeys.allCases)
        try check(runtime, BottleRuntime.CodingKeys.allCases)
        try check(try #require(runtime.lastLaunch), BottleRuntime.Launch.CodingKeys.allCases)
        // And these are read by hand.
        #expect(try JSONDecoder().decode(DXMTConfig.self, from: JSONEncoder().encode(
            DXMTConfig(maxFrameRate: 1, logLevel: .info))) == DXMTConfig(maxFrameRate: 1, logLevel: .info))
        let options = PerformanceOptions(metalHUD: true, metalFXUpscaling: true, frameRateCap: 1)
        #expect(try JSONDecoder().decode(PerformanceOptions.self, from: JSONEncoder().encode(options)) == options)
        let effect = TriggerEffect(mode: .feedback, start: 0.1, end: 0.2, strength: 0.3, amplitude: 0.4, frequency: 0.5)
        let profile = TriggerProfile(left: effect, right: effect)
        #expect(try JSONDecoder().decode(TriggerProfile.self, from: JSONEncoder().encode(profile)) == profile)
    }
}

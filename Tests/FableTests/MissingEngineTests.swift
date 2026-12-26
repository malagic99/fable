import Foundation
import Testing
@testable import Fable

/// A bottle whose own engine isn't installed never runs on another one
/// without a yes. The engines here are little scripts that write down that
/// they ran.
@MainActor
struct MissingEngineTests {
    /// `TogetherTests` uses it too.
    @MainActor
    final class Fixture {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "fable-missing-\(UUID().uuidString)", directoryHint: .isDirectory)
        let bottles: BottleManager, launcher = GameLauncher(), toasts = ToastCenter(), id: Bottle.ID
        let catalog: VersionCatalog
        var asked: [MissingEngine] = []
        /// What else happens while the question is open.
        var meanwhile: @MainActor () throws -> Void = {}
        var bottle: Bottle { bottles.bottle(with: id)! }
        var game: Game { bottle.games[0] }
        var file: URL { bottles.directory(for: bottle).appending(path: "bottle.json") }
        /// The versions whose Wine was started.
        var ran: [String] {
            ((try? String(contentsOf: folder.appending(path: "ran"), encoding: .utf8)) ?? "")
                .split(separator: "\n").map(String.init)
        }

        init(installed: [String] = ["2.0"], pinned: String? = "1.0", answer: Bool? = nil) throws {
            bottles = BottleManager(bottlesDirectory: folder.appending(path: "Bottles"))
            id = try bottles.createBottle(name: "Mine").id
            // Without their checksums no engine is downloaded.
            catalog = VersionCatalog(components: try VersionCatalog.loadBundled().components.mapValues {
                .init(name: $0.name, version: $0.version, url: $0.url, sha256: "")
            })
            let components = ComponentManager(
                componentsDirectory: folder.appending(path: "Components"), downloadsDirectory: folder.appending(path: "Downloads"))
            launcher.configure(.init(
                bottleManager: bottles, componentManager: components,
                wineManager: WineManager(componentManager: components, catalog: catalog),
                gptkManager: GPTKManager(componentManager: components, catalog: catalog),
                crossOverManager: CrossOverManager(),
                sikarugirManager: SikarugirManager(componentManager: components, catalog: catalog),
                sikarugir11Manager: Sikarugir11Manager(componentManager: components, catalog: catalog),
                dxmtManager: DXMTManager(componentManager: components, catalog: catalog),
                triggerController: DualSenseTriggerController(), activityMonitor: ActivityMonitor(), toastCenter: toasts))
            if let answer {
                launcher.askAboutMissingEngine = { [unowned self] missing in
                    asked.append(missing)
                    try meanwhile()
                    return answer
                }
            }
            try bottles.setStatus(.ready, for: id)
            for version in installed { try install("wine", version) }
            if let pinned { try bottles.setRuntime(BottleRuntime(pins: ["wine": pinned]), for: id) }
            let program = bottles.driveCDirectory(for: bottle).appending(path: "Games/g.exe")
            try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("MZ".utf8).write(to: program)
            try bottles.addGame(Game(name: "G", executablePath: "Games/g.exe"), to: id)
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        func install(_ component: String, _ version: String, bin: String = "bin") throws {
            let bin = folder.appending(path: "Components/\(component)/\(version)/\(bin)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            for (name, text) in ["wine": "echo \(version) >> '\(folder.path)/ran'", "wineserver": "exit 0"] {
                let file = bin.appending(path: name)
                try Data("#!/bin/sh\n\(text)\n".utf8).write(to: file)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            }
        }

        /// Until the game's program has ended.
        func ended(_ other: Game? = nil) async throws {
            let id = (other ?? game).id
            for _ in 0..<600 where launcher.isRunning(id) { try await Task.sleep(for: .milliseconds(50)) }
            #expect(!launcher.isRunning(id))
        }

        /// A game that Smart Bottle puts on Sikarugir by itself, in a bottle
        /// that has `installed` of it and is pinned to `pinned`.
        func addAutomaticGame(installed: String, pinned: String) throws -> Game {
            try install("sikarugir", installed, bin: "wswine.bundle/bin")
            try Data().write(to: folder.appending(path: "Components/sikarugir/\(installed)/\(SikarugirManager.assembledMarker)"))
            try bottles.setRuntime(BottleRuntime(pins: ["sikarugir": pinned]), for: id)
            try Data("MZ".utf8).write(to: bottles.driveCDirectory(for: bottle).appending(path: "Games/balatro.exe"))
            try bottles.addGame(Game(name: "Balatro", executablePath: "Games/balatro.exe"), to: id)
            return try #require(bottle.games.last)
        }

        func write(_ name: String, _ value: Any) throws {
            var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            json[name] = value
            try JSONSerialization.data(withJSONObject: json).write(to: file)
            bottles.loadBottles()
        }
    }

    // MARK: Play

    @Test
    func cancelStartsAndChangesNothing() async throws {
        let f = try Fixture(answer: false)
        let before = try Data(contentsOf: f.file)
        #expect(try await !f.launcher.launchSmart(f.game, in: f.bottle))
        #expect(f.asked == [MissingEngine(bottle: "Mine", pinned: "Wine 1.0", instead: "Wine 2.0")])
        #expect(!f.launcher.isRunning(f.game.id) && !f.launcher.isLaunching(in: f.id) && f.ran.isEmpty)
        #expect(try Data(contentsOf: f.file) == before)
        #expect(f.toasts.current == nil)
    }

    @Test(.enabled(if: Rosetta.isInstalled()))
    func goingOnRunsItOnceAndKeepsThePin() async throws {
        let f = try Fixture(answer: true)
        try await f.launcher.launchSmart(f.game, in: f.bottle)
        try await f.ended()
        #expect(f.ran == ["2.0"])
        #expect(f.bottle.runtime?.pins == ["wine": "1.0"])
        #expect(f.bottle.runtime?.lastLaunch?.versions == ["wine": "2.0"])
        #expect(f.asked.count == 1)
        // The answer was for that one time.
        try await f.launcher.launchSmart(f.game, in: f.bottle)
        try await f.ended()
        #expect(f.asked.count == 2)
    }

    /// Also not the engine that Fable chose by itself, whether the bottle's own
    /// version can't be downloaded or its download fails.
    @Test(arguments: [true, false])
    func cancelDoesntSaveTheAutomaticChoice(canBeDownloaded: Bool) async throws {
        let f = try Fixture(answer: false)
        let version = try #require(f.catalog.components[SikarugirManager.componentID]?.version)
        let game = try f.addAutomaticGame(
            installed: "WS12WineSikarugir9.0_1", pinned: canBeDownloaded ? version : "WS12WineSikarugir8.0_1")
        #expect((f.launcher.missingEngine(for: .sikarugir, in: f.bottle) == nil) == canBeDownloaded)
        let before = try Data(contentsOf: f.file), bottle = f.bottle
        try await f.launcher.launchSmart(game, in: f.bottle)
        #expect(f.asked.map(\.instead) == ["Sikarugir (Wine 10) 9.0_1"])
        #expect(try Data(contentsOf: f.file) == before)
        #expect(f.bottle == bottle && f.ran.isEmpty)
    }

    /// What was changed while the question was open isn't undone by the choice.
    @Test(.enabled(if: Rosetta.isInstalled()))
    func goingOnSavesTheAutomaticChoiceAndAsksOnce() async throws {
        let f = try Fixture(answer: true)
        let version = try #require(f.catalog.components[SikarugirManager.componentID]?.version)
        let game = try f.addAutomaticGame(installed: "WS12WineSikarugir9.0_1", pinned: version)
        f.meanwhile = { [unowned f] in
            var edited = game
            edited.arguments = "-mine"
            try f.bottles.updateGame(edited, in: f.id)
        }
        try await f.launcher.launchSmart(game, in: f.bottle)
        try await f.ended(game)
        #expect(f.asked.count == 1 && f.ran == ["WS12WineSikarugir9.0_1"])
        #expect(f.bottle.games.last?.graphicsBackend == .sikarugir && f.bottle.games.last?.arguments == "-mine")
        #expect(f.bottle.runtime?.pins["sikarugir"] == version)
    }

    @Test(.enabled(if: Rosetta.isInstalled()))
    func aBottleWithItsOwnEngineIsNotAskedAbout() async throws {
        for pinned in ["1.0", nil] {
            let f = try Fixture(installed: ["1.0", "2.0"], pinned: pinned, answer: false)
            try await f.launcher.launchSmart(f.game, in: f.bottle)
            try await f.ended()
            #expect(f.asked.isEmpty)
            #expect(f.ran == [pinned ?? "2.0"])
        }
    }

    /// No window to ask in, or a caller that didn't ask.
    @Test
    func withNobodyToAskNothingStarts() async throws {
        let f = try Fixture()
        await #expect(throws: GameLaunchError.self) { try await f.launcher.launchSmart(f.game, in: f.bottle) }
        #expect(throws: GameLaunchError.self) { try f.launcher.launch(f.game, in: f.bottle) }
        #expect(!f.launcher.isRunning(f.game.id) && f.ran.isEmpty)
        let missing = try #require(f.launcher.missingEngine(for: .off, in: f.bottle))
        #expect(GameLaunchError.engineMissing(missing).localizedDescription.contains("Wine 1.0"))
        #expect(missing.message.contains("Wine 1.0") && missing.message.contains("Wine 2.0") && missing.title.contains("Mine"))
    }

    /// The version this Fable downloads is fetched instead of asked about.
    /// Only when that fails is there something to ask.
    @Test
    func aVersionThatCanBeDownloadedIsTriedFirst() async throws {
        let version = try #require(try VersionCatalog.loadBundled().wine?.version)
        let f = try Fixture(installed: ["1.0"], pinned: version, answer: false)
        #expect(f.launcher.missingEngine(for: .off, in: f.bottle) == nil)
        try await f.launcher.launchSmart(f.game, in: f.bottle)
        #expect(f.toasts.current?.style == .error)   // it can't, here
        #expect(f.asked == [MissingEngine(bottle: "Mine", pinned: "Wine \(version)", instead: "Wine 1.0")])
        #expect(f.ran.isEmpty)
    }

    /// Both run on the version this Fable downloads, not on the newest here.
    @Test(arguments: [GraphicsBackend.sikarugir11, .dxmt])
    func theQuestionNamesWhatWouldReallyRun(backend: GraphicsBackend) throws {
        let f = try Fixture()
        let version = try #require(f.catalog.components[Sikarugir11Manager.engineComponentID]?.version)
        try f.install("sikarugir11", "99.0")
        try f.bottles.setRuntime(BottleRuntime(pins: ["sikarugir11": "9.0"]), for: f.id)
        #expect(f.launcher.missingEngine(for: backend, in: f.bottle) == MissingEngine(
            bottle: "Mine", pinned: "Sikarugir (Wine 11) 9.0", instead: "Sikarugir (Wine 11) \(version)"))
        // Nothing to ask about when it is the one the bottle is pinned to.
        try f.bottles.setRuntime(BottleRuntime(pins: ["sikarugir11": version]), for: f.id)
        #expect(f.launcher.missingEngine(for: backend, in: f.bottle) == nil)
        #expect(f.launcher.missingEngine(for: backend, in: f.bottle, afterDownload: true) != nil)
        #expect(f.launcher.missingEngine(for: .crossover, in: f.bottle) == nil)
    }

    /// A bottle without a record is stamped at the start of Fable, with the
    /// engine it runs on and not with a newer one that is there too.
    @Test(arguments: [GraphicsBackend.sikarugir11, .dxmt])
    func aBottleIsntStampedWithAnEngineItDoesntRunOn(backend: GraphicsBackend) throws {
        let f = try Fixture(installed: [], pinned: nil)
        let version = try #require(f.catalog.components[Sikarugir11Manager.engineComponentID]?.version)
        for version in [version, "99.0"] {
            try f.install("sikarugir11", version, bin: "wswine.bundle/bin")
            try put("x", at: f.folder.appending(path: "Components/sikarugir11/\(version)/\(Sikarugir11Manager.assembledMarker)"))
        }
        try f.bottles.setGraphics(backend: backend, for: f.id)
        try #require(f.bottle.runtime == nil)
        f.launcher.stampUnpinnedBottles()
        #expect(f.bottle.runtime?.pins == ["sikarugir11": version])
    }

    /// The pins say something, but this Fable can't read it.
    @Test(.enabled(if: Rosetta.isInstalled()))
    func anUnreadableEngineRecordIsAskedAboutAndKept() async throws {
        let f = try Fixture(answer: true)
        try f.write("runtime", "fromLater")
        f.launcher.stampUnpinnedBottles()
        try await f.launcher.launchSmart(f.game, in: f.bottle)
        try await f.ended()
        #expect(f.asked == [MissingEngine(bottle: "Mine", pinned: nil, instead: "Wine 2.0")])
        #expect(f.ran == ["2.0"])
        #expect(f.bottle.engineRecordIsUnreadable)
        #expect(try String(contentsOf: f.file, encoding: .utf8).contains("fromLater"))
    }

    @Test
    func aGameOnAnUnknownGraphicsEngineDoesntStart() async throws {
        let f = try Fixture(installed: ["1.0"], answer: true)
        try f.write("graphicsBackend", "metal5")
        await #expect(throws: GameLaunchError.self) { try await f.launcher.launchSmart(f.game, in: f.bottle) }
        #expect(throws: GameLaunchError.self) { try f.launcher.launch(f.game, in: f.bottle, onOtherEngine: true) }
        #expect(throws: GameLaunchError.self) { try f.launcher.makeLaunchPlan(f.game, in: f.bottle) }
        await #expect(throws: GameLaunchError.self) { try await f.launcher.makeShortcutPlan(f.game, in: f.bottle) }
        #expect(f.ran.isEmpty && f.asked.isEmpty && f.game.graphicsBackend == nil)
        // A game with a choice of its own isn't affected.
        var own = f.game
        own.graphicsBackend = .off
        #expect(throws: Never.self) { try f.launcher.makeLaunchPlan(own, in: f.bottle) }
    }

    // MARK: Everything else that runs in a bottle

    @Test
    func anInstallerAsksToo() async throws {
        let f = try Fixture(answer: false)
        var worked = false
        await #expect(throws: CancellationError.self) {
            try await f.launcher.whileInstalling(in: f.bottle) { worked = true }
        }
        await #expect(throws: CancellationError.self) { try await f.launcher.confirmDefaultWine(for: f.bottle) }
        #expect(!worked && f.asked.count == 2 && f.bottles.installingBottles.isEmpty)

        let agreed = try Fixture(answer: true)
        try await agreed.launcher.whileInstalling(in: agreed.bottle) { worked = true }
        #expect(worked && agreed.asked.count == 1)
    }

    @Test
    func theSteamWindowAndASteamInstallAskToo() async throws {
        let f = try Fixture(answer: false)
        try f.install("sikarugir", "2.0")
        try f.bottles.setRuntime(BottleRuntime(pins: ["sikarugir": "1.0", "wine": "1.0"]), for: f.id)
        try f.bottles.addGame(Game(name: "Steam", executablePath: SteamPaths.exeRelative), to: f.id)
        try await f.launcher.openSteamWindowOnWine10(in: f.bottle)
        #expect(f.asked.map(\.pinned) == ["Sikarugir (Wine 10) 1.0"])
        #expect(try await f.launcher.agreeOnEngine(for: f.game, in: f.bottle) == nil)
        #expect(f.asked.count == 2 && f.ran.isEmpty)
    }

    /// A shortcut would hold on to the other engine for good.
    @Test
    func noShortcutIsMadeForAnotherEngine() async throws {
        let f = try Fixture(answer: true)
        await #expect(throws: GameLaunchError.self) { try await f.launcher.makeShortcutPlan(f.game, in: f.bottle) }
        #expect(f.asked.isEmpty)
        try f.install("wine", "1.0")
        #expect(try await f.launcher.makeShortcutPlan(f.game, in: f.bottle).wine.path.contains("/wine/1.0/"))
    }

    /// The notice is left out here: `true` stands in for what shows it.
    @Test
    func aShortcutWhoseEngineIsGoneSaysSoAndStartsNothing() async throws {
        let f = try Fixture(installed: ["1.0"])
        let made = try await f.launcher.makeShortcutPlan(f.game, in: f.bottle)
        let plan = GameLauncher.LaunchPlan(
            wine: made.wine, executable: made.executable, arguments: [], environment: [:],
            workingDirectory: made.workingDirectory, logFile: f.folder.appending(path: "it's.log"),
            runtimeKey: made.runtimeKey, releaseWineserver: nil)
        func run() async throws -> ProcessResult {
            let script = ShortcutGenerator.launchScript(plan: plan)
            #expect(script.contains("/usr/bin/osascript"))
            return try await ProcessRunner.run(
                URL(filePath: "/bin/sh"), arguments: ["-c", script.replacingOccurrences(of: "/usr/bin/osascript", with: "/usr/bin/true")])
        }
        #expect(try await run().succeeded)
        #expect(f.ran == ["1.0"])

        try FileManager.default.removeItem(at: f.folder.appending(path: "Components/wine/1.0"))
        try f.install("wine", "2.0")
        #expect(try await !run().succeeded)
        #expect(f.ran == ["1.0"])
        #expect(try String(contentsOf: plan.logFile, encoding: .utf8).contains("wine/1.0/"))
    }
}

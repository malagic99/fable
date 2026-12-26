import Foundation
import Testing
@testable import Fable

/// Real launches through ``GameLauncher``, with a small program in the place
/// of Wine. It does what the game's launch arguments say.
@Suite("Run records of launches", .serialized, .enabled(if: Rosetta.isInstalled(), "a launch asks for Rosetta")) @MainActor
struct RunLaunchTests {
    private static let wine = """
        #include <spawn.h>
        #include <stdio.h>
        #include <stdlib.h>
        #include <string.h>
        #include <unistd.h>
        extern char **environ;
        int main(int argc, char **argv) {
            const char *what = argc > 2 ? argv[2] : "";
            if (!strcmp(what, "wait")) sleep(600);
            if (!strcmp(what, "crash")) {
                fprintf(stderr, "wine: Unhandled page fault on read access to 0 at address 1 (thread 0024), starting debugger...\\n");
                return 5;
            }
            if (!strcmp(what, "handover")) {
                char *next[] = { argv[0], argv[1], "wait", 0 };
                pid_t pid;
                posix_spawn(&pid, argv[0], 0, 0, next, environ);
            }
            return 0;
        }
        """

    @MainActor private struct Fixture {
        let folder: URL, bottles: BottleManager, launcher = GameLauncher(), stats: GameStatsStore, recorder: RunRecorder, id: Bottle.ID
        var bottle: Bottle { bottles.bottle(with: id)! }
        var store: RunStore { RunStore(bottles: bottles.bottlesDirectory) }

        /// - `recording`: false for Fable as it was before.
        init(_ arguments: [String], recording: Bool = true) async throws {
            folder = FileManager.default.temporaryDirectory.appending(path: "fable-launch-\(UUID().uuidString)", directoryHint: .isDirectory)
            bottles = BottleManager(bottlesDirectory: folder.appending(path: "Bottles", directoryHint: .isDirectory))
            id = try bottles.createBottle(name: "B").id
            try bottles.setStatus(.ready, for: id)
            try bottles.setGraphics(backend: .off, for: id)
            let bin = folder.appending(path: "Components/wine/11.10_1/bin", directoryHint: .isDirectory), source = folder.appending(path: "wine.c")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try RunLaunchTests.wine.write(to: source, atomically: true, encoding: .utf8)
            let built = try await ProcessRunner.run(
                URL(filePath: "/usr/bin/clang"), arguments: ["-o", bin.appending(path: "wine").path, source.path])
            try #require(built.succeeded, "\(built.standardError)")

            let catalog = try VersionCatalog.loadBundled()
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
                triggerController: DualSenseTriggerController(), activityMonitor: ActivityMonitor(),
                toastCenter: ToastCenter()))
            stats = GameStatsStore(fileURL: folder.appending(path: "game-stats.json"))
            recorder = RunRecorder(
                store: RunStore(bottles: bottles.bottlesDirectory), patience: .init(every: .milliseconds(20), looks: 3))
            if recording { launcher.runs = recorder }

            var bottle = bottle
            let driveC = bottles.driveCDirectory(for: bottle)
            for (index, argument) in arguments.enumerated() {
                let game = Game(name: "Game \(index)", executablePath: "Games/G\(index)/g\(index).exe", arguments: argument)
                let file = driveC.appending(path: game.executablePath)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: file)
                bottle.games.append(game)
            }
            let data = try JSONEncoder().encode(bottle)
            try data.write(to: bottles.directory(for: bottle).appending(path: "bottle.json"))
            bottles.loadBottles()
        }

        /// Ends only what was started here.
        func remove() async {
            for program in WineProgram.running() where program.isIn(id) { kill(program.pid, SIGKILL) }
            await recorder.waitForWrites()
            try? FileManager.default.removeItem(at: folder)
        }

        func waitForEnd(of game: Game) async throws -> RunRecord {
            for _ in 0..<3000 where recorder.last[game.id]?.findings == nil { try await Task.sleep(for: .milliseconds(10)) }
            await recorder.waitForWrites()
            let run = try #require(store.runs(of: game.id, in: id).records.first)
            #expect(run == recorder.last[game.id])
            return run
        }
    }

    @Test func aCleanEndACrashAndStop() async throws {
        let f = try await Fixture(["", "crash", "wait"])
        let games = f.bottle.games
        for game in games { try f.launcher.launch(game, in: f.bottle) }
        let clean = try await f.waitForEnd(of: games[0]), crash = try await f.waitForEnd(of: games[1])
        // The third still runs, at the same time.
        #expect(f.launcher.isRunning(games[2].id) && f.recorder.last[games[2].id]?.ending == nil)
        f.launcher.stopSmart(games[2], in: f.bottle)
        let stopped = try await f.waitForEnd(of: games[2])
        await f.remove()

        #expect(clean.ending == .exited && clean.exitCode == 0 && clean.crash == nil && clean.durationSeconds != nil)
        #expect(crash.ending == .exited && crash.exitCode == 5 && crash.crash?.hasPrefix("wine: Unhandled page fault") == true)
        #expect(stopped.ending == .interrupted)
        #expect(clean.environment.engines == ["wine": .init(version: "11.10_1")] && clean.environment.backend == .off)
        #expect(clean.log.hasPrefix("B-Game 0-"))
    }

    @Test func aGameThatGoesOnWithoutItsFirstProgram() async throws {
        let f = try await Fixture(["handover"])
        let game = f.bottle.games[0]
        try f.launcher.launch(game, in: f.bottle)
        let run = try await f.waitForEnd(of: game)
        await f.remove()
        #expect(run.ending == .handedOver && run.exitCode == 0)
    }

    /// What the rest of Fable is told about a run: with records, without
    /// them, and when they can't be written.
    @Test func recordsChangeNothingElse() async throws {
        enum Way: CaseIterable { case without, with, unwritable }
        var told: [Way: [String]] = [:]
        for way in Way.allCases {
            let f = try await Fixture(["crash", ""], recording: way != .without)
            if way == .unwritable {
                try Data().write(to: f.bottles.directory(for: f.bottle).appending(path: RunStore.folderName))
            }
            var events: [String] = []
            f.launcher.onAbnormalExit = { events.append("abnormal: \($0)") }
            f.launcher.onCrashSignature = { events.append("signature: \($1) \($2 ?? "none")") }
            f.launcher.onGameFullyExited = { _ in events.append("exited") }
            f.launcher.onProcessLifecycle = { [stats = f.stats] id, pid in
                events.append(pid == nil ? "ended" : "started")
                if pid == nil { stats.sessionEnded(id, engineKey: "wine=11.10_1") } else { stats.sessionStarted(id) }
            }
            for (number, game) in f.bottle.games.enumerated() {
                try f.launcher.launch(game, in: f.bottle)
                for _ in 0..<3000 where events.count(where: { $0 == "exited" }) <= number { try await Task.sleep(for: .milliseconds(10)) }
                let stats = f.stats.stats[game.id]
                events.append("code \(f.launcher.lastExitCode[game.id] ?? -1), log \(f.launcher.lastLog[game.id] != nil)")
                events.append("played \((stats?.totalSeconds ?? 0) > 0) \(stats?.secondsByEngine?.keys.sorted() ?? [])")
            }
            told[way] = events
            await f.remove()
        }
        #expect(told[.without]?.count == 13, "\(told)")
        #expect(told[.with] == told[.without])
        #expect(told[.unwritable] == told[.without])
    }
}

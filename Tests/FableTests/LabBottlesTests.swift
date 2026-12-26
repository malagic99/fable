import Foundation
import Testing
@testable import Fable

/// A lab's bottles and games, with engines made of shell scripts.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LabBottlesTests {
    private static let user = "someone"

    /// A lab whose Wine makes a prefix with the links the real one makes.
    @MainActor
    private struct Bench {
        let place = try! LabPlace()
        let lab: Lab
        let runtime: EngineRuntime
        let stop = StopSignal()
        var bottles: LabBottles { LabBottles(lab: lab, runtime: runtime, inherited: ["PATH": "/usr/bin:/bin", "SECRET": "no"]) }
        /// Made by a stand-in Wine that waits.
        var waiting: URL { place.folder.appending(path: "waiting") }
        /// While this is there, Wine can't be stopped.
        var serverFails: URL { place.folder.appending(path: "server-fails") }
        var log: URL { place.folder.appending(path: "wine.log") }
        /// What a stand-in Wine waits for that nothing else ends.
        var letGo: URL { place.folder.appending(path: "let-go") }
        /// Whether one waited for ten minutes in vain.
        var gaveUp: Bool { place.exists("gave-up") }
        static let waitToBeLetGo = """
        n=0; while [ ! -e "$B/let-go" ]; do /bin/sleep 0.1; n=$((n+1)); [ $n -lt 6000 ] || { touch "$B/gave-up"; exit 0; }; done
        """

        /// `then` runs after the prefix is there.
        init(then: String = "") async throws {
            lab = try await place.makeLab([])
            let components = lab.data.appending(path: "Components")
            var runtime = EngineRuntime(catalog: try .loadBundled(), components: ComponentManager(
                componentsDirectory: components, downloadsDirectory: lab.data.appending(path: "Downloads")))
            runtime.rosettaMarker = URL(filePath: "/bin/sh")
            self.runtime = runtime
            let users = "$WINEPREFIX/drive_c/users/\(LabBottlesTests.user)"
            let wine = """
            export B="${WINEPREFIX%%/the lab/*}"
            echo "HOME=$HOME SECRET=$SECRET" >> '\(place.folder.path.shellQuoted)/wine.log'
            mkdir -p "\(users)" "$WINEPREFIX/drive_c/users/Public/Documents" "$WINEPREFIX/drive_c/windows"
            for f in Desktop Documents Downloads Music Pictures; do ln -sfn "$HOME/$f" "\(users)/$f"; done
            mkdir -p "\(users)/Videos"
            \(then)
            """
            let server = "[ \"$1\" = -w ] && [ ! -e '\(place.folder.path.shellQuoted)/server-fails' ]"
            for folder in ["wine/1/bin", "gptk/3/bin"] {
                for (name, body) in [("wine", wine), ("wine64", wine), ("wineserver", server)] {
                    let file = components.appending(path: "\(folder)/\(name)")
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file)
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
                }
            }
        }

        func create(_ name: String = "One", _ backend: GraphicsBackend = .off) async throws -> Bottle {
            try await bottles.create(name, backend: backend, windowsVersion: .win11, stop: stop, progress: { _ in })
        }

        /// One engine's server fails from now on; the others' work.
        func breakServer(of engine: String) throws {
            let server = lab.data.appending(path: "Components/\(engine)/bin/wineserver")
            try Data("#!/bin/sh\nexit 1\n".utf8).write(to: server)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path)
        }

        func games(in bottle: Bottle) -> [String] {
            let games = folder(bottle).appending(path: "prefix/drive_c/Games").path
            return ((try? FileManager.default.contentsOfDirectory(atPath: games)) ?? []).sorted()
        }

        func folder(_ bottle: Bottle) -> URL { lab.data.appending(path: "Bottles/\(bottle.id.uuidString)") }
        var left: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: lab.data.appending(path: "Bottles").path)) ?? []).sorted() }

        func stopWhenWaiting() async throws {
            for _ in 0..<600 where !FileManager.default.fileExists(atPath: waiting.path) { try await Task.sleep(for: .milliseconds(50)) }
            stop.stop()
        }

        /// A bottle of the real data folder with these games' files.
        func realBottle(_ games: [Game], running backend: GraphicsBackend = .gptk) throws -> Bottle {
            var bottle = Bottle(name: "Real", windowsVersion: .win10)
            bottle.status = .ready
            bottle.graphicsBackend = backend
            bottle.games = games
            let path = "home/Library/Application Support/Fable/Bottles/\(bottle.id.uuidString)"
            for game in games { try place.write("game", "\(path)/prefix/drive_c/\(game.executablePath)") }
            try place.write("sign-in", "\(path)/prefix/user.reg")
            try JSONEncoder().encode(bottle).write(to: place.folder.appending(path: "\(path)/bottle.json"))
            return bottle
        }

        func copy(_ id: UUID, to bottle: Bottle, running: [String] = ["/sbin/launchd"]) async throws -> LabBottles.Added {
            try await bottles.copy(id, from: place.real, to: bottle, homes: [place.home], runningCommands: { running }, stop: stop, progress: { _ in })
        }
    }

    private func code(_ work: () async throws -> Void) async -> String? {
        do { try await work() } catch let problem as CommandMode.Problem { return problem.code } catch { return "\(type(of: error))" }
        return nil
    }

    // MARK: Bottles

    @Test
    func aBottleHasAHomeOfItsOwn() async throws {
        let bench = try await Bench()
        let bottle = try await bench.create("One", .gptk), folder = bench.folder(bottle)
        #expect(bottle.status == .ready && bottle.graphicsBackend == .gptk && bottle.windowsVersion == .win11)
        #expect(bottle.enginePins == ["gptk": "3"])
        let own = folder.appending(path: "prefix/drive_c/users/\(Self.user)")
        for (windows, mac) in BottleHome.folders {
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: own.appending(path: windows).path) == "../../../../home/\(mac)")
        }
        // Everyone's folder isn't a user's.
        #expect(Lab.kind(of: folder.appending(path: "prefix/drive_c/users/Public/Documents")) == S_IFDIR)

        // A copy of the bottle has its own.
        let copy = bench.place.folder.appending(path: "copy")
        try FileManager.default.copyItem(at: folder, to: copy)
        try Data("save".utf8).write(to: copy.appending(path: "prefix/drive_c/users/\(Self.user)/Documents/save"))
        #expect(Lab.kind(of: copy.appending(path: "home/Documents/save")) == S_IFREG)
        #expect(Lab.kind(of: folder.appending(path: "home/Documents/save")) == nil)

        // Wine got the bottle's home, and nothing of the shell's.
        let log = try String(contentsOf: bench.log, encoding: .utf8).split(separator: "\n")
        #expect(!log.isEmpty && log.allSatisfy { $0 == "HOME=\(folder.path)/home SECRET=" })
    }

    @Test
    func anAppsBottleKeepsTheRealHome() throws {
        let place = try LabPlace(), prefix = place.folder.appending(path: "bottle/prefix")
        #expect(BottleHome.of(prefix: prefix) == nil)
        try place.link("bottle/home", to: place.home.path)
        #expect(BottleHome.of(prefix: prefix) == nil)
        #expect(WineEnv.base(prefix: prefix)["HOME"] != prefix.deletingLastPathComponent().appending(path: "home").path)
    }

    @Test
    func aFolderWithFilesIsNotReplacedByALink() throws {
        let place = try LabPlace(), prefix = place.folder.appending(path: "bottle/prefix")
        try BottleHome.make(inBottle: place.folder.appending(path: "bottle"))
        try place.write("save", "bottle/prefix/drive_c/users/me/Documents/save")
        try BottleHome.link(prefix: prefix)
        try BottleHome.link(prefix: prefix)
        #expect(place.exists("bottle/prefix/drive_c/users/me/Documents/save"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: prefix.appending(path: "drive_c/users/me/Videos").path) == "../../../../home/Movies")
    }

    @Test
    func whatALabCantMakeIsSaidFirst() async throws {
        let bench = try await Bench()
        #expect(await code { _ = try await bench.create("a", .dxvk) } == "backend.unsupported")
        #expect(await code { _ = try await bench.create("a", .crossover) } == "backend.unsupported")
        #expect(await code { _ = try await bench.create("a", .sikarugir) } == "engine.notInstalled")
        _ = try await bench.create("Same")
        #expect(await code { _ = try await bench.create("same") } == "bottle.nameTaken")
        // Without the Wine that makes bottles.
        try FileManager.default.removeItem(at: bench.lab.data.appending(path: "Components/wine"))
        do { _ = try await bench.create("b", .gptk); Issue.record("made without Wine") } catch let problem as CommandMode.Problem {
            #expect(problem.code == "engine.notInstalled" && problem.message.contains("lab create --engines wine --lab"))
        }
        #expect(bench.left.count == 1)
    }

    @Test
    func aFailureLeavesNoHalfBottle() async throws {
        let bench = try await Bench(then: "echo broken >&2; exit 5")
        #expect(await code { _ = try await bench.create() } == "bottle.notMade")
        #expect(bench.left.isEmpty)
    }

    @Test(arguments: [true, false])
    func ctrlCAndTheTimeLimitLeaveNoHalfBottle(stopped: Bool) async throws {
        let bench = try await Bench(then: "touch \"${WINEPREFIX%%/the lab/*}/waiting\"; exec /bin/sleep 300")
        var bottles = bench.bottles
        if stopped { Task { try? await bench.stopWhenWaiting() } } else { bottles.timeLimit = 1 }
        let ended = await code { _ = try await bottles.create("One", backend: .off, windowsVersion: .win10, stop: bench.stop, progress: { _ in }) }
        #expect(ended == (stopped ? "CancellationError" : "run.timedOut"))
        #expect(bench.left.isEmpty)
    }

    /// It got TERM only, and the command waited until it ended by itself.
    @Test(arguments: [true, false])
    func aWineThatIgnoresBeingAskedToEndIsEnded(stopped: Bool) async throws {
        let bench = try await Bench(then: "trap '' TERM INT HUP; touch \"$B/waiting\"\n\(Bench.waitToBeLetGo)")
        var bottles = bench.bottles
        if stopped { Task { try? await bench.stopWhenWaiting() } } else { bottles.timeLimit = 1 }
        let ended = await code { _ = try await bottles.create("One", backend: .off, windowsVersion: .win10, stop: bench.stop, progress: { _ in }) }
        #expect(ended == (stopped ? "CancellationError" : "run.timedOut"))
        #expect(!bench.gaveUp && bench.left.isEmpty)
    }

    /// Something Wine left running kept its output open, and the command waited.
    @Test
    func aHelperThatStaysBehindIsNotWaitedFor() async throws {
        // `exec`, or a shell that still has the bottle's name stays behind too.
        // macOS hides that name here, but not on GitHub's machines.
        let bench = try await Bench(then: """
        [ "$1" = wineboot ] && exec /usr/bin/env -u WINEPREFIX /bin/sh -c '\(Bench.waitToBeLetGo)' &
        """)
        let bottle = try await bench.create()
        #expect(bottle.status == .ready && !bench.gaveUp)
        try Data().write(to: bench.letGo)
    }

    @Test(arguments: ["gptk/3", "wine/1"])
    func aBrokenEngineDoesNotKeepBottlesFromBeingMadeOrRemoved(engine: String) async throws {
        let bench = try await Bench()
        try bench.breakServer(of: engine)
        let first = try await bench.create("One", .off), second = try await bench.create("Two", .gptk)
        #expect(first.status == .ready && second.status == .ready)
        #expect(try await bench.bottles.removeUnfinished().isEmpty)
        try await bench.bottles.delete(first)
        try await bench.bottles.delete(second)
        #expect(bench.left.isEmpty)
    }

    /// As a run in the bottle itself does: it knows the prefix by a link.
    @Test
    func aProgramThatReachesTheBottleThroughALinkKeepsIt() async throws {
        let bench = try await Bench(), bottle = try await bench.create()
        try bench.place.link("the lab/work/RUN/prefix", to: bench.folder(bottle).appending(path: "prefix").path)
        let program = Process(), input = Pipe()
        program.executableURL = URL(filePath: "/bin/cat")
        // Among its arguments: macOS hides the variables of its own programs.
        program.arguments = ["-", "WINEPREFIX=\(bench.lab.work.path)/RUN/prefix"]
        program.standardInput = input
        program.standardError = FileHandle.nullDevice
        try program.run()
        defer { program.terminate() }
        // Every server says that Wine is gone, and still this isn't believed.
        #expect(await code { try await bench.bottles.delete(bottle) } == "bottle.stillRunning")
        #expect(bench.left == [bottle.id.uuidString])
        try input.fileHandleForWriting.close()
        program.waitUntilExit()
        try await bench.bottles.delete(bottle)
        #expect(bench.left.isEmpty)
    }

    @Test
    func aPrefixIsKnownByWhereItIs() throws {
        let place = try LabPlace(), prefix = place.folder.appending(path: "one/prefix")
        try place.write("", "one/prefix/user.reg")
        try place.write("", "two/prefix/user.reg")
        try place.link("link", to: "one")
        let folder = place.folder.path
        #expect(WineProcesses.isPrefix("\(folder)/one/prefix", at: prefix))
        #expect(WineProcesses.isPrefix("\(folder)/link/prefix/", at: prefix))
        #expect(WineProcesses.isPrefix("\(folder)/one/prefix", at: place.folder.appending(path: "link/prefix")))
        #expect(!WineProcesses.isPrefix("\(folder)/two/prefix", at: prefix))
        #expect(!WineProcesses.isPrefix("\(folder)/gone/prefix", at: prefix) && !WineProcesses.isPrefix("", at: prefix))
        // The same name, once the folder is gone.
        let gone = place.folder.appending(path: "gone")
        #expect(WineProcesses.isPrefix(gone.path, at: gone))
    }

    @Test
    func aBottleWineMayRunInIsKept() async throws {
        let bench = try await Bench(), bottle = try await bench.create()
        try Data().write(to: bench.serverFails)
        #expect(await code { try await bench.bottles.delete(bottle) } == "bottle.stillRunning")
        #expect(Lab.kind(of: bench.folder(bottle).appending(path: "bottle.json")) == S_IFREG)
        // Nor is a new one removed under a Wine that still runs.
        #expect(await code { _ = try await bench.create("Two") } == "lab.leftovers")
        #expect(bench.left.count == 2)
        try FileManager.default.removeItem(at: bench.serverFails)
        #expect(try await bench.bottles.removeUnfinished().count == 1)
        #expect(bench.left == [bottle.id.uuidString])
        try await bench.bottles.delete(try bench.bottles.bottle("ONE"))
        #expect(bench.left.isEmpty)
        #expect(await code { _ = try bench.bottles.bottle("One") } == "bottle.notFound")
    }

    // MARK: Games

    @Test
    func aFolderIsAddedAsAGame() async throws {
        let bench = try await Bench(), bottle = try await bench.create()
        try bench.place.write("MZ", "repro/bin/repro.exe")
        try bench.place.write("x", "repro/steam_api64.dll")
        let source = bench.place.folder.appending(path: "repro")
        func add(_ folder: URL, _ program: String, _ backend: GraphicsBackend? = nil) async throws -> LabBottles.Added {
            try await bench.bottles.add(folder, program: program, to: bottle, name: nil, backend: backend, arguments: "-w",
                                        homes: [bench.place.home], stop: bench.stop, progress: { _ in })
        }
        let first = try await add(source, "bin\\repro.exe"), second = try await add(source, "./bin/repro.exe", .gptk)
        #expect(first.game.executablePath == "Games/repro/bin/repro.exe" && first.folder == "Games/repro" && first.needsSteam)
        #expect(second.game.executablePath == "Games/repro 2/bin/repro.exe")
        let games = try bench.bottles.bottle("One").games
        #expect(games.map(\.name) == ["repro", "repro"] && games.map(\.graphicsBackend) == [nil, .gptk] && games[0].arguments == "-w")

        for program in ["../repro/bin/repro.exe", "/bin/sh.exe", "C:/a.exe", "bin//repro.exe", "", "steam_api64.dll"] {
            #expect(await code { _ = try await add(source, program) } == "UsageError", "\(program)")
        }
        #expect(await code { _ = try await add(source, "none.exe") } == "program.unreadable")
        #expect(await code { _ = try await add(source.appending(path: "none"), "a.exe") } == "folder.unreadable")
        #expect(await code { _ = try await add(bench.place.home, "a.exe") } == "game.sharedFolder")
        #expect(await code { _ = try await add(bench.lab.root, "a.exe") } == "game.sharedFolder")
        #expect(bench.games(in: bottle) == ["repro", "repro 2"])
    }

    /// Such as a Wine prefix in the folder, whose links lead to the user's own
    /// folders: these were copied with it.
    @Test
    func aFolderWithALinkToTheUsersFilesIsNotAdded() async throws {
        let bench = try await Bench(), bottle = try await bench.create()
        try bench.place.write("MZ", "repro/repro.exe")
        try bench.place.write("private", "home/Documents/letter")
        try bench.place.link("repro/same.exe", to: "repro.exe")
        func add() async throws {
            _ = try await bench.bottles.add(
                bench.place.folder.appending(path: "repro"), program: "same.exe", to: bottle, name: nil, backend: nil, arguments: "",
                homes: [bench.place.home], stop: bench.stop, progress: { _ in })
        }
        // One that stays inside is fine.
        try await add()
        try bench.place.link("repro/users/me/Documents", to: bench.place.home.appending(path: "Documents").path)
        #expect(await code { try await add() } == "game.linksOutside")
        #expect(bench.games(in: bottle) == ["repro"])
        #expect(try bench.bottles.bottle("One").games.count == 1)
    }

    @Test
    func aRealGameComesWithItsOwnFolderOnly() async throws {
        let bench = try await Bench(), bottle = try await bench.create()
        var game = Game(name: "Real game", executablePath: "Games/Own/bin/own.exe", arguments: "-w", environment: ["KEY": "value"])
        game.controllerMode = .xbox
        let beside = Game(name: "Beside", executablePath: "Games/Beside/b.exe")
        let original = try bench.realBottle([game, beside])
        let before = try FileManager.default.subpathsOfDirectory(atPath: bench.place.real.path).sorted()

        #expect(await code { _ = try await bench.copy(game.id, to: bottle, running: ["c:\\games\\own\\bin\\own.exe /\(original.id.uuidString.lowercased())/"]) } == "game.running")
        #expect(await code { _ = try await bench.copy(game.id, to: bottle, running: []) } == "programs.unreadable")
        #expect(await code { _ = try await bench.copy(UUID(), to: bottle) } == "game.notFound")

        let added = try await bench.copy(game.id, to: bottle)
        #expect(added.game.id != game.id && added.game.executablePath == "Games/Own/bin/own.exe" && !added.needsSteam)
        #expect(added.game.arguments == "-w" && added.game.environment == ["KEY": "value"] && added.game.controllerMode == .xbox)
        // Its bottle's backend, which this bottle doesn't have.
        #expect(added.game.graphicsBackend == .gptk)
        #expect(added.notCopied?.contains { $0.kind == .windowsVersion && $0.original == "win10" && $0.lab == "win11" } == true)
        let drive = bench.folder(bottle).appending(path: "prefix/drive_c")
        #expect(try FileManager.default.subpathsOfDirectory(atPath: drive.appending(path: "Games").path).sorted() == ["Own", "Own/bin", "Own/bin/own.exe"])
        #expect(Lab.kind(of: bench.folder(bottle).appending(path: "prefix/user.reg")) == nil)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: bench.place.real.path).sorted() == before)
    }

    @Test
    func aLinkOutOfTheGameIsRefusedAndNothingStays() async throws {
        let bench = try await Bench(), bottle = try await bench.create()
        let game = Game(name: "Leaky", executablePath: "Games/Leaky/l.exe"), original = try bench.realBottle([game])
        try bench.place.link("home/Library/Application Support/Fable/Bottles/\(original.id.uuidString)/prefix/drive_c/Games/Leaky/out", to: "../../../user.reg")
        #expect(await code { _ = try await bench.copy(game.id, to: bottle) } == "game.linksOutside")
        bench.stop.stop()
        let fine = Game(name: "Fine", executablePath: "Games/Fine/f.exe")
        _ = try bench.realBottle([fine])
        #expect(await code { _ = try await bench.copy(fine.id, to: bottle) } == "CancellationError")
        #expect(bench.games(in: bottle).isEmpty)
        #expect(try bench.bottles.bottle("One").games.isEmpty)
    }

    /// Ctrl-C was heard only between two files. This one is on another disk, so
    /// it can't be cloned.
    @Test
    func aStoppedCopyEndsWithinAFile() async throws {
        let place = try LabPlace(), copy = place.folder.appending(path: "copy")
        let large = URL(filePath: "/System/Library/Fonts/Apple Color Emoji.ttc")
        let copying = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            try DirectoryCopier.copyFile(large, to: copy)
        }
        await #expect(throws: CancellationError.self) { try await copying.value }
        #expect(!place.exists("copy"))
    }

    /// An engine is copied as it is, with its links. But a folder that can't be
    /// written would leave a copy that can't be deleted.
    @Test
    func aCopiedFolderIsTheSame() async throws {
        let place = try LabPlace(), folder = place.folder.appending(path: "engine"), copy = place.folder.appending(path: "copy")
        let program = try place.write("wine", "engine/bin/wine")
        try place.write("text", "engine/closed/read me.txt")
        try place.link("engine/bin/wine64", to: "wine")
        try place.link("engine/nowhere", to: "/not/there")
        #expect(mkdir(folder.appending(path: "empty").path, 0o755) == 0)
        #expect(chmod(program.path, 0o755) == 0 && chmod(folder.appending(path: "closed").path, 0o555) == 0)
        defer { chmod(folder.appending(path: "closed").path, 0o755) }

        try DirectoryCopier.copyFolder(folder, to: copy)
        #expect(try RuntimeManifest(version: "1", filesAt: copy).id == RuntimeManifest(version: "1", filesAt: folder).id)
        #expect(place.exists("copy/empty") && place.exists("copy/nowhere"))
        var info = stat()
        #expect(stat(copy.appending(path: "bin/wine").path, &info) == 0 && info.st_mode & 0o777 == 0o755)
        try FileManager.default.removeItem(at: copy)

        #expect(chmod(program.path, 0o000) == 0)
        let failure = #expect(throws: DirectoryCopier.Failure.self) { try DirectoryCopier.copyFolder(folder, to: copy) }
        #expect(failure?.errorDescription == "\(program.path): Permission denied")
        #expect(chmod(program.path, 0o755) == 0)

        let stopped = place.folder.appending(path: "stopped")
        let copying = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            try DirectoryCopier.copyFolder(folder, to: stopped)
        }
        await #expect(throws: CancellationError.self) { try await copying.value }
        #expect(!place.exists("stopped/bin/wine"))
    }

    /// `copyfile` takes "go on" after an error as "try again", for ever.
    @Test
    func aWriteThatFailsIsNotTriedAgain() {
        #expect(!DirectoryCopier.goesOn(at: COPYFILE_ERR, isCancelled: false))
        #expect(DirectoryCopier.goesOn(at: COPYFILE_PROGRESS, isCancelled: false))
        #expect(!DirectoryCopier.goesOn(at: COPYFILE_PROGRESS, isCancelled: true))
    }

    @Test
    func aCopiedFileIsStillAClone() async throws {
        let place = try LabPlace(), file = try place.write(String(repeating: "x", count: 100_000), "game/a.pak")
        let copy = place.folder.appending(path: "copy")
        try await DirectoryCopier.copy(file.deletingLastPathComponent(), to: copy, stopsInsideFiles: true)
        let copied = copy.appending(path: "a.pak")
        #expect(try Data(contentsOf: copied) == Data(contentsOf: file))
        guard try copied.resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning == true else { return }
        #expect(try copied.resourceValues(forKeys: [.mayShareFileContentKey]).mayShareFileContent == true)
        // As with `copyItem`: nothing is written over.
        #expect(throws: POSIXError.self) { try DirectoryCopier.copyFile(file, to: copied) }
    }

    /// The size and the room are looked at in the task that is cancelled. They
    /// had one of their own, which didn't hear of it.
    @Test
    func stoppingReachesWhatComesBeforeTheCopy() async throws {
        let place = try LabPlace(), started = StopSignal(), heard = StopSignal()
        try place.write("12345", "game/a")
        let copying = Task {
            try await DirectoryCopier.copy(place.folder.appending(path: "game"), to: place.folder.appending(path: "copy"), beforeCopying: { size in
                #expect(size == 5)
                started.stop()
                for _ in 0..<6000 where !Task.isCancelled { usleep(10_000) }
                if Task.isCancelled { heard.stop() }
            })
        }
        while !started.isStopped { try await Task.sleep(for: .milliseconds(10)) }
        copying.cancel()
        await #expect(throws: CancellationError.self) { try await copying.value }
        #expect(heard.isStopped && !place.exists("copy"))
    }

    // MARK: What the app shares

    @MainActor private final class Steps { var all: [String] = [] }

    /// The order the app's New Bottle sheet depends on.
    @Test
    func aBottleIsReadyLastAndDiscardedOnAnyError() async throws {
        let bench = try await Bench(), manager = BottleManager(bottlesDirectory: bench.place.folder.appending(path: "app"))
        let steps = Steps()
        let bottle = try manager.createBottle(name: "A", windowsVersion: .win10)
        func finish(failing: String?) async throws {
            func step(_ name: String) throws {
                steps.all.append("\(name) \(manager.bottle(with: bottle.id)!.status.rawValue)")
                if failing == name { throw CancellationError() }
            }
            try await BottleProvisioning.finish(
                bottle, bottleManager: manager, wineManager: bench.runtime.wine,
                prepareWine: { try step("wine") }, setUp: { try step("setUp") }, discard: { steps.all.append("discard") })
        }
        await #expect(throws: CancellationError.self) { try await finish(failing: "wine") }
        await #expect(throws: CancellationError.self) { try await finish(failing: "setUp") }
        try await finish(failing: nil)
        #expect(steps.all == ["wine provisioning", "discard", "wine provisioning", "setUp provisioning", "discard", "wine provisioning", "setUp provisioning"])
        #expect(manager.bottle(with: bottle.id)?.status == .ready)
    }

    @Test
    func theCommandsSayWhatTheyMayDo() {
        #expect(BottleCommands.all.count == 4 && BottleCommands.all.allSatisfy { $0.spec.needsLab })
        // Only these two get to read the real data folder.
        #expect(CommandRegistry.all.map(\.spec).filter(\.readsRealData).map { $0.path.joined(separator: " ") }.sorted() == ["game copy", "lab create"])
    }
}

private extension String {
    /// For use between single quotes.
    var shellQuoted: String { replacingOccurrences(of: "'", with: #"'\''"#) }
}

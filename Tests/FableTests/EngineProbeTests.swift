import Foundation
import Testing
@testable import Fable

/// The probe around a stand-in engine made of shell scripts: how every kind
/// of run ends, what is kept of it, and that nothing stays behind.
@MainActor
@Suite("Engine probe")
struct EngineProbeTests {
    private let fm = FileManager.default

    /// A folder with engines, a program, and room for a run's folders.
    @MainActor
    private struct Bench {
        let root: URL
        let runtime: EngineRuntime
        var components: URL { root.appending(path: "Components") }
        var work: URL { root.appending(path: "work") }
        var files: URL { root.appending(path: "files") }
        /// While this is there, the wineserver can't tell that Wine is gone.
        var serverFails: URL { root.appending(path: "server-fails") }
        /// One line per wineserver call: what it was told, and the prefix.
        var serverLog: URL { root.appending(path: "wineserver.log") }
        /// Made by a stand-in Wine that is about to wait.
        var waiting: URL { root.appending(path: "waiting") }

        init(rosetta: Bool = true) throws {
            let root = FileManager.default.temporaryDirectory
                .appending(path: "engine-probe-\(UUID().uuidString)", directoryHint: .isDirectory)
            self.root = root
            var runtime = EngineRuntime(catalog: try .loadBundled(), components: ComponentManager(
                componentsDirectory: root.appending(path: "Components"),
                downloadsDirectory: root.appending(path: "Downloads")))
            runtime.rosettaMarker = rosetta ? URL(filePath: "/bin/sh") : root.appending(path: "no-rosetta")
            self.runtime = runtime
            try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
            try Data("MZ".utf8).write(to: root.appending(path: "program.exe"))
        }

        /// An engine whose Wine is `wine`, a shell script.
        func addSikarugir(wine: String) throws {
            let engine = components.appending(path: "sikarugir/1", directoryHint: .isDirectory)
            try addBundle(in: engine, wine: wine)
            try Data("1".utf8).write(to: engine.appending(path: SikarugirManager.assembledMarker))
        }

        @discardableResult
        func addSikarugir11(_ other: String? = nil, wine: String) throws -> URL {
            let version = try #require(try VersionCatalog.loadBundled().components[Sikarugir11Manager.engineComponentID]).version
            let engine = components.appending(path: "sikarugir11/\(other ?? version)", directoryHint: .isDirectory)
            try addBundle(in: engine, wine: wine)
            try Data("1.0.27".utf8).write(to: engine.appending(path: Sikarugir11Manager.assembledMarker))
            return engine
        }

        func addDXMT(wine: String) throws {
            let engine = try addSikarugir11(wine: "exit 1")
            let package = components.appending(path: "dxmt/2", directoryHint: .isDirectory)
            for file in ["system32/d3d11.dll", "x86_64-unix/winemetal.so"] {
                let url = package.appending(path: file)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("DXMT".utf8).write(to: url)
            }
            let copy = DXMTManager.engineDirectory(package: package, sikarugirEngineRoot: engine)
            try addBundle(in: copy, wine: wine)
            try Data().write(to: copy.appending(path: DXMTManager.engineMarker))
        }

        /// Fable's own Wine, and a DXVK like the one a lab gets.
        func addDXVK(wine: String) throws {
            let engine = components.appending(path: "wine/1", directoryHint: .isDirectory)
            try addBundle(in: engine, wine: wine)
            for file in ["x64/d3d11.dll", "x64/dxgi.dll", "x32/d3d11.dll"] {
                try addLibrary(file, at: components.appending(path: "dxvk/3.0/\(file)"))
            }
        }

        func addLibrary(_ text: String, at url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try DXVKEngineTestTests.library(text).write(to: url)
        }

        private func addBundle(in engine: URL, wine: String) throws {
            let bin = engine.appending(path: "wswine.bundle/bin", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            // Like the real one when nothing runs: 1 for -k, 0 for -w.
            let server = "echo \"$1 $WINEPREFIX\" >> '\(serverLog.path)'; [ \"$1\" = -w ] && [ ! -e '\(serverFails.path)' ]"
            for (name, body) in [("wine", wine), ("wineserver", server)] {
                let url = bin.appending(path: name)
                try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
        }

        func request(_ backend: GraphicsBackend = .sikarugir, timeout: Double = 300) -> EngineProbeRequest {
            EngineProbeRequest(
                program: root.appending(path: "program.exe"), programName: "program.exe",
                writesResultFile: false, backend: backend, timeout: timeout, workFolder: work.appending(path: UUID().uuidString), filesFolder: files)
        }

        func run(_ request: EngineProbeRequest, stop: StopSignal? = nil) async -> EngineProbeRun {
            await EngineProbe.run(request, on: runtime, stop: stop)
        }

        func file(_ name: String) throws -> String {
            try String(contentsOf: files.appending(path: name), encoding: .utf8)
        }

        var serverLines: [String] {
            get throws { try String(contentsOf: serverLog, encoding: .utf8).split(separator: "\n").map(String.init) }
        }

        /// Wine was told to end, and waited for, in this request's prefix.
        func stoppedWine(of request: EngineProbeRequest) throws -> Bool {
            let prefix = "/\(request.workFolder.lastPathComponent)/prefix"
            let calls = try String(contentsOf: serverLog, encoding: .utf8).split(separator: "\n")
                .filter { $0.hasSuffix(prefix) }.map { $0.prefix(2) }
            return calls.suffix(2) == ["-k", "-w"]
        }

        // MARK: A lab's bottle

        /// While this is there, a program of the game's runs, with a window.
        var playing: URL { root.appending(path: "playing") }

        /// The stand-in for a game: `first`, once Wine is ready. Then its
        /// window is there, which ends the shorter runs, and `then` follows.
        func game(_ first: String = "", then: String = "exec sleep 600") -> String {
            "case \"$*\" in *'/c exit'*) echo ready >> '\(root.path)/setup.log'; exit 0;; esac\n\(first)\ntouch '\(playing.path)'\n\(then)"
        }

        /// A program that waits for as many seconds as it is told. Built here:
        /// macOS hides the variables of its own programs, and macOS 15 ends a
        /// copy of one that was signed again.
        func addProgram(_ name: String) throws -> URL {
            let file = root.appending(path: "programs/\(name)")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let source = file.appendingPathExtension("c")
            defer { try? FileManager.default.removeItem(at: source) }
            try Data("#include <stdlib.h>\n#include <unistd.h>\nint main(int n, char **a) { sleep(n > 1 ? atoi(a[1]) : 0); }".utf8).write(to: source)
            let build = try Process.run(URL(filePath: "/usr/bin/clang"), arguments: ["-o", file.path, source.path])
            build.waitUntilExit()
            try #require(build.terminationStatus == 0)
            return file
        }

        func bottle() throws -> LabGame {
            let folder = root.appending(path: "Bottles/one", directoryHint: .isDirectory)
            let game = Game(name: "Game", executablePath: "Games/Game/game.exe", arguments: "-windowed", environment: ["MINE": "1"])
            let source = LabGame(folder: folder, bottle: Bottle(name: "One"), game: game)
            for place in [source.driveC.appending(path: "Games/Game"), source.home.appending(path: "Documents")] {
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            }
            try Data("MZ".utf8).write(to: source.driveC.appending(path: "Games/Game/game.exe"))
            return source
        }

        func gameRequest(watching seconds: Double = 0.2, startLimit: Double = 60) throws -> GameProbeRequest {
            var request = GameProbeRequest(
                source: try bottle(), backend: .sikarugir, watchSeconds: seconds, startLimit: startLimit,
                workFolder: work.appending(path: UUID().uuidString), filesFolder: files)
            let playing = playing.path
            request.programs = { _ in [] }
            request.look = { _, _ in
                guard FileManager.default.fileExists(atPath: playing) else { return .init() }
                return .init(programs: [.init(pid: 1, name: "game.exe")], windows: [.init(id: 1, width: 1280, height: 720)])
            }
            request.grace = 0
            return request
        }

        var leftInWork: [String] { (try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? [] }

        /// Gives `stop` once a stand-in Wine waits.
        /// Getting there has taken over 30 seconds on a busy Mac. Stopping
        /// earlier would test something else.
        func stopWhenWaiting(_ stop: StopSignal) async throws {
            let begun = Date()
            while !FileManager.default.fileExists(atPath: waiting.path), Date().timeIntervalSince(begun) < 300 {
                try await Task.sleep(for: .milliseconds(50))
            }
            stop.stop()
        }
    }

    // MARK: How a run ends

    @Test
    func aProgramsOutputIsKeptAndNothingElse() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: #"for a in "$@"; do echo "[$a]"; done; echo oops >&2; exit 3"#)
        var request = bench.request()
        request.arguments = ["two words", #"a"b'c"#, "", "plain"]

        let run = await bench.run(request)
        #expect(run.exit == .exited(3))
        #expect(run.failureCode == nil && !run.interrupted && run.problems.isEmpty)
        #expect(run.versions == ["sikarugir": "1"])
        let program = request.workFolder.appending(path: "prefix/drive_c/fable-canary/program.exe").path
        #expect(run.output == "[\(program)]\n[two words]\n[a\"b'c]\n[]\n[plain]\n")
        #expect(run.errorTail == "oops")
        #expect(try bench.file("output.txt") == run.output)
        #expect(try bench.file("stderr.txt") == "oops\n")
        #expect(try bench.file("launch.txt").contains("fable: engine sikarugir 1\n"))
        #expect(try bench.stoppedWine(of: request))
        #expect(bench.leftInWork.isEmpty)
    }

    /// Fable's test programs run as a game would, in a console window, and
    /// answer in a file. Any other console program is run without the window,
    /// which would swallow what it prints.
    @Test
    func onlyFablesOwnProgramsGetAConsoleWindow() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: #"echo "$1"; [ "$1" = wineconsole ] && echo "$3 $4" > result.txt; exit 0"#)
        var request = bench.request()
        request.program = try #require(EngineCanary.program)
        request.arguments = [EngineCanary.resultName, "no-d3d12"]
        request.writesResultFile = true
        #expect(await bench.run(request).output == "result.txt no-d3d12\n")
        #expect(try bench.file("output.txt") == "result.txt no-d3d12\n")

        // Whatever its arguments are.
        request.writesResultFile = false
        request.workFolder = bench.work.appending(path: "second")
        #expect(await bench.run(request).output.hasSuffix("/fable-canary/program.exe\n"))
    }

    @Test
    func aCrashIsAnEnding() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: "echo before; kill -SEGV $$")
        let run = await bench.run(bench.request())
        #expect(run.exit == .signalled(SIGSEGV))
        #expect(run.output == "before\n")
        #expect(run.failureCode == nil)
        #expect(bench.leftInWork.isEmpty)
    }

    @Test
    func aHangEndsAtTheTimeLimit() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        // One that doesn't listen, either.
        try bench.addSikarugir(wine: "trap '' TERM; echo before; while :; do sleep 1; done")
        let request = bench.request(timeout: 1)
        let run = await bench.run(request)
        #expect(run.exit == .timedOut)
        #expect(run.output == "before\n")
        #expect(!run.interrupted && run.failureCode == nil)
        #expect(try bench.stoppedWine(of: request))
        #expect(bench.leftInWork.isEmpty)
    }

    @Test
    func stopEndsARunningProgram() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: "echo before; touch '\(bench.waiting.path)'; exec sleep 600")
        let stop = StopSignal(), request = bench.request()
        async let run = bench.run(request, stop: stop)
        try await bench.stopWhenWaiting(stop)
        let ended = await run
        #expect(ended.interrupted)
        #expect(ended.failureCode == nil)
        #expect(ended.output == "before\n")
        #expect(try bench.stoppedWine(of: request))
        #expect(bench.leftInWork.isEmpty)
    }

    // MARK: Getting the engine ready

    /// Sikarugir 11 makes the prefix before the program: most of a cold run.
    @Test
    func stopWhileTheEngineIsMadeReady() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir11(wine: #"[ "$1" = reg ] || echo "program ran"; touch '\#(bench.waiting.path)'; exec sleep 600"#)
        let stop = StopSignal(), request = bench.request(.sikarugir11)
        async let run = bench.run(request, stop: stop)
        try await bench.stopWhenWaiting(stop)
        let ended = await run
        #expect(ended.interrupted)
        #expect(ended.failureCode == StepCode.runInterrupted.rawValue)
        #expect(ended.output.isEmpty)
        #expect(try bench.stoppedWine(of: request))
        #expect(bench.leftInWork.isEmpty)
    }

    @Test
    func gettingReadyHasATimeLimitToo() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir11(wine: "echo stuck >&2; exec sleep 600")
        let request = bench.request(.sikarugir11, timeout: 1)
        let run = await bench.run(request)
        #expect(run.exit == .timedOut)
        #expect(run.failureCode == StepCode.runTimedOut.rawValue)
        #expect(try bench.file("stderr.txt") == "stuck\n")
        #expect(try bench.stoppedWine(of: request))
        #expect(bench.leftInWork.isEmpty)
    }

    /// The commands are the ones a launch uses, and one that fails is named.
    @Test
    func theRegistryIsWrittenAsForALaunch() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        let log = bench.root.appending(path: "wine.log")
        try bench.addSikarugir11(wine: """
            echo "$*|$DXVK_HUD|$SikarugirAppWine11" >> '\(log.path)'
            [ "$5" = dxgi ] && exit 4
            exit 0
            """)
        var request = bench.request(.sikarugir11)
        request.inheritedEnvironment = ["PATH": "/usr/bin:/bin", "DXVK_HUD": "1"]
        let run = await bench.run(request)
        #expect(run.exit == .exited(0))
        #expect(run.versions == ["sikarugir11": "11.0_1", "sikarugir-template": "1.0.27"])
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(lines.dropLast().map(String.init) == Sikarugir11Manager.registryCommands().map { $0.joined(separator: " ") + "||1" })
        #expect(try bench.file("stderr.txt").contains("/v dxgi /t REG_SZ /d builtin /f” ended with exit code 4"))
    }

    @Test(arguments: [GraphicsBackend.sikarugir, .sikarugir11, .dxmt, .gptk, .dxvk])
    func aMissingEngineIsNamedAndNotDownloaded(backend: GraphicsBackend) async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        let run = await bench.run(bench.request(backend))
        #expect(run.failureCode == StepCode.engineNotInstalled.rawValue)
        if case .couldNotStart(let reason) = run.exit { #expect(!reason.isEmpty) } else { Issue.record("got \(run.exit)") }
        #expect(run.versions.isEmpty)
        #expect(!fm.fileExists(atPath: bench.root.appending(path: "Downloads").path))
        #expect(bench.leftInWork.isEmpty)
    }

    @Test
    func aProgramThatWasChangedMeanwhileDoesNotRun() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: "echo ran")
        var request = bench.request()
        request.programSHA256 = try ChecksumVerifier.sha256(of: request.program)
        #expect(await bench.run(request).output == "ran\n")

        try Data("built again".utf8).write(to: request.program)
        request.workFolder = bench.work.appending(path: "second")
        let run = await bench.run(request)
        #expect(run.failureCode == StepCode.programDiffers.rawValue)
        #expect(run.output.isEmpty)
        #expect(bench.leftInWork.isEmpty)
    }

    /// A copied link would lead nowhere from the prefix, or to whatever the
    /// program is by then.
    @Test
    func aLinkToAProgramRunsTheProgramItself() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: #"[ -L "$1" ] && echo link; cat "$1""#)
        let link = bench.root.appending(path: "latest.exe")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "program.exe")
        var request = bench.request()
        request.program = link
        request.programName = "latest.exe"
        request.programSHA256 = try ChecksumVerifier.sha256(of: link)
        let run = await bench.run(request)
        #expect(run.failureCode == nil)
        #expect(run.output == "MZ")
    }

    @Test
    func aMissingRosettaIsNamed() async throws {
        let bench = try Bench(rosetta: false)
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: "echo ran")
        let run = await bench.run(bench.request())
        #expect(run.failureCode == StepCode.rosettaMissing.rawValue)
        #expect(run.output.isEmpty)
    }

    @Test
    func dxmtRunsOnItsOwnEngineWithItsLibrariesInPlace() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addDXMT(wine: "cat ../windows/system32/d3d11.dll")
        let run = await bench.run(bench.request(.dxmt))
        #expect(run.output == "DXMT")
        #expect(run.versions == ["dxmt": "2", "sikarugir11": "11.0_1"])
        #expect(bench.runtime.root(ofComponent: "dxmt", version: "2") != nil)
        // What bottles are stamped with stays as it was.
        #expect(bench.runtime.launchVersions(for: .dxmt) == ["sikarugir11": "11.0_1"])
    }

    /// A newer engine than this Fable downloads can be there, left by a beta.
    /// Neither runs on it, so neither may be recorded as if it did.
    @Test(arguments: [GraphicsBackend.dxmt, .sikarugir11], [nil, "8.0"])
    func aNewerEngineThatDoesntRunIsNotRecorded(backend: GraphicsBackend, pin: String?) throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addDXMT(wine: "exit 1")
        try bench.addSikarugir11("99.0", wine: "exit 1")
        let pins = pin.map { ["sikarugir11": $0] } ?? [:]
        EnginePins.$current.withValue(pins) {
            #expect(bench.runtime.launchVersions(for: backend)["sikarugir11"] == "11.0_1")
        }
        #expect(bench.runtime.versions(for: backend, pins: pins)["sikarugir11"] == "11.0_1")
        // A bottle that was moved to it does run on it.
        EnginePins.$current.withValue(["sikarugir11": "99.0"]) {
            #expect(bench.runtime.launchVersions(for: backend)["sikarugir11"] == "99.0")
        }
    }

    /// The libraries are where winetricks puts them, the variables those of a
    /// launch, and Wine is asked whose libraries it loads.
    @Test
    func dxvkRunsWithItsLibrariesInTheBottle() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        let script = #"""
            cd "$WINEPREFIX/drive_c/windows"
            { ls system32 syswow64 | tr '\n' ' '; echo; tail -c 13 system32/d3d11.dll; echo; echo "$WINEDLLOVERRIDES|$WINEDEBUG"; } > ../fable-canary/result.txt
            cat ../fable-canary/result.txt
            echo 'info:  DXVK: v3.0' >&2
            """#
        try bench.addDXVK(wine: script)
        var request = bench.request(.dxvk)
        request.writesResultFile = true
        let run = await bench.run(request)
        #expect(run.failureCode == nil)
        let lines = run.output.split(separator: "\n").map(String.init)
        #expect(lines.first == "system32: d3d11.dll dxgi.dll  syswow64: d3d11.dll ")
        #expect(lines.dropFirst().first == "x64/d3d11.dll")
        #expect(lines.last?.contains("d3d9,d3d10core,d3d11,d3d12,d3d12core,dxgi=n") == true)
        #expect(lines.last?.hasSuffix("|\(WineEnv.debugDiagnostic),+loaddll") == true)
        #expect(try bench.file("launch.txt").contains("+loaddll"))
        #expect(run.dxvk?.version == "v3.0")
        #expect(run.versions == ["wine": "1", "dxvk": "3.0"])
        // What bottles are stamped with stays as it was.
        #expect(bench.runtime.launchVersions(for: .dxvk) == ["wine": "1"])
        #expect(bench.leftInWork.isEmpty)

        // A program of one's own runs as a launch would start it.
        request.writesResultFile = false
        request.workFolder = bench.work.appending(path: "second")
        let own = await bench.run(request)
        #expect(own.output.contains("x64/d3d11.dll") && !own.output.contains("loaddll"))
        #expect(own.dxvk == nil)
    }

    /// The app tests the DXVK that is in the bottle, not another one.
    @Test
    func aBottlesOwnDXVKIsTestedAndLeftAsItIs() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addDXVK(wine: #"tail -c 9 "$WINEPREFIX/drive_c/windows/system32/d3d11.dll""#)
        let driveC = bench.root.appending(path: "mine/drive_c")
        let library = driveC.appending(path: "windows/system32/d3d11.dll")
        try bench.addLibrary("my bottle", at: library)
        var request = bench.request(.dxvk)
        request.dxvk = .init(inBottle: driveC)
        #expect(await bench.run(request).output == "my bottle")
        #expect(try fm.subpathsOfDirectory(atPath: driveC.path).count == 3)

        // Only Wine's own: nothing to test, and never the lab's instead.
        try DXVKEngineTestTests.library("d3d11", wines: true).write(to: library)
        request.workFolder = bench.work.appending(path: "second")
        let without = await bench.run(request)
        #expect(without.failureCode == StepCode.engineNotInstalled.rawValue)
        #expect(without.exit == .couldNotStart(L10n.string("canary.dxvk_missing")))
        #expect(without.output.isEmpty)
        #expect(EngineCanary.rungs(output: "", exit: without.exit, errorTail: "", backend: .dxvk).first?.status == .inconclusive)
        #expect(bench.leftInWork.isEmpty)
    }

    // MARK: Variables

    @Test
    func whatTheShellSetForWineIsLeftOutByName() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: "env")
        var request = bench.request()
        request.inheritedEnvironment = [
            "PATH": "/usr/bin:/bin", "HOME": "/planted/home", "TMPDIR": "/planted/tmp",
            "WINEDEBUG": "+planted", "DXVK_HUD": "planted", "WINEARCH": "planted",
            "LANG": "de_DE.UTF-8", "LC_ALL": "de_DE.UTF-8", "SECRET_TOKEN": "planted",
        ]
        request.environment = ["MY_SETTING": "mine", "DYLD_INSERT_LIBRARIES": "refused"]
        let run = await bench.run(request)
        // Not the secret: only what steers Wine is worth a mention.
        #expect(run.droppedVariables == ["DXVK_HUD", "WINEARCH", "WINEDEBUG"])
        #expect(run.refusedVariables == ["DYLD_INSERT_LIBRARIES"])
        let seen = Set(run.output.split(separator: "\n").map(String.init))
        #expect(seen.isSuperset(of: ["HOME=/planted/home", "TMPDIR=/planted/tmp", "LANG=de_DE.UTF-8", "LC_ALL=de_DE.UTF-8", "MY_SETTING=mine", "WINEDEBUG=\(WineEnv.debugDiagnostic)"]))
        #expect(!run.output.contains("=planted") && !run.output.contains("+planted") && !run.output.contains("refused"))
        #expect(try !bench.file("launch.txt").contains("planted"))

        // The app's own tests keep them, as its launches do.
        request.dropsInheritedVariables = false
        request.workFolder = bench.work.appending(path: "second")
        let second = await bench.run(request)
        #expect(second.output.contains("DXVK_HUD=planted") && second.output.contains("SECRET_TOKEN=planted"))
        #expect(second.droppedVariables.isEmpty)
    }

    // MARK: Folders

    @Test
    func aFolderThatIsAlreadyThereIsLeftAlone() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: "echo ran")
        let request = bench.request()
        let precious = request.workFolder.appending(path: "precious")
        try fm.createDirectory(at: precious, withIntermediateDirectories: true)
        let run = await bench.run(request)
        #expect(run.failureCode == StepCode.runCouldNotStart.rawValue)
        #expect(fm.fileExists(atPath: precious.path))
    }

    @Test
    func aRunWhoseFilesCantBeKeptDoesNotStart() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: "echo ran")
        var request = bench.request()
        request.filesFolder = bench.root.appending(path: "not-there")
        let run = await bench.run(request)
        #expect(run.failureCode == StepCode.runCouldNotStart.rawValue)
        #expect(run.output.isEmpty)
        #expect(bench.leftInWork.isEmpty)
    }

    @Test
    func leftoversAreStoppedAndRemoved() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: "echo ran")
        var request = bench.request()
        request.keepsPrefix = true
        #expect(await bench.run(request).exit == .exited(0))
        #expect(bench.leftInWork.count == 1)
        #expect(try bench.stoppedWine(of: request))

        // Killed before anything ran, a link to a folder elsewhere, and a run
        // on an engine that is gone: nothing of it runs any more.
        try fm.createDirectory(at: bench.work.appending(path: "early"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: bench.work.appending(path: "link"), withDestinationURL: request.workFolder)
        let orphan = bench.work.appending(path: "orphan")
        try fm.createDirectory(at: orphan, withIntermediateDirectories: true)
        var bottle = Bottle(name: "B")
        bottle.graphicsBackend = .gptk
        try JSONEncoder().encode(bottle).write(to: orphan.appending(path: "bottle.json"))

        try fm.removeItem(at: bench.serverLog)
        await EngineProbe.stopLeftovers(in: bench.work, on: bench.runtime)
        #expect(try bench.stoppedWine(of: request))
        #expect(try String(contentsOf: bench.serverLog, encoding: .utf8).split(separator: "\n").count == 2)
        #expect(bench.leftInWork == ["link"])
    }

    /// Its programs would go on without the files, and nothing could find them.
    @Test
    func whatCouldntBeStoppedKeepsItsFolder() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: "echo ran")
        let request = bench.request()
        try Data().write(to: bench.serverFails)
        #expect(await bench.run(request).problems.count == 1)
        await EngineProbe.stopLeftovers(in: bench.work, on: bench.runtime)
        #expect(bench.leftInWork == [request.workFolder.lastPathComponent])
        try fm.removeItem(at: bench.serverFails)
        await EngineProbe.stopLeftovers(in: bench.work, on: bench.runtime)
        #expect(bench.leftInWork.isEmpty)
    }

    @Test
    func aHugeLogKeepsItsEnds() throws {
        let file = fm.temporaryDirectory.appending(path: "ends-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: file) }
        try Data("start middle end".utf8).write(to: file)
        #expect(String(decoding: try EngineCanary.ends(of: file, limit: 8), as: UTF8.self) == "start middle end")
        #expect(String(decoding: try EngineCanary.ends(of: file, limit: 5), as: UTF8.self)
                == "start\nfable: 6 bytes left out\ne end")
    }

    // MARK: Games

    @Test
    func aGameRunsInACopyOfItsBottle() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: bench.game("""
            echo "$HOME"; echo "$MINE"; echo saved > "$WINEPREFIX/drive_c/save"; echo saved > "$HOME/Documents/save"
            """))
        let request = try bench.gameRequest()
        let before = try request.source.stateID()

        let run = await EngineProbe.run(request, on: bench.runtime, stop: nil)
        let watch = try #require(run.watch)
        #expect(watch.end == .timeOver)
        #expect(run.exit == .timedOut && run.failureCode == nil && !run.interrupted && run.problems.isEmpty)
        #expect(try bench.file("output.txt") == "\(request.workFolder.path)/home\n1\n")
        #expect(try bench.file("launch.txt").contains("/prefix/drive_c/Games/Game/game.exe -windowed\n"))
        #expect(try bench.file("watch.json").contains("game.exe"))
        // Wine was made ready first, once.
        #expect(try String(contentsOf: bench.root.appending(path: "setup.log"), encoding: .utf8) == "ready\n")
        #expect(try bench.serverLines.suffix(2) == ["-k \(request.workFolder.path)/prefix", "-w \(request.workFolder.path)/prefix"])
        #expect(try request.source.stateID() == before)
        #expect(bench.leftInWork.isEmpty)
    }

    /// Removing the run's folder then removes links, not the bottle.
    @Test
    func aGameCanRunInItsBottleItself() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: bench.game(#"echo "$HOME"; echo saved > "$WINEPREFIX/drive_c/save""#))
        var request = try bench.gameRequest()
        request.runsInBottle = true
        let before = try request.source.stateID()
        let run = await EngineProbe.run(request, on: bench.runtime, stop: nil)
        #expect(run.watch?.end == .timeOver)
        #expect(try bench.file("output.txt") == "\(request.source.home.path)\n")
        #expect(fm.fileExists(atPath: request.source.driveC.appending(path: "save").path))
        #expect(fm.fileExists(atPath: request.source.driveC.appending(path: "Games/Game/game.exe").path))
        #expect(try request.source.stateID() != before)
        #expect(bench.leftInWork.isEmpty)
    }

    /// Gone only once Fable knows how it ended, which it learns a moment later.
    @Test
    func aGameThatEndsIsSeenWithItsCrash() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        // It stays until it was seen.
        try bench.addSikarugir(wine: bench.game(then: """
            while [ ! -e '\(bench.root.path)/seen' ]; do sleep 0.1; done
            echo 'wine: Unhandled page fault' >&2; exit 5
            """))
        var request = try bench.gameRequest(watching: 3600)
        let look = request.look, started = request.started
        let seen = bench.root.appending(path: "seen").path, over = bench.root.appending(path: "over").path
        request.look = { prefix, strangers in
            let fm = FileManager.default
            if fm.fileExists(atPath: over) { return .init() }
            let now = look(prefix, strangers)
            if !now.programs.isEmpty { fm.createFile(atPath: seen, contents: nil) }
            if started.exit != nil { fm.createFile(atPath: over, contents: nil) }
            return now
        }
        let run = await EngineProbe.run(request, on: bench.runtime, stop: nil)
        #expect(run.watch?.end == .programsGone)
        #expect(run.watch?.crash == "wine: Unhandled page fault")
        #expect(run.exit == .exited(5))
        #expect(bench.leftInWork.isEmpty)
    }

    /// What an installer left to start with Windows is there before the game.
    @Test
    func whatRanBeforeTheGameIsLeftOut() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: bench.game())
        var request = try bench.gameRequest()
        let service = #"c:\program files\updater\update.exe"#, setup = bench.root.appending(path: "setup.log").path
        request.programs = { prefix in
            // Starting Wine started it.
            guard FileManager.default.fileExists(atPath: setup) else { return [] }
            return [service, #"c:\games\game\server.exe"#].map { .init(pid: 1, prefix: prefix, path: $0, engine: "wine") }
        }
        let look = request.look, given = bench.root.appending(path: "given")
        request.look = { prefix, strangers in
            try? Data(strangers.joined(separator: "\n").utf8).write(to: given)
            return look(prefix, strangers)
        }
        _ = await EngineProbe.run(request, on: bench.runtime, stop: nil)
        #expect(try String(contentsOf: given, encoding: .utf8) == service)
    }

    /// The stand-in wineserver ends nothing, and says that it did. Ending the
    /// program that Fable started reaches this one as well, so it ignores that.
    /// Wine's own are ended all the same. Another's, such as a script that was
    /// given the bottle, may stay, and then the run doesn't count as stopped.
    @Test(arguments: ["wine-game", "tool"])
    func whatStillRunsIsNeverCalledStopped(name: String) async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        let program = try bench.addProgram(name), note = bench.root.appending(path: "pid")
        try bench.addSikarugir(wine: bench.game("(trap '' TERM; exec '\(program.path)' 600) & echo $! > '\(note.path)'"))
        func pid() throws -> pid_t {
            try #require(pid_t(String(contentsOf: note, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        }

        let request = try bench.gameRequest()
        let run = await EngineProbe.run(request, on: bench.runtime, stop: nil)
        let left = try pid()
        guard name == "tool" else {
            #expect(kill(left, 0) != 0)
            #expect(run.problems.isEmpty && bench.leftInWork.isEmpty)
            try await theFolderGoesWhileItRuns(bench, after: left, pid)
            return
        }
        #expect(kill(left, 0) == 0)
        #expect(run.problems.count == 1)
        #expect(bench.leftInWork == [request.workFolder.lastPathComponent])
        // Without its folder nothing could find it later, so it is ended.
        try fm.removeItem(at: request.workFolder)
        #expect(await EngineProbe.stopWine(in: .init(root: request.workFolder), on: bench.runtime))
        #expect(kill(left, 0) != 0)
    }

    /// Nothing can find the game by its folder then, so it is ended by its name.
    private func theFolderGoesWhileItRuns(_ bench: Bench, after left: pid_t, _ pid: () throws -> pid_t) async throws {
        try fm.removeItem(at: bench.playing)
        var other = try bench.gameRequest()
        let look = other.look, folder = other.workFolder
        other.look = { prefix, strangers in
            let now = look(prefix, strangers)
            if !now.programs.isEmpty { try? FileManager.default.removeItem(at: folder) }
            return now
        }
        _ = await EngineProbe.run(other, on: bench.runtime, stop: nil)
        #expect(try pid() != left)
        #expect(try kill(pid(), 0) != 0)
    }

    /// A run in the bottle itself has a path of its own to it.
    @Test
    func aProgramThatReachesTheBottleByAnotherPathIsSeen() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: bench.game())
        let request = try bench.gameRequest(), link = bench.root.appending(path: "other")
        try fm.createSymbolicLink(at: link, withDestinationURL: request.source.prefix)
        let program = Process()
        program.executableURL = URL(filePath: "/bin/bash")
        program.arguments = ["-c", #"exec -a 'c:\old\old.exe' "$0" 600"#, try bench.addProgram("wine").path]
        program.environment = ["WINEPREFIX": link.path]
        try program.run()
        defer { program.terminate() }
        while program.isRunning, !WineProgram.running().contains(where: { $0.pid == program.processIdentifier }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let run = await EngineProbe.run(request, on: bench.runtime, stop: nil)
        #expect(run.exit == .couldNotStart("old.exe still runs in this bottle."))
        #expect(run.watch == nil)
        #expect(bench.leftInWork.isEmpty)
    }

    @Test
    func stopEndsAWatchedGame() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: bench.game("touch '\(bench.waiting.path)'"))
        let stop = StopSignal(), request = try bench.gameRequest(watching: 3600)
        async let run = EngineProbe.run(request, on: bench.runtime, stop: stop)
        try await bench.stopWhenWaiting(stop)
        let ended = await run
        #expect(ended.interrupted)
        #expect(ended.watch?.end == .interrupted)
        #expect(bench.leftInWork.isEmpty)
    }

    /// An engine that is new to a bottle converts it first, which can hang.
    @Test
    func theTimeForAStartIncludesGettingReady() async throws {
        let bench = try Bench()
        defer { try? fm.removeItem(at: bench.root) }
        try bench.addSikarugir(wine: "exec sleep 600")
        let run = await EngineProbe.run(try bench.gameRequest(startLimit: 0.5), on: bench.runtime, stop: nil)
        #expect(run.failureCode == StepCode.runTimedOut.rawValue)
        #expect(run.watch == nil)
        #expect(bench.leftInWork.isEmpty)
    }
}

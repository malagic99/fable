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
        func addSikarugir11(wine: String) throws -> URL {
            let version = try #require(try VersionCatalog.loadBundled().components[Sikarugir11Manager.engineComponentID]).version
            let engine = components.appending(path: "sikarugir11/\(version)", directoryHint: .isDirectory)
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

        func request(_ backend: GraphicsBackend = .sikarugir, timeout: Double = 60) -> EngineProbeRequest {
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

        /// Wine was told to end, and waited for, in this request's prefix.
        func stoppedWine(of request: EngineProbeRequest) throws -> Bool {
            let prefix = "/\(request.workFolder.lastPathComponent)/prefix"
            let calls = try String(contentsOf: serverLog, encoding: .utf8).split(separator: "\n")
                .filter { $0.hasSuffix(prefix) }.map { $0.prefix(2) }
            return calls.suffix(2) == ["-k", "-w"]
        }

        var leftInWork: [String] { (try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? [] }

        /// Gives `stop` once a stand-in Wine waits.
        func stopWhenWaiting(_ stop: StopSignal) async throws {
            let begun = Date()
            while !FileManager.default.fileExists(atPath: waiting.path), Date().timeIntervalSince(begun) < 30 {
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
        try bench.addSikarugir(wine: "echo before; touch '\(bench.waiting.path)'; exec sleep 60")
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
        try bench.addSikarugir11(wine: #"[ "$1" = reg ] || echo "program ran"; touch '\#(bench.waiting.path)'; exec sleep 60"#)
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
        try bench.addSikarugir11(wine: "echo stuck >&2; exec sleep 60")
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

    @Test(arguments: [GraphicsBackend.sikarugir, .sikarugir11, .dxmt, .gptk])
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
        // on an engine that is gone.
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
        #expect(Set(bench.leftInWork) == ["link", "orphan"])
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
}

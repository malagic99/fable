import Foundation
import Testing
@testable import Fable

/// Without Wine: a stand-in plays the engine.
@MainActor
struct CaseRunnerTests {
    /// A lab with one small engine that isn't one.
    @MainActor
    final class Fixture {
        let lab: Lab
        /// What the stand-in was asked for, in order.
        var requests: [EngineProbeRequest] = []
        var answer = EngineProbeRun(exit: .exited(0), output: Fixture.allPassed)
        var printed = "wine: all quiet"

        static let allPassed = """
            pe=ok bits=64
            dll.d3d12=ok
            dll.dxgi=ok
            dll.d3d11=ok
            d3d12.device=ok
            d3d12.queue=ok
            adapter=ok name=Test GPU
            d3d11.device=ok
            present=ok
            done
            """
        static let presentFailed = allPassed.replacingOccurrences(of: "present=ok", with: "present=failed hr=0x887a0005")

        init(installed: Bool = true) throws {
            let root = FileManager.default.temporaryDirectory
                .appending(path: "FableCase-\(UUID().uuidString)", directoryHint: .isDirectory)
            for name in ["data", "work", "results"] {
                try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
            }
            try CheckFormat.encoder.encode(Lab.Record(createdAt: .now, fableVersion: "dev", engines: [:]))
                .write(to: root.appending(path: Lab.markerName))
            lab = try Lab(existing: root)
            if installed {
                try writeEngine("library")
                try writeWine("gptk/3.0-3/bin/wine")
            }
        }

        deinit { try? FileManager.default.removeItem(at: lab.root) }

        var engine: URL { lab.data.appending(path: "Components/gptk/3.0-3", directoryHint: .isDirectory) }

        func writeEngine(_ text: String, _ path: String = "gptk/3.0-3/lib/a.dylib") throws {
            let file = lab.data.appending(path: "Components/\(path)")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }

        /// Never started: it only has to look like an engine's.
        func writeWine(_ path: String) throws {
            try writeEngine("#!/bin/sh\nexit 1\n", path)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: lab.data.appending(path: "Components/\(path)").path)
        }

        func program(_ text: String = "MZ", name: String = "repro.exe") throws -> URL {
            let file = lab.root.appending(path: name)
            try Data(text.utf8).write(to: file)
            return file
        }

        private func probe(_ request: EngineProbeRequest) -> EngineProbeRun {
            requests.append(request)
            for (name, text) in ["stderr.txt": printed, "output.txt": answer.output, "launch.txt": "fable: launch"] {
                try? Data(text.utf8).write(to: request.filesFolder!.appending(path: name))
            }
            return answer
        }

        func run(
            _ value: CheckCase, program: URL? = nil, allowsDifferentEngine: Bool = false, stop: StopSignal = StopSignal(),
            probe: CaseRunner.Probe? = nil, progress: @Sendable (String) -> Void = { _ in }
        ) async throws -> CheckResult {
            let runtime = EngineRuntime(catalog: try .loadBundled(), components: ComponentManager(
                componentsDirectory: lab.data.appending(path: "Components"), downloadsDirectory: lab.data.appending(path: "Downloads")))
            let runner = CaseRunner(lab: lab, runtime: runtime, probe: probe ?? { request, _, _ in self.probe(request) })
            return try await runner.run(value, program: program, allowsDifferentEngine: allowsDifferentEngine,
                                        keepsPrefix: false, stop: stop, progress: progress)
        }

        func folder(of result: CheckResult) -> URL {
            lab.results.appending(path: result.runID.uuidString, directoryHint: .isDirectory)
        }

        func savedCase(of result: CheckResult) throws -> CheckCase {
            try CaseFile.load(folder(of: result).appending(path: ResultFolder.caseName))
        }

        /// The command itself, which has no stand-in: only for what ends
        /// before an engine is needed.
        func command(_ arguments: String...) async throws -> (code: CommandMode.ExitCode, json: [String: Any], problems: [String]) {
            var mode = CommandMode()
            mode.progress = { _ in }
            let answer = await mode.run(arguments + ["--lab", lab.root.path])
            let json = try #require(try JSONSerialization.jsonObject(with: Data((answer.output ?? "").utf8)) as? [String: Any])
            return (answer.exitCode, json, (json["problems"] as? [[String: Any]] ?? []).compactMap { $0["code"] as? String })
        }
    }

    private func engineTest(_ backend: GraphicsBackend = .gptk) -> CheckCase {
        CheckCase(id: "test", title: "Test", backend: backend, program: .init(kind: .engineTest))
    }

    private func ownProgram(_ program: URL, expecting code: Int32? = nil) throws -> CheckCase {
        CheckCase(id: "repro", title: "Repro", backend: .gptk, program: .init(
            kind: .file, name: program.lastPathComponent, sha256: try ChecksumVerifier.sha256(of: program),
            arguments: ["-test"], expectedExitCode: code))
    }

    // MARK: Verdicts

    @Test
    func aRunLeavesAResultAndTheCaseThatRepeatsIt() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(engineTest())
        #expect(result.status == .passed)
        #expect(result.ending == .exited)
        #expect(result.exitCode == 0)
        #expect(result.check == "engine.test")
        #expect(result.steps.map(\.id) == CanaryRung.ID.allCases.map(\.rawValue))
        #expect(result.environment.engines["gptk"]?.version == "3.0-3")
        #expect(result.environment.engines["gptk"]?.filesID?.count == 64)
        #expect(Set(result.artifacts.map(\.name)) == ["stderr.txt", "output.txt", "launch.txt"])
        #expect(result.matchesObserved == nil)
        #expect(CheckCommands.finding(of: result).exitCode == .fine)

        let value = try fixture.savedCase(of: result)
        #expect(value.observed?.count == result.steps.count)
        #expect(value.engines?["gptk"]?.filesID == result.environment.engines["gptk"]?.filesID)
        #expect(value.program.sha256 != nil)
        #expect(value.timeoutSeconds == EngineCanary.timeoutSeconds)
        #expect(try CaseFile.sha256(value) == result.caseSHA256)
        let saved = try ResultFolder.load(result.runID.uuidString, lab: fixture.lab)
        #expect(saved.steps == result.steps)
        #expect(saved.environment == result.environment)

        let request = try #require(fixture.requests.first)
        #expect(request.arguments == [EngineCanary.resultName])
        #expect(request.pins == ["gptk": "3.0-3"])
        #expect(!request.allowsDownloads)
        #expect(request.dropsInheritedVariables)
        #expect(request.writesResultFile)
        #expect(request.programSHA256 == value.program.sha256)
        #expect(result.environment.notRecorded == ["locale", "rosetta", "shaderCache", "systemLoad"])
        #expect(request.workFolder.path.hasPrefix(fixture.lab.work.path))
    }

    @Test
    func aFailedCheckIsAnAnswerAndNoProblem() async throws {
        let fixture = try Fixture()
        fixture.answer.output = Fixture.presentFailed
        let result = try await fixture.run(engineTest())
        #expect(result.status == .failed)
        #expect(result.steps.last?.status == .failed)
        #expect(result.counts == ["passed": 5, "failed": 1, "skipped": 0, "unsupported": 0, "inconclusive": 0])
        let finding = CheckCommands.finding(of: result)
        #expect(finding.exitCode == .problemFound)
        #expect(finding.problems.isEmpty)
    }

    @Test
    func aHangIsAFailureOnlyWhereItProvesOne() async throws {
        let fixture = try Fixture()
        func hung(_ output: String) async throws -> CheckResult {
            fixture.answer = EngineProbeRun(exit: .timedOut, output: output)
            return try await fixture.run(engineTest())
        }
        #expect(try await hung("").status == .inconclusive)
        #expect(try await hung("pe=ok").status == .failed)
        let late = try await hung(Fixture.allPassed)
        #expect(late.status == .inconclusive)
        #expect(late.ending == .timedOut)
        #expect(late.steps.last?.id == CaseRunner.programEnded)
        #expect(late.steps.last?.code == StepCode.runTimedOut.rawValue)
        #expect(CheckCommands.finding(of: late).problems.map(\.code) == ["run.timedOut"])
    }

    @Test
    func aProgramThatCrashesAfterItsLastStepHasntPassed() async throws {
        let fixture = try Fixture()
        fixture.answer.output = Fixture.allPassed.replacingOccurrences(of: "done", with: "crash=0xc0000005 stage=end")
        let result = try await fixture.run(engineTest())
        #expect(result.status == .inconclusive)
        #expect(result.steps.last?.code == StepCode.runCrashed.rawValue)
    }

    /// Wine can die while it cleans up after the program's own last line.
    @Test
    func aSignalAfterTheLastStepHasntPassedEither() async throws {
        let fixture = try Fixture()
        fixture.answer = EngineProbeRun(exit: .signalled(6), output: Fixture.allPassed)
        let result = try await fixture.run(engineTest())
        #expect(result.status == .inconclusive)
        #expect(result.steps.last?.id == CaseRunner.programEnded)
        #expect(result.steps.last?.code == StepCode.runCrashed.rawValue)
        #expect(result.steps.last?.detail?.contains("Wine was ended by signal 6") == true)
        #expect(result.exitCode == nil)
        #expect(CheckCommands.finding(of: result).exitCode == .notJudged)
        // A step that failed before still is the answer.
        fixture.answer.output = Fixture.presentFailed
        let failed = try await fixture.run(engineTest())
        #expect(failed.status == .failed)
        #expect(failed.steps.last?.id == "present")
    }

    @Test
    func aStoppedRunFailsNothing() async throws {
        let fixture = try Fixture()
        // Ctrl-C reaches Wine as well, so it may look like a normal end.
        for exit in [EngineCanary.Exit.timedOut, .exited(130), .couldNotStart("")] {
            fixture.answer = EngineProbeRun(exit: exit, interrupted: true, output: "pe=ok\ndll.d3d12=ok")
            var value = engineTest()
            value.observed = [.init(id: "windowsProgram", status: .passed)]
            let result = try await fixture.run(value)
            #expect(result.status == .inconclusive)
            #expect(result.ending == .interrupted)
            #expect(result.exitCode == nil)
            #expect(result.steps.map(\.status) == [.passed, .inconclusive, .skipped, .skipped, .skipped, .skipped])
            #expect(result.steps[1].code == StepCode.runInterrupted.rawValue)
            #expect(result.matchesObserved == nil)
            // What was seen before still stands.
            #expect(try fixture.savedCase(of: result).observed == value.observed)
            let finding = CheckCommands.finding(of: result)
            #expect(finding.exitCode == .notJudged)
            #expect(finding.problems.map(\.code) == ["run.interrupted"])
        }
    }

    @Test
    func aRunStoppedBeforeItBeganStartsNothing() async throws {
        let fixture = try Fixture()
        let stop = StopSignal()
        stop.stop()
        let result = try await fixture.run(engineTest(), stop: stop)
        #expect(result.ending == .interrupted)
        #expect(result.steps.first?.code == StepCode.runInterrupted.rawValue)
        #expect(fixture.requests.isEmpty)
        #expect(try ResultFolder.load(result.runID.uuidString, lab: fixture.lab).status == .inconclusive)
    }

    @Test
    func anUntestableBackendIsUnsupported() async throws {
        let fixture = try Fixture(installed: false)
        let answer = try await fixture.command("engine", "test", "crossover")
        #expect(answer.code == .notJudged)
        #expect(answer.problems == ["backend.unsupported"])
        let data = try #require(answer.json["data"] as? [String: Any])
        #expect(data["status"] as? String == "unsupported")
        #expect(ResultFolder.list(fixture.lab).results.map(\.status) == [.unsupported])

        // They have no Direct3D 12 to time.
        for backend in [GraphicsBackend.dxmt, .dxvk] {
            let value = CheckCase(id: "a", title: "", backend: backend, program: .init(kind: .benchmark))
            #expect(try await fixture.run(value).status == .unsupported)
        }
        #expect(fixture.requests.isEmpty)
    }

    /// DXVK's libraries belong to what was tested as much as Wine does.
    @Test
    func aDXVKRunNamesItsLibrariesAndLeavesOutDirectX12() async throws {
        let fixture = try Fixture()
        try fixture.writeWine("wine/11/bin/wine")
        let without = try await fixture.run(engineTest(.dxvk))
        #expect(without.status == .skipped)
        #expect(without.steps.first?.code == StepCode.engineNotInstalled.rawValue)
        #expect(without.steps.first?.detail == "Not in this lab: dxvk")

        try fixture.writeEngine("DXVK", "dxvk/3.0/x64/d3d11.dll")
        fixture.answer.dxvk = .init(#"""
            0024:trace:loaddll:build_module Loaded L"C:\\windows\\system32\\dxgi.dll" at 1: native
            0024:trace:loaddll:build_module Loaded L"C:\\windows\\system32\\d3d11.dll" at 2: native
            info:  DXVK: v3.0
            """#)
        let result = try await fixture.run(engineTest(.dxvk))
        #expect(result.status == .passed)
        #expect(result.counts["passed"] == 5 && result.counts["unsupported"] == 1)
        let step = try #require(result.steps.first { $0.id == "direct3D12" })
        #expect(step.status == .unsupported && !step.required)
        #expect(result.environment.engines["dxvk"]?.version == "3.0")
        #expect(result.environment.engines["dxvk"]?.filesID?.count == 64)
        let request = try #require(fixture.requests.last)
        #expect(request.arguments == [EngineCanary.resultName, "no-d3d12"])
        #expect(request.pins == ["wine": "11", "dxvk": "3.0"])

        // Another file is another DXVK.
        let value = try fixture.savedCase(of: result)
        #expect(try await fixture.run(value).matchesObserved == true)
        try fixture.writeEngine("changed", "dxvk/3.0/x64/d3d11.dll")
        #expect(try await fixture.run(value).steps.first?.code == StepCode.engineDiffers.rawValue)

        // A hang after the last step isn't hidden by the one that isn't covered.
        fixture.answer.exit = .timedOut
        #expect(try await fixture.run(engineTest(.dxvk)).steps.last?.id == CaseRunner.programEnded)

        // Wine's own Direct3D would have passed.
        fixture.answer.exit = .exited(0)
        fixture.answer.dxvk = .init("")
        #expect(try await fixture.run(engineTest(.dxvk)).status == .inconclusive)
    }

    @Test
    func aMissingEngineIsSkipped() async throws {
        let fixture = try Fixture(installed: false)
        let answer = try await fixture.command("engine", "test", "gptk")
        #expect(answer.code == .notJudged)
        #expect(answer.problems == ["engine.notInstalled"])
        #expect((answer.json["data"] as? [String: Any])?["status"] as? String == "skipped")
    }

    @Test
    func whateverStopsTheProbeStillLeavesAResult() async throws {
        let fixture = try Fixture()
        // Rosetta is gone, and nothing was written.
        let result = try await fixture.run(engineTest(), probe: { _, _, _ in
            EngineProbeRun(exit: .couldNotStart("No Rosetta."), failureCode: StepCode.rosettaMissing.rawValue)
        })
        #expect(result.status == .inconclusive)
        #expect(result.ending == .couldNotStart)
        #expect(result.steps.first?.code == StepCode.rosettaMissing.rawValue)
        #expect(result.steps.first?.detail == "No Rosetta.")
        #expect(result.artifacts.isEmpty)
        #expect(Set(result.environment.notRecorded).isSuperset(of: ["stderr.txt", "output.txt", "launch.txt"]))
        #expect(try ResultFolder.load(result.runID.uuidString, lab: fixture.lab).status == .inconclusive)

        // An engine file that can't be read.
        let file = fixture.engine.appending(path: "lib/a.dylib").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file) }
        let unread = try await fixture.run(engineTest())
        #expect(unread.status == .passed)
        #expect(unread.environment.engines["gptk"] == .init(version: "3.0-3"))
        #expect(unread.environment.notRecorded.contains("engines.gptk.filesID"))
        // Then it can't be told to be the one in a case, either.
        var value = engineTest()
        value.engines = ["gptk": .init(version: "3.0-3", filesID: String(repeating: "a", count: 64))]
        let refused = try await fixture.run(value)
        #expect(refused.status == .inconclusive)
        #expect(refused.steps.first?.code == StepCode.runCouldNotStart.rawValue)
        #expect(fixture.requests.count == 1)
    }

    @Test
    func aResultThatCantBeSavedIsSaid() async throws {
        let fixture = try Fixture()
        await #expect(throws: CommandMode.Problem.self) {
            _ = try await fixture.run(self.engineTest(), probe: { request, _, _ in
                try? FileManager.default.removeItem(at: request.filesFolder!)
                return EngineProbeRun(exit: .exited(0), output: Fixture.allPassed)
            })
        }
    }

    @Test
    func aLabRunsOneCaseAtATime() async throws {
        let fixture = try Fixture()
        var refusal: (any Error)?
        try await fixture.lab.exclusively {
            do { _ = try await fixture.run(engineTest()) } catch { refusal = error }
        }
        #expect(refusal as? LabError == .busy)
        #expect(ResultFolder.list(fixture.lab).results.isEmpty)
    }

    // MARK: Repeating

    @Test
    func aRunsOwnCaseRepeatsIt() async throws {
        let fixture = try Fixture()
        fixture.answer.output = Fixture.presentFailed
        let first = try await fixture.run(engineTest())
        let value = try fixture.savedCase(of: first)
        let second = try await fixture.run(value)
        #expect(second.matchesObserved == true)
        #expect(second.caseSHA256 == first.caseSHA256)
        #expect(fixture.requests.first?.arguments == fixture.requests.last?.arguments)

        fixture.answer.output = Fixture.allPassed
        #expect(try await fixture.run(value).matchesObserved == false)
        // The same steps, but then it hung.
        let passed = try fixture.savedCase(of: try await fixture.run(engineTest()))
        fixture.answer.exit = .timedOut
        #expect(try await fixture.run(passed).matchesObserved == false)
        // Nothing ran to compare with.
        fixture.answer = EngineProbeRun(exit: .couldNotStart("full disk"))
        #expect(try await fixture.run(value).matchesObserved == nil)
    }

    @Test
    func aChangedEngineStopsTheRunUnlessAllowed() async throws {
        let fixture = try Fixture()
        let first = try await fixture.run(engineTest())
        let value = try fixture.savedCase(of: first)
        try fixture.writeEngine("patched")

        let refused = try await fixture.run(value)
        #expect(refused.status == .inconclusive)
        #expect(refused.steps.first?.code == StepCode.engineDiffers.rawValue)
        #expect(refused.matchesObserved == nil)
        #expect(fixture.requests.count == 1)
        #expect(try fixture.savedCase(of: refused) == value)
        #expect(CheckCommands.finding(of: refused).problems.map(\.code) == ["engine.differs"])

        let allowed = try await fixture.run(value, allowsDifferentEngine: true)
        #expect(allowed.status == .passed)
        #expect(allowed.matchesObserved == nil)
        #expect(allowed.environment.engines["gptk"]?.filesID != first.environment.engines["gptk"]?.filesID)
        #expect(try fixture.savedCase(of: allowed).engines?["gptk"]?.filesID == allowed.environment.engines["gptk"]?.filesID)

        // Another version than the one installed.
        var other = value
        other.engines = ["gptk": .init(version: "2")]
        #expect(try await fixture.run(other).steps.first?.code == StepCode.engineDiffers.rawValue)
    }

    @Test
    func theRendererTemplateIsKnownByItsVersionOnly() async throws {
        let fixture = try Fixture()
        try fixture.writeWine("sikarugir11/11.0_1/wswine.bundle/bin/wine")
        try fixture.writeEngine("1.0.31", "sikarugir11/11.0_1/\(Sikarugir11Manager.assembledMarker)")
        let result = try await fixture.run(engineTest(.sikarugir11))
        #expect(result.environment.engines["sikarugir11"]?.filesID != nil)
        #expect(result.environment.engines["sikarugir-template"] == .init(version: "1.0.31"))
        #expect(fixture.requests.first?.pins == ["sikarugir11": "11.0_1"])
        #expect(try await fixture.run(fixture.savedCase(of: result)).matchesObserved == true)
    }

    /// DXMT runs on a copy of Sikarugir 11 in its own folder.
    @Test
    func anEditThatDXMTNeverLoadsIsNotAChange() async throws {
        let fixture = try Fixture()
        try fixture.writeWine("sikarugir11/11.0_1/wswine.bundle/bin/wine")
        try fixture.writeEngine("1.0.31", "sikarugir11/11.0_1/\(Sikarugir11Manager.assembledMarker)")
        for file in ["system32/d3d11.dll", "x86_64-unix/winemetal.so"] { try fixture.writeEngine("DXMT", "dxmt/2/\(file)") }
        let copy = "dxmt/2/engine/sikarugir11-11.0_1"
        // Until its copy is there, nothing can run, and both are named.
        let missing = try await fixture.run(engineTest(.dxmt))
        #expect(missing.steps.first?.detail == "Not in this lab: dxmt, sikarugir11")
        try fixture.writeWine("\(copy)/wswine.bundle/bin/wine")
        try fixture.writeEngine("", "\(copy)/\(DXMTManager.engineMarker)")

        let first = try await fixture.run(engineTest(.dxmt))
        #expect(first.environment.engines["sikarugir11"] == .init(version: "11.0_1"))
        #expect(first.environment.engines["dxmt"]?.filesID != nil)
        #expect(fixture.requests.first?.pins["sikarugir11"] == "11.0_1")
        let value = try fixture.savedCase(of: first)

        try fixture.writeEngine("edited", "sikarugir11/11.0_1/wswine.bundle/lib/a.dylib")
        let unused = try await fixture.run(value)
        #expect(unused.environment.engines == first.environment.engines)
        #expect(fixture.requests.count == 2)
        try fixture.writeEngine("edited", "\(copy)/wswine.bundle/lib/a.dylib")
        #expect(try await fixture.run(value).steps.first?.code == StepCode.engineDiffers.rawValue)
    }

    /// No run could compare them, so a case can't ask for them.
    @Test(arguments: [
        (GraphicsBackend.dxmt, "sikarugir11"), (.dxmt, "sikarugir-template"), (.sikarugir11, "sikarugir-template"),
    ])
    func theFilesOfAPartKnownByVersionCantBeAskedFor(backend: GraphicsBackend, part: String) throws {
        var value = engineTest(backend)
        value.engines = [part: .init(version: "1")]
        try CaseFile.validate(value)
        value.engines = [part: .init(version: "1", filesID: String(repeating: "a", count: 64))]
        do {
            try CaseFile.validate(value)
            Issue.record("accepted")
        } catch let problem as CommandMode.Problem {
            #expect(problem.code == "case.invalid")
            #expect(problem.subject == "engines.\(part).filesID")
        }
    }

    // MARK: Programs of one's own

    @Test
    func aProgramIsJudgedByItsExitCode() async throws {
        let fixture = try Fixture()
        let program = try fixture.program()
        fixture.answer = EngineProbeRun(exit: .exited(7))
        let failed = try await fixture.run(ownProgram(program), program: program)
        #expect(failed.check == "program")
        #expect(failed.steps.map(\.id) == ["programStarted", "programEnded", "exitCode"])
        #expect(failed.steps.last?.code == StepCode.programExitCode.rawValue)
        #expect(failed.status == .failed)
        #expect(failed.repeatCommand.contains("--program"))
        #expect(fixture.requests.first?.arguments == ["-test"])
        #expect(fixture.requests.first?.programName == "repro.exe")
        #expect(try await fixture.run(ownProgram(program, expecting: 7), program: program).status == .passed)

        fixture.answer.exit = .timedOut
        let hung = try await fixture.run(ownProgram(program), program: program)
        #expect(hung.status == .failed)
        #expect(hung.steps.map(\.status) == [.inconclusive, .failed, .skipped])
        fixture.answer.interrupted = true
        #expect(try await fixture.run(ownProgram(program), program: program).steps.map(\.status) == [.inconclusive, .skipped, .skipped])
    }

    @Test
    func aProgramThatNeverRanHasntFailed() async throws {
        let fixture = try Fixture()
        let program = try fixture.program()
        var value = try ownProgram(program)
        value.observed = [.init(id: "programStarted", status: .passed)]
        // The engine wasn't ready in time.
        fixture.answer = EngineProbeRun(exit: .timedOut, failureCode: StepCode.runTimedOut.rawValue)
        let result = try await fixture.run(value, program: program)
        #expect(result.status == .inconclusive)
        #expect(result.steps.map(\.status) == [.inconclusive, .skipped, .skipped])
        #expect(result.steps.first?.code == StepCode.runTimedOut.rawValue)
        #expect(result.matchesObserved == nil)
        #expect(try fixture.savedCase(of: result).observed == value.observed)
        #expect(CheckCommands.finding(of: result).problems.map(\.code) == ["run.timedOut"])
        #expect(try await fixture.run(engineTest()).steps.map(\.status) == [.inconclusive] + Array(repeating: .skipped, count: 5))
    }

    @Test
    func aSignalIsNeverTheExitCodeThatWasExpected() async throws {
        let fixture = try Fixture()
        let program = try fixture.program()
        fixture.answer = EngineProbeRun(exit: .signalled(6))
        let result = try await fixture.run(ownProgram(program, expecting: 6), program: program)
        #expect(result.status == .failed)
        #expect(result.steps.map(\.status) == [.inconclusive, .failed, .skipped])
        #expect(result.steps[1].code == StepCode.runCrashed.rawValue)
        #expect(result.steps[1].detail == "Wine was ended by signal 6.")
        #expect(result.exitCode == nil)
        #expect(fixture.requests.first?.writesResultFile == false)
        // Fable's own say themselves how far they came.
        #expect(try await fixture.run(engineTest()).steps.first?.code == StepCode.runEndedEarly.rawValue)
    }

    @Test
    func anUnexpectedErrorIsNoVerdict() async throws {
        let finding = try await CheckCommands.judging { throw CocoaError(.fileWriteOutOfSpace) }
        #expect(finding.exitCode == .notJudged)
        #expect(finding.problems.map(\.code) == ["internal.unexpected"])
        // These have exit codes of their own.
        await #expect(throws: LabError.busy) { _ = try await CheckCommands.judging { throw LabError.busy } }
        await #expect(throws: CommandMode.UsageError.self) {
            _ = try await CheckCommands.judging { throw CommandMode.UsageError(message: "") }
        }
    }

    @Test
    func anotherProgramThanTheCasesIsRefused() async throws {
        let fixture = try Fixture()
        let program = try fixture.program()
        let value = try ownProgram(program)
        _ = try fixture.program("changed")
        #expect(try await refusal { _ = try await fixture.run(value, program: program) } == "program.differs")
        #expect(try await refusal {
            _ = try await fixture.run(value, program: program.deletingLastPathComponent().appending(path: "gone.exe"))
        } == "program.unreadable")
        var bundled = engineTest()
        bundled.program.sha256 = String(repeating: "0", count: 64)
        #expect(try await refusal { _ = try await fixture.run(bundled) } == "program.differs")
        // Neither without its program nor with one it has no use for.
        await #expect(throws: CommandMode.UsageError.self) { _ = try await fixture.run(value) }
        await #expect(throws: CommandMode.UsageError.self) { _ = try await fixture.run(self.engineTest(), program: program) }
        #expect(fixture.requests.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.lab.results.path).isEmpty)
    }

    private func refusal(_ work: @MainActor () async throws -> Void) async throws -> String? {
        do { try await work() } catch let problem as CommandMode.Problem { return problem.code }
        return nil
    }

    // MARK: Benchmark

    @Test
    func aBenchmarkGivesItsMedians() async throws {
        let fixture = try Fixture()
        let setup = ["scene=ok draws=1", "libraries=ok", "device=ok", "window=ok", "swapchain=ok", "shaders=ok", "pipeline=ok", "present=ok"]
        let phases = ["draws", "shade"].map { "phase.\($0)=ok frames=407 wall_ms=3003 avg_ms=7.368 median_ms=7.000 p99_ms=10.248" }
        let value = CheckCase(id: "a", title: "", backend: .gptk, program: .init(kind: .benchmark))
        fixture.answer.output = (setup + phases + ["done"]).joined(separator: "\n")
        let result = try await fixture.run(value)
        #expect(result.check == "engine.benchmark")
        #expect(result.status == .passed)
        #expect(result.measurements == [.init(id: "draws", value: 7, unit: "ms"), .init(id: "shade", value: 7, unit: "ms")])
        fixture.answer.exit = .signalled(11)
        #expect(try await fixture.run(value).steps.last?.code == StepCode.runCrashed.rawValue)
        fixture.answer.exit = .exited(0)
        #expect(result.steps.map(\.id) == value.stepIDs)
        #expect(fixture.requests.first?.timeout == EngineBenchmark.timeoutSeconds)

        fixture.answer.output = (setup.prefix(2) + ["device=failed hr=0x887a0004", "done"]).joined(separator: "\n")
        let failed = try await fixture.run(value)
        #expect(failed.status == .failed)
        #expect(failed.steps.prefix(3).map(\.status) == [.passed, .failed, .skipped])

        fixture.answer = EngineProbeRun(exit: .timedOut)
        #expect(try await fixture.run(value).status == .inconclusive)
    }

    // MARK: Private values

    @Test
    func nothingPrivateIsInAResult() async throws {
        let fixture = try Fixture()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        fixture.printed = "err:module:import_dll Library MSVCP140.dll not found"
        fixture.answer = EngineProbeRun(
            exit: .exited(1), output: "pe=ok", errorTail: "err: \(home)/secret-place is gone",
            droppedVariables: ["WINEDEBUG", "DXVK_HUD"])
        var value = engineTest()
        value.environment = ["WINEDEBUG": "+loaddll", "GAME_DIR": "\(home)/games"]
        let result = try await fixture.run(value)
        #expect(result.environment.droppedVariables == ["DXVK_HUD", "WINEDEBUG"])
        #expect(result.environment.variables == value.environment)
        #expect(result.findings.contains("doctor-vcredist"))
        let text = try String(contentsOf: fixture.folder(of: result).appending(path: ResultFolder.resultName), encoding: .utf8)
        #expect(!text.contains("\(home)/"))
        #expect(text.contains("~/secret-place"))
        #expect(text.contains("~/games"))
        // The case has to repeat the same run.
        #expect(try fixture.savedCase(of: result).environment == value.environment)
    }

    @Test
    func progressIsOneLineOfJSONPerStage() async throws {
        let lines = Lines()
        let fixture = try Fixture()
        let result = try await fixture.run(engineTest(), progress: { lines.add($0) })
        let stages = try lines.all.map { try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String]) }
        #expect(stages.map { $0["stage"] } == ["started", "cleaning", "checkingEngine", "running", "finished"])
        #expect(stages.first?["runID"] == result.runID.uuidString)
        #expect(stages.first?["folder"]?.hasSuffix("\(result.runID.uuidString)/") == true
            || stages.first?["folder"]?.hasSuffix(result.runID.uuidString) == true)
        #expect(stages.last?["status"] == "passed")
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        var all: [String] { lock.withLock { lines } }
        func add(_ line: String) { lock.withLock { lines.append(line) } }
    }

    @Test
    func theSourceIsKnownFromTheBuildOrFromWhoBuiltIt() {
        func source(_ variable: String?) -> [String?] {
            let source = CaseRunner.source(packaged: nil, variable: variable)
            return [source.commit, source.dirty.map { "\($0)" }]
        }
        #expect(source("a153e3694149437bebbe71bf16e4e8e58577ce7b") == ["a153e3694149437bebbe71bf16e4e8e58577ce7b", "false"])
        #expect(source("a153e36+") == ["a153e36", "true"])
        for text in [nil, "", "+", "main", "/Users/someone"] { #expect(source(text) == [nil, nil]) }
        let packaged = BuildInfo(version: "1", build: "1", commit: "1234567", dirty: false, builtAt: nil)
        #expect(CaseRunner.source(packaged: packaged, variable: "a153e36+").commit == "1234567")
    }
}

/// Reading case files, and the commands around them.
@MainActor
struct CaseFileTests {
    private typealias Fixture = CaseRunnerTests.Fixture

    private nonisolated static let good = """
        {"format": "fable.case", "schemaVersion": 1, "id": "mine", "title": "Mine", "backend": "gptk",
         "engines": {"gptk": {"version": "3.0-3"}},
         "program": {"kind": "file", "name": "repro.exe", "sha256": "\(String(repeating: "a", count: 64))"},
         "environment": {"WINEDEBUG": "+loaddll"}, "timeoutSeconds": 60}
        """

    private nonisolated static let mistakes: [(String, String, String)] = [
        ("fable.case", "fable.result", "format"),
        (#""schemaVersion": 1"#, #""schemaVersion": 2"#, "schemaVersion"),
        (#""id": "mine""#, #""id": "../mine""#, "id"),
        (#""id": "mine", "#, "", "id"),
        (#""title": "Mine""#, #""title": "Mine", "url": "https://example.com""#, "url"),
        (#""kind": "file""#, #""kind": "file", "path": "x""#, "program.path"),
        (#""version": "3.0-3""#, #""version": "3.0-3", "path": "x""#, "engines.gptk.path"),
        (#""version": "3.0-3""#, #""version": "../../..""#, "engines.gptk.version"),
        (#""version": "3.0-3""#, #""version": "3", "filesID": "abc""#, "engines.gptk.filesID"),
        (#""gptk": {"#, #""wine": {"#, "engines.wine"),
        (#""backend": "gptk""#, #""backend": "metal""#, "backend"),
        ("repro.exe", "../repro.exe", "program.name"), ("repro.exe", #"C:\\repro.exe"#, "program.name"),
        ("repro.exe", "..", "program.name"), (#""name": "repro.exe", "#, "", "program.name"),
        (String(repeating: "a", count: 64), "abc", "program.sha256"),
        (#""kind": "file""#, #""kind": "file", "expectedExitCode": 256"#, "program.expectedExitCode"),
        (#""kind": "file""#, #""kind": "engineTest""#, "program"),
        ("WINEDEBUG", "DYLD_INSERT_LIBRARIES", "environment.DYLD_INSERT_LIBRARIES"),
        ("WINEDEBUG", "WINEPREFIX", "environment.WINEPREFIX"),
        ("60}", "0}", "timeoutSeconds"), ("60}", "1e9}", "timeoutSeconds"), ("60}", #""60"}"#, "timeoutSeconds"),
    ]

    @Test(arguments: mistakes)
    func aMistakeIsNamed(text: String, instead: String, field: String) throws {
        #expect(Self.good.contains(text))
        #expect(try CaseFile.read(Data(Self.good.utf8)).id == "mine")
        do {
            _ = try CaseFile.read(Data(Self.good.replacingOccurrences(of: text, with: instead).utf8))
            Issue.record("accepted")
        } catch let problem as CommandMode.Problem {
            #expect(problem.code == "case.invalid")
            #expect(problem.subject == field)
        }
    }

    @Test
    func aBadCaseIsRefusedBeforeAnythingRuns() async throws {
        let fixture = try Fixture()
        let file = fixture.lab.root.appending(path: "bad.json")
        try Data(Self.good.replacingOccurrences(of: "WINEDEBUG", with: "VK_ICD_FILENAMES").utf8).write(to: file)
        let answer = try await fixture.command("case", "run", file.path)
        #expect(answer.code == .notJudged)
        #expect(answer.problems == ["case.invalid"])
        #expect(answer.json["data"] == nil)
        #expect(try await fixture.command("case", "check", file.path).code == .problemFound)
        let missing = try await fixture.command("case", "check", "\(file.path).none")
        #expect(missing.problems == ["case.unreadable"])
        #expect((missing.json["problems"] as? [[String: Any]])?.first?["subject"] as? String == "\(file.path).none")
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.lab.results.path).isEmpty)
        #expect(try await fixture.command("engine", "test", "gptk", "--timeout", "nan").code == .badUsage)
    }

    @Test
    func theHashLeavesOutWhatDoesntDecideTheRun() throws {
        var value = try CaseFile.read(Data(Self.good.utf8))
        let hash = try CaseFile.sha256(value)
        value.title = "Other"
        value.observed = [.init(id: "a", status: .passed)]
        #expect(try CaseFile.sha256(value) == hash)
        value.timeoutSeconds = 61
        #expect(try CaseFile.sha256(value) != hash)
    }

    @Test
    func theCasesInTheRepositoryCanRun() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "cases")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }
        let program = try ChecksumVerifier.sha256(of: try #require(EngineCanary.program))
        for name in names {
            let value = try CaseFile.load(folder.appending(path: name))
            #expect("\(value.id).json" == name)
            #expect(value.isSupported)
            #expect(value.program.sha256 == program)
            // They mean the engine that is installed, on any Mac.
            #expect(value.engines == nil)
            #expect(value.observed == nil)
        }
        #expect(names.count == GraphicsBackend.allCases.count { EngineCanary.supports($0) })
        #expect(GraphicsBackend.dxmt.testedComponentIDs == [DXMTManager.componentID])
    }

    @Test
    func aCaseForAProgramIsWrittenInsideTheLabOnly() async throws {
        let fixture = try Fixture()
        let program = try fixture.program()
        let out = fixture.lab.root.appending(path: "mine.json")
        func new(_ file: String) async throws -> (code: CommandMode.ExitCode, json: [String: Any], problems: [String]) {
            try await fixture.command("case", "new", "gptk", "--program", program.path, "--out", file)
        }
        #expect(try await new(out.path).code == .fine)
        let value = try CaseFile.load(out)
        #expect(value.program == .init(
            kind: .file, name: "repro.exe", sha256: try ChecksumVerifier.sha256(of: program), expectedExitCode: 0))
        let checked = try await fixture.command("case", "check", out.path)
        #expect(checked.code == .fine)
        // A run fills in the engine, so its hash is another one.
        #expect((checked.json["data"] as? [String: Any])?.keys.contains("caseSHA256") == false)
        // Never over something that is there.
        #expect(try await new(out.path).problems == ["case.notWritten"])
        #expect(try await new(fixture.lab.root.appending(path: Lab.markerName).path).problems == ["case.notWritten"])

        let outside = FileManager.default.temporaryDirectory.appending(path: "FableCase-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let link = fixture.lab.root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        for path in [outside.path, link.path, fixture.lab.root.path + "/../\(outside.lastPathComponent)"] {
            #expect(try await new("\(path)/a.json").code == .badUsage)
        }
        // Nor in the lab's own folders, whatever the way there.
        let work = fixture.lab.root.appending(path: "to work")
        try FileManager.default.createSymbolicLink(at: work, withDestinationURL: fixture.lab.work)
        for path in ["data", "work", "results", "records", "WORK", "to work", "data/../work"] {
            #expect(try await new("\(fixture.lab.root.path)/\(path)/a.json").code == .badUsage, "\(path)")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.lab.work.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    // MARK: Results

    @Test
    func resultsAreListedShownAndCompared() async throws {
        let fixture = try Fixture()
        let value = CheckCase(id: "a", title: "", backend: .gptk, program: .init(kind: .engineTest))
        let passed = try await fixture.run(value)
        fixture.answer.output = CaseRunnerTests.Fixture.presentFailed
        let failed = try await fixture.run(value)
        let killed = UUID().uuidString
        try FileManager.default.createDirectory(at: fixture.lab.results.appending(path: killed), withIntermediateDirectories: true)

        let list = try await fixture.command("results", "list")
        #expect(list.problems == ["result.unreadable"])
        let rows = try #require(list.json["data"] as? [[String: Any]])
        #expect(Set(rows.compactMap { $0["runID"] as? String }) == [passed.runID.uuidString, failed.runID.uuidString])
        #expect(Set(rows.compactMap { $0["firstFailedStep"] as? String }) == ["present"])

        let shown = try await fixture.command("results", "show", failed.runID.uuidString.lowercased())
        // Showing a failed check isn't a failure.
        #expect(shown.code == .fine)
        let data = try #require(shown.json["data"] as? [String: Any])
        #expect(data["status"] as? String == "failed")
        #expect((data["folder"] as? String)?.contains(failed.runID.uuidString) == true)
        #expect(try await fixture.command("results", "show", UUID().uuidString).problems == ["result.notFound"])

        let path = fixture.folder(of: failed).appending(path: ResultFolder.resultName).path
        #expect(try await fixture.command("results", "compare", passed.runID.uuidString, path).code == .problemFound)
        #expect(try await fixture.command("results", "compare", path, path).code == .fine)
        let none = try await fixture.command("results", "compare", path, UUID().uuidString)
        #expect(none.code == .notJudged)
        #expect(none.problems == ["result.notFound"])
    }

    @Test
    func aRunIDCantLeadOutOfTheResults() async throws {
        let fixture = try Fixture()
        // A result that lies elsewhere in the lab.
        let result = try await fixture.run(CheckCase(id: "a", title: "", backend: .gptk, program: .init(kind: .engineTest)))
        try FileManager.default.copyItem(at: fixture.folder(of: result), to: fixture.lab.root.appending(path: "elsewhere"))
        for id in ["../elsewhere", "\(result.runID.uuidString)/../../elsewhere", ".", "..", "/", fixture.folder(of: result).path] {
            let answer = try await fixture.command("results", "show", id)
            #expect(answer.code == .badUsage, "\(id)")
        }
        #expect(throws: CommandMode.UsageError.self) { try ResultFolder.file(result.runID.uuidString, lab: nil) }
    }

    @Test
    func aCaseThatWasChangedIsntTheOneOfItsResult() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(CheckCase(id: "a", title: "", backend: .gptk, program: .init(kind: .engineTest)))
        let file = fixture.folder(of: result).appending(path: ResultFolder.resultName)
        #expect(ResultFolder.loadCase(of: result, at: file) != nil)
        var value = try fixture.savedCase(of: result)
        value.timeoutSeconds = 5
        try CheckFormat.encoder.encode(value).write(to: fixture.folder(of: result).appending(path: ResultFolder.caseName))
        #expect(ResultFolder.loadCase(of: result, at: file) == nil)
    }
}

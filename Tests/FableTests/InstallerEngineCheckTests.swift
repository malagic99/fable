import Foundation
import Testing
@testable import Fable

@Suite("Installer engine 32-bit check")
struct InstallerEngineCheckTests {
    /// What the 32-bit canary wrote on the installer engine (CrossOver 24
    /// engine 24.0.7_7), 2026-12-19.
    private let passingOutput = """
        fable-canary 1
        pe=ok bits=32
        seh=ok
        seh.callback=ok
        done
        """

    @Test
    func passingRun() {
        let rungs = InstallerEngineCheck.rungs(output: passingOutput, exit: .exited(0), errorTail: "")
        #expect(rungs.map(\.id) == InstallerEngineCheck.RungID.allCases)
        #expect(rungs.allSatisfy { $0.status == .passed })
    }

    /// The 64-bit build answering proves nothing about 32-bit programs.
    @Test
    func sixtyFourBitAnswerFails() {
        let output = "fable-canary 1\npe=ok bits=64\nseh=skipped\nseh.callback=skipped\ndone\n"
        let rungs = InstallerEngineCheck.rungs(output: output, exit: .exited(0), errorTail: "")
        #expect(rungs[0].status == .failed)
        #expect(rungs[0].detail?.contains("32-bit") == true)
        #expect(rungs[1].status == .skipped && rungs[2].status == .skipped)
    }

    @Test
    func handlerThatDidNotRunFails() {
        let output = "fable-canary 1\npe=ok bits=32\nseh=failed\nseh.callback=ok\ndone\n"
        let rungs = InstallerEngineCheck.rungs(output: output, exit: .exited(0), errorTail: "")
        #expect(rungs.map(\.status) == [.passed, .failed, .passed])
    }

    /// An exception that escaped the program's handler reaches the canary's
    /// last-resort filter, which writes `crash=` and exits.
    @Test
    func unhandledExceptionInCallback() {
        let output = "fable-canary 1\npe=ok bits=32\nseh=ok\ncrash=0xc0000005 stage=seh.callback\n"
        let rungs = InstallerEngineCheck.rungs(output: output, exit: .exited(3), errorTail: "")
        #expect(rungs.map(\.status) == [.passed, .passed, .failed])
        #expect(rungs[2].detail == "the exception went unhandled (0xc0000005)")
    }

    @Test
    func engineThatCouldNotStart() {
        let rungs = InstallerEngineCheck.rungs(
            output: "", exit: .couldNotStart("Rosetta isn't installed"), errorTail: "")
        #expect(rungs.map(\.status) == [.failed, .skipped, .skipped])
        #expect(rungs[0].detail == "Rosetta isn't installed")
    }

    @Test
    func hangIsReportedWithTheEnginesLastWords() {
        let output = "fable-canary 1\npe=ok bits=32\n"
        let rungs = InstallerEngineCheck.rungs(
            output: output, exit: .timedOut, errorTail: "err:seh:dispatch_exception unhandled")
        #expect(rungs.map(\.status) == [.passed, .failed, .skipped])
        #expect(rungs[1].detail == "stopped responding: err:seh:dispatch_exception unhandled")
    }

    /// A program that finished without reporting a rung is a mismatch
    /// between program and Fable, not an engine failure.
    @Test
    func finishedWithoutReportingIsInconclusive() {
        let output = "fable-canary 1\npe=ok bits=32\ndone\n"
        let rungs = InstallerEngineCheck.rungs(output: output, exit: .exited(0), errorTail: "")
        #expect(rungs.map(\.status) == [.passed, .inconclusive, .inconclusive])
    }

    @Test
    func resultsAreStoredPerEngineVersion() throws {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "installer-check-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let date = Date(timeIntervalSince1970: 1_797_000_000)
        let passed = InstallerEngineCheck.Result(
            engineVersion: "24.0.7_7", manifestID: "m1", date: date, durationSeconds: 21,
            rungs: InstallerEngineCheck.rungs(output: passingOutput, exit: .exited(0), errorTail: ""),
            fableVersion: "1.4.2")
        var failed = passed
        failed.engineVersion = "25.0.0_1"
        failed.rungs[2].status = .failed

        InstallerEngineCheck.save(passed, to: file)
        InstallerEngineCheck.save(failed, to: file)

        #expect(InstallerEngineCheck.latest(engineVersion: "24.0.7_7", from: file) == passed)
        #expect(InstallerEngineCheck.latest(engineVersion: "25.0.0_1", from: file)?.allPassed == false)
        #expect(InstallerEngineCheck.latest(engineVersion: "9.9", from: file) == nil)
        #expect(passed.allPassed && passed.firstProblem == nil)
        #expect(failed.firstProblem?.id == .callbackExceptions32)
    }

    @Test
    func warningNamesTheRungAndWhy() {
        let warning = GameInstaller.engineCheckWarning(InstallerEngineCheck.Rung(
            id: .callbackExceptions32, status: .failed, detail: "the exception went unhandled (0xc0000005)"))
        #expect(warning.contains("inside a window"))
        #expect(warning.contains("0xc0000005"))
        #expect(!warning.contains("installer_engine."))
    }

    @Test
    func checkProgramShipsWithFable() throws {
        let program = try #require(InstallerEngineCheck.program)
        let head = try FileHandle(forReadingFrom: program).read(upToCount: 0x1000) ?? Data()
        #expect(PEInfo.architecture(of: head) == .pe32)
    }

    // MARK: What is kept, and Stop

    /// A timeout or a missing Rosetta says nothing lasting about the engine;
    /// stored, it warned at every 32-bit install for good.
    @Test
    func onlyWhatTheProgramReportedIsKept() {
        #expect(InstallerEngineCheck.isConclusive(output: passingOutput))
        #expect(InstallerEngineCheck.isConclusive(output: "pe=ok bits=32\ncrash=0xc0000005 stage=seh\n"))
        #expect(!InstallerEngineCheck.isConclusive(output: ""))
        #expect(!InstallerEngineCheck.isConclusive(output: "fable-canary 1\npe=ok bits=32\nseh=ok\n"))
    }

    @Test
    func onlyAPassOfTheSameFilesSparesARun() {
        let passed = InstallerEngineCheck.Result(
            engineVersion: "24.0.7_7", manifestID: "m1", date: .now, durationSeconds: 21,
            rungs: InstallerEngineCheck.rungs(output: passingOutput, exit: .exited(0), errorTail: ""),
            fableVersion: nil)
        var failed = passed
        failed.rungs[1].status = .failed
        #expect(InstallerEngineCheck.stands(passed, manifestID: "m1"))
        #expect(!InstallerEngineCheck.stands(passed, manifestID: "m2"))
        #expect(!InstallerEngineCheck.stands(failed, manifestID: "m1"))
        #expect(!InstallerEngineCheck.stands(nil, manifestID: "m1"))
    }

    /// Stop ends the program at once instead of after the three-minute limit,
    /// and the engine's own cleanup still runs.
    @Test
    func stopEndsARunningCheck() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: "installer-check-stop-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        func script(_ name: String, _ body: String) throws -> URL {
            let url = dir.appending(path: name)
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }
        let started = dir.appending(path: "started"), cleaned = dir.appending(path: "cleaned")
        let invocation = EngineCanary.Invocation(
            wine: try script("wine", "touch '\(started.path)'; exec sleep 60"), arguments: [], environment: [:],
            workingDirectory: dir, resultFile: dir.appending(path: "result.txt"),
            wineserver: try script("wineserver", "echo $1 >> '\(cleaned.path)'"))
        let stop = StopSignal()
        let begun = Date()
        async let outcome = EngineCanary.execute(invocation, timeout: 60, stop: stop)
        while !fm.fileExists(atPath: started.path), Date().timeIntervalSince(begun) < 20 {
            try await Task.sleep(for: .milliseconds(50))
        }
        stop.stop()
        let result = await outcome
        #expect(Date().timeIntervalSince(begun) < 40)
        if case .timedOut = result.exit {} else { Issue.record("expected an early end, got \(result.exit)") }
        #expect(try String(contentsOf: cleaned, encoding: .utf8) == "-k\n-w\n")
    }
}

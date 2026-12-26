import Foundation
import Testing
@testable import Fable

private enum Sandbox {
    /// Not when the tests themselves run inside a sandbox.
    static let canSeal: Bool = {
        let trial = Process()
        trial.executableURL = URL(filePath: "/usr/bin/sandbox-exec")
        trial.arguments = ["-p", "(version 1)(allow default)", "/usr/bin/true"]
        trial.standardError = FileHandle.nullDevice
        guard (try? trial.run()) != nil else { return false }
        trial.waitUntilExit()
        return trial.terminationStatus == 0
    }()
}

/// With real limits from macOS, on folders made for the test.
@Suite(.timeLimit(.minutes(5)), .enabled(if: Sandbox.canSeal, "macOS allows no limits inside other limits"))
struct LabSealTests {
    private final class InThisBundle {}

    /// What `swift build` made beside the tests.
    private var fable: URL { Bundle(for: InThisBundle.self).bundleURL.deletingLastPathComponent().appending(path: "Fable") }

    /// Runs `script` in a folder with a lab and a folder that is closed.
    private func seal(_ place: LabPlace, readsRealData: Bool = false, _ script: String) async throws -> ProcessResult {
        let limits = try #require(LabSeal.limits(
            lab: place.folder.appending(path: "lab"), protected: [place.folder.appending(path: "real")], readsRealData: readsRealData))
        return try await ProcessRunner.run(
            URL(filePath: "/usr/bin/sandbox-exec"), arguments: limits + ["/bin/sh", "-c", script], currentDirectory: place.folder)
    }

    private func folders() throws -> LabPlace {
        let place = try LabPlace()
        for name in ["lab", "real"] { try place.write("before", "\(name)/file") }
        return place
    }

    private func isUntouched(_ place: LabPlace) throws -> Bool {
        let real = place.folder.appending(path: "real")
        return try String(contentsOf: real.appending(path: "file"), encoding: .utf8) == "before"
            && FileManager.default.contentsOfDirectory(atPath: real.path) == ["file"]
    }

    @Test(arguments: [
        "echo x > real/file", "echo x > real/new", "rm real/file", "mv real/file lab/moved", "mv real lab/moved",
        "ln real/file lab/hard", "ln -s ../real lab/link && echo x > lab/link/file", "cat real/file", "ls real",
        "ln -s ../real lab/link2 && cat lab/link2/file",
    ])
    func theRealFolderIsClosed(script: String) async throws {
        let place = try folders()
        #expect(try await seal(place, script).exitCode != 0)
        #expect(try isUntouched(place))
    }

    @Test
    func otherProgramsCanStillBeSeen() async throws {
        let place = try folders()
        #expect(try await seal(place, "/bin/ps -axo pid= | grep -qx ' *1'").exitCode == 0)
    }

    @Test
    func theLabCanBeWrittenAndTheHomeFolderCannot() async throws {
        let place = try folders()
        let written = try await seal(place, "echo after > lab/file && mkdir lab/new && mv lab/file lab/new/ && cat lab/new/file")
        #expect(written.standardOutput == "after\n")
        #expect(try await seal(place, "rm -r lab && mkdir lab && echo x > lab/file").exitCode == 0)
        // Only asked, not tried: this is the real one. Nor may a program that
        // this one starts.
        let ask = "/bin/test -w '\(AppPaths.accountHome.path)'"
        #expect(try await ProcessRunner.run(URL(filePath: "/bin/sh"), arguments: ["-c", ask]).exitCode == 0)
        #expect(try await seal(place, ask).exitCode != 0)
        #expect(try await seal(place, "/bin/sh -c \"\(ask)\"").exitCode != 0)
    }

    @Test
    func aCommandThatCopiesOnlyReadsTheRealFolder() async throws {
        let place = try folders()
        #expect(try await seal(place, readsRealData: true, "/bin/cp -c -R real lab/copy && cat lab/copy/file").standardOutput == "before")
        for script in ["echo x > real/file", "echo x > real/new", "rm real/file", "ln real/file lab/hard", "mv real lab/moved"] {
            #expect(try await seal(place, readsRealData: true, script).exitCode != 0, "\(script)")
        }
        #expect(try isUntouched(place))
    }

    @Test
    func noConnectionLeaves() async throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(listener) }
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) + getsockname(listener, $0, &size) }
        }
        try #require(bound == 0 && listen(listener, 5) == 0)
        let connect = "/usr/bin/nc -z -w 5 127.0.0.1 \(UInt16(bigEndian: address.sin_port))"
        #expect(try await ProcessRunner.run(URL(filePath: "/bin/sh"), arguments: ["-c", connect]).succeeded)
        #expect(try await seal(try folders(), connect).exitCode != 0)
    }

    /// An app that macOS opens for a program has none of the program's limits.
    /// Only asked, so nothing is opened.
    @Test
    func nothingCanBeOpenedOutsideTheLimits() async throws {
        typealias Check = @convention(c) (pid_t, UnsafePointer<CChar>, Int32) -> Int32
        // In no header. 0 means allowed.
        let check = unsafeBitCast(try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_check")), to: Check.self)
        let place = try folders()
        let limits = try #require(LabSeal.limits(
            lab: place.folder.appending(path: "lab"), protected: [place.folder.appending(path: "real")], readsRealData: false))
        let sealed = Process(), input = Pipe(), output = Pipe()
        sealed.executableURL = URL(filePath: "/usr/bin/sandbox-exec")
        // Says when the limits hold, then waits for the pipe to close.
        sealed.arguments = limits + ["/bin/sh", "-c", "echo ready; read x"]
        sealed.standardInput = input
        sealed.standardOutput = output
        try sealed.run()
        defer {
            try? input.fileHandleForWriting.close()
            sealed.waitUntilExit()
        }
        #expect(output.fileHandleForReading.availableData == Data("ready\n".utf8))
        for operation in ["lsopen", "appleevent-send"] {
            #expect(check(getpid(), operation, 0) == 0, "\(operation)")
            #expect(check(sealed.processIdentifier, operation, 0) == 1, "\(operation)")
        }
        #expect(check(sealed.processIdentifier, "process-fork", 0) == 0)
    }

    @Test
    func aProcessWithoutLimitsIsNotTakenForOneWithThem() throws {
        let place = try LabPlace()
        #expect(!LabSeal.isHolding(realData: place.real))
        #expect(!LabSeal.isHolding(realData: place.real.appending(path: "not there")))
        // Lack of permission isn't the seal.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: place.real.path)
        #expect(!LabSeal.isHolding(realData: place.real))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.real.path)
    }

    // MARK: The program itself

    private func run(
        _ place: LabPlace, _ arguments: String..., through wrapper: [String] = [], environment: [String: String] = [:]
    ) async throws -> (code: CommandMode.ExitCode, data: [String: Any], problems: [String]) {
        let all = wrapper + [fable.path, "--cli"] + arguments
        let result = try await ProcessRunner.run(
            URL(filePath: all[0]), arguments: Array(all.dropFirst()),
            environment: ["CFFIXED_USER_HOME": place.home.path].merging(environment) { $1 }, currentDirectory: place.folder)
        return try LabTests.read(result.standardOutput, try #require(CommandMode.ExitCode(rawValue: result.exitCode)))
    }

    @Test
    func aLabIsMadeUsedAndDeletedByTheProgram() async throws {
        let place = try LabPlace()
        try place.addEngines()
        try place.write("MSVCP140.dll not found", "home/Library/Application Support/Fable/a.log")
        // Relative, as people type it.
        let made = try await run(place, "lab", "create", "--lab", "the lab")
        #expect(made.problems == [])
        #expect((made.data["engines"] as? [[String: Any]])?.compactMap { $0["component"] as? String } == ["dxmt", "gptk"])
        // This DXMT has no engine copy to run on.
        #expect(try await run(place, "engines", "list", "--lab", "the lab").problems == ["engine.incomplete"])

        // The file is there and could be read: only the seal is in the way.
        let log = place.real.appending(path: "a.log").path
        #expect(try await run(place, "doctor", "--log", log).problems.contains("doctor-vcredist"))
        #expect(try await run(place, "doctor", "--log", log, "--lab", "the lab").problems == ["log.unreadable"])

        #expect(try await run(place, "lab", "show", "--lab", "home").problems == ["lab.notAllowed"])
        #expect(try await run(place, "lab", "show", "--lab", "nowhere").problems == ["lab.notALab"])
        #expect(try await run(place, "lab", "create", "--lab", "home/Library/Application Support/Fable/lab").problems == ["lab.notAllowed"])
        #expect(try await run(place, "lab", "create", "--lab", "other", "--engines", "wine").problems == ["engine.notInstalled"])
        #expect(!place.exists("other"))
        #expect(try await run(place, "lab", "delete", "--lab", "the lab").code == .fine)
        #expect(!place.exists("the lab"))
        #expect(place.exists("\(LabPlace.components)/gptk/3.0/bin/wine"))
    }

    @Test
    func withoutLimitsNothingRuns() async throws {
        let place = try LabPlace()
        // Inside another sandbox, and when someone only says it is sealed.
        for (wrapper, environment) in [
            (["/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)"], [:]), ([], ["FABLE_LAB_SEALED": "1"]),
        ] as [([String], [String: String])] {
            let answer = try await run(place, "lab", "create", "--lab", "the lab", through: wrapper, environment: environment)
            #expect(answer.problems == ["lab.sealUnavailable"])
            #expect(answer.code == .notJudged)
            #expect(!place.exists("the lab"))
        }
    }
}

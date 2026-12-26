import Foundation
import Testing
@testable import Fable

/// The list of checks, and scripts/check.py with a stand-in for `swift`.
struct CheckListTests {
    private struct Entry: Decodable {
        let id: String
        let command: [String]
        let permission: String
        let covers: [String]
        let variables: [String: String]?
    }
    private struct List: Decodable { let checks: [Entry] }
    private struct Covering: Decodable { let checks: [Entry]; let notCovered: [String] }
    private struct Answer<Content: Decodable>: Decodable {
        struct Problem: Decodable { let code: String }
        let command: String?
        let data: Content?
        let problems: [Problem]
    }

    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func entries() throws -> [Entry] {
        try JSONDecoder().decode(List.self, from: Data(contentsOf: Self.root.appending(path: "checks/checks.json"))).checks
    }

    // MARK: The list

    @Test
    func everyCheckIsNamedOnceAndCoversRealFiles() throws {
        let entries = try entries()
        #expect(Set(entries.map(\.id)).count == entries.count)
        for entry in entries {
            #expect(["free", "askFirst", "ownerOnly"].contains(entry.permission), "\(entry.id)")
            // An opt-in test does real things.
            #expect(entry.variables == nil || entry.permission != "free", "\(entry.id)")
            for path in entry.covers + entry.command.filter({ $0.hasPrefix("cases/") || $0.hasPrefix("scripts/") }) {
                #expect(FileManager.default.fileExists(atPath: Self.root.appending(path: path).path), "\(entry.id): \(path)")
            }
        }
    }

    @Test
    func everyOptInTestIsListed() throws {
        let folder = Self.root.appending(path: "Tests/FableTests")
        let condition = try Regex(#"\.enabled\(if:[^{]*?\["(FABLE_[A-Z0-9_]+)"\]"#, as: (Substring, Substring).self)
        var used = Set<String>(), text = ""
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".swift") && name != "CheckListTests.swift" {
            let source = try String(contentsOf: folder.appending(path: name), encoding: .utf8)
            used.formUnion(source.matches(of: condition).map { String($0.output.1) })
            text += source
        }
        let optIn = try entries().filter { $0.variables != nil }
        #expect(!used.isEmpty)
        #expect(used.subtracting(optIn.flatMap { $0.variables!.keys }) == [])
        for entry in optIn {
            #expect(!used.isDisjoint(with: entry.variables!.keys), "\(entry.id): no test asks for its variables")
            let name = try #require(entry.command.last)
            #expect(text.contains(name), "\(entry.id): no test has this name")
        }
    }

    @Test
    func theExampleIsAResult() throws {
        let result = try CheckFormat.decoder.decode(CheckResult.self, from: Data(contentsOf: Self.root.appending(path: "checks/example-result.json")))
        #expect(result.status == CheckResult.status(of: result.steps, ending: result.ending))
        #expect(result.steps.compactMap(\.code).allSatisfy { StepCode(rawValue: $0) != nil })
    }

    /// What a run on an engine is made of, by the names its code uses.
    @Test
    func theEngineChecksCoverWhatARunUses() throws {
        // They can't change how an engine does, or everything uses them.
        let others: Set = [
            "CommandMode", "CrossOverManager", "GameDoctor", "ResultFolder", "BuildInfo", "ChecksumVerifier", "FileAccess", "HardwareProfile",
            "L10n", "Rosetta", "WineProcesses",
            // Only a game's run.
            "GameProbe", "GameWatch", "LabGame", "WinePrefixInspector",
        ]
        let covered = Set(try entries().filter { $0.id.hasPrefix("engine-") }.flatMap(\.covers))
        let sources = Self.root.appending(path: "Sources/Fable")
        let code = try ["CaseRunner", "EngineProbe", "EngineRuntime"]
            .map { try String(contentsOf: sources.appending(path: "Components/\($0).swift"), encoding: .utf8) }.joined()
            .split(separator: "\n").filter { !$0.contains("///") }.joined(separator: "\n")
        let words = Set(code.split { !$0.isLetter && !$0.isNumber && $0 != "_" })
        let declaration = try Regex(#"(?m)^(?:final )?(?:enum|struct|class|protocol) (\w+)"#, as: (Substring, Substring).self)
        var found = 0
        for path in try FileManager.default.subpathsOfDirectory(atPath: sources.path) where path.hasSuffix(".swift") {
            let source = try String(contentsOf: sources.appending(path: path), encoding: .utf8)
            guard source.matches(of: declaration).contains(where: { words.contains($0.output.1) }) else { continue }
            found += 1
            let name = String((path as NSString).lastPathComponent.dropLast(6))
            #expect(covered.contains("Sources/Fable/\(path)") || others.contains(name), "\(path)")
        }
        #expect(found > 15)
    }

    @Test(arguments: [
        "Sources/Fable/ViewModels/GameLauncher.swift", "Sources/Fable/Utilities/ProcessRunner.swift",
        "Sources/Fable/Models/Bottle.swift", "Sources/Fable/Models/RuntimeManifest.swift",
    ])
    func theChecksForAFileAreNamed(file: String) async throws {
        let output = try await ProcessRunner.run(
            Self.root.appending(path: "scripts/check.py"),
            arguments: ["for", file, "LICENSE"], currentDirectory: Self.root)
        let found = try #require(try JSONDecoder().decode(Answer<Covering>.self, from: Data(output.standardOutput.utf8)).data)
        #expect(found.checks.filter { $0.permission == "free" }.map(\.id)
            == ["unit", "engine-sikarugir", "engine-sikarugir11", "engine-dxmt", "engine-gptk", "engine-dxvk"])
        #expect(found.notCovered == ["LICENSE"])
    }

    // MARK: Runs

    /// check.py in a repository of its own, where `swift` is a shell script.
    private struct Repository {
        let root = FileManager.default.temporaryDirectory.appending(path: "FableChecks-\(UUID().uuidString)", directoryHint: .isDirectory)

        /// - `test`: what `swift test` does; it finds the wanted file in $report.
        init(build: String = "", test: String = "", events: [String] = [], eventStream: Bool = true, limit: Int = 60) throws {
            for folder in ["scripts", "checks", "bin"] {
                try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
            }
            for file in ["scripts/check.py", "scripts/build-info.py"] {
                try FileManager.default.copyItem(at: CheckListTests.root.appending(path: file), to: root.appending(path: file))
            }
            try String(contentsOf: CheckListTests.root.appending(path: "checks/checks.json"), encoding: .utf8)
                .replacing(try Regex(#""timeoutSeconds": \d+"#), with: "\"timeoutSeconds\": \(limit)")
                .write(to: root.appending(path: "checks/checks.json"), atomically: true, encoding: .utf8)
            try events.joined(separator: "\n").write(to: root.appending(path: "events"), atomically: true, encoding: .utf8)
            let swift = root.appending(path: "bin/swift")
            try """
                #!/bin/sh
                for argument; do
                    case $previous in --event-stream-output-path|--xunit-output) report=$argument;; esac
                    previous=$argument
                done
                case "$*" in
                    --version) echo "Swift 6";;
                    "test --help-hidden") echo "\(eventStream ? "--event-stream-output-path <path>" : "--xunit-output <path>")";;
                    build*) :; \(build);;
                    test*) cp events "$report"; \(test);;
                esac
                """.write(to: swift, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swift.path)
        }

        /// Runs a shell line in which `$check` is the script.
        func run(_ line: String) async throws -> ProcessResult {
            try await ProcessRunner.run(
                URL(filePath: "/bin/sh"), arguments: ["-c", line],
                environment: ["PATH": "\(root.path)/bin:/usr/bin:/bin:/usr/sbin:/sbin", "check": "\(root.path)/scripts/check.py"],
                currentDirectory: root)
        }

        /// The result it answered with, which has to be the one it left behind
        /// and to follow the same rules as Fable's own.
        func result(_ line: String, exitCode: Int32) async throws -> CheckResult {
            let output = try await run(line)
            #expect(output.exitCode == exitCode, "\(output.standardError)")
            let result = try #require(try CheckFormat.decoder.decode(
                Answer<CheckResult>.self, from: Data(output.standardOutput.utf8)).data)
            let file = root.appending(path: ".build/fable-results/\(result.runID.uuidString)/result.json")
            #expect(try CheckFormat.decoder.decode(CheckResult.self, from: Data(contentsOf: file)) == result)
            #expect(result.status == CheckResult.status(of: result.steps, ending: result.ending))
            #expect(CommandMode.ExitCode(result.status).rawValue == exitCode)
            #expect(result.steps.compactMap(\.code).allSatisfy { StepCode(rawValue: $0) != nil })
            return result
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    /// The lines swift-testing writes about one test.
    private func test(_ name: String, _ kinds: [(kind: String, symbol: String, text: String)]) -> [String] {
        let id = "FableTests.\(name)()/File.swift:1:2", function = name.split(separator: "/").last ?? ""
        return [#"{"version":0,"kind":"test","payload":{"kind":"function","id":"\#(id)","name":"\#(function)()"}}"#] + kinds.map {
            #"{"version":0,"kind":"event","payload":{"kind":"\#($0.kind)","testID":"\#(id)","messages":[{"symbol":"\#($0.symbol)","text":"\#($0.text)"}]}}"#
        }
    }
    private func passed(_ name: String) -> [String] { test(name, [("testStarted", "default", ""), ("testEnded", "pass", "")]) }
    private func skipped(_ name: String) -> [String] { test(name, [("testSkipped", "skip", "")]) }
    private let ended = [#"{"version":0,"kind":"event","payload":{"kind":"runEnded","messages":[]}}"#]

    @Test
    func aSkippedTestIsNamedAndNeverCountsAsPassed() async throws {
        let mixed = try Repository(events: passed("ATests/works") + skipped("LiveKeychainTests/roundTrip") + ended)
        defer { mixed.remove() }
        let result = try await mixed.result("FABLE_LIVE_KEYCHAIN=1 $check run unit", exitCode: 0)
        #expect(result.counts == ["passed": 1, "failed": 0, "skipped": 1, "unsupported": 0, "inconclusive": 0])
        #expect(result.steps.last == .init(id: "FableTests.LiveKeychainTests/roundTrip()", status: .skipped, required: false,
                                           code: "test.optIn", detail: result.steps.last?.detail))
        #expect(result.environment.droppedVariables.contains("FABLE_LIVE_KEYCHAIN"))

        // Asked for by name.
        let alone = try Repository(events: skipped("LiveKeychainTests/roundTrip") + ended)
        defer { alone.remove() }
        #expect(try await alone.result("$check run unit --filter roundTrip", exitCode: 4).status == .skipped)
        // By the name of its file.
        #expect(try await alone.result("$check run unit --filter File.swift", exitCode: 4).status == .inconclusive)

        let none = try Repository(events: ended)
        defer { none.remove() }
        #expect(try await none.result("$check run unit --filter Nothing", exitCode: 4).status == .inconclusive)
    }

    @Test
    func aFailedTestSaysWhereWithoutPrivatePaths() async throws {
        let home = AccountHome.path
        let repository = try Repository(test: "exit 1", events: passed("ATests/works") + test("ATests/breaks", [
            ("testStarted", "default", ""), ("issueRecorded", "fail", "\(home)/secret.txt is missing"), ("testEnded", "fail", ""),
        ]) + ended)
        defer { repository.remove() }
        let result = try await repository.result("$check run unit", exitCode: 1)
        #expect(result.exitCode == 1)
        #expect(result.steps.last == .init(id: "FableTests.ATests/breaks()", status: .failed, code: "test.failed", detail: "~/secret.txt is missing"))
    }

    /// swift-testing says neither that such a test started nor that it ended.
    @Test
    func aTestWhoseArgumentsThrowIsAFailedTest() async throws {
        let repository = try Repository(test: "exit 1", events: passed("ATests/works") + test("ATests/throws", [
            ("issueRecorded", "fail", "Caught error: Oops()"),
        ]) + ended)
        defer { repository.remove() }
        let result = try await repository.result("$check run unit", exitCode: 1)
        #expect(result.counts == ["passed": 1, "failed": 1, "skipped": 0, "unsupported": 0, "inconclusive": 0])
        #expect(result.steps.last == .init(id: "FableTests.ATests/throws()", status: .failed, code: "test.failed", detail: "Caught error: Oops()"))
    }

    @Test
    func theTestsOfTheLimitsHaveToRun() async throws {
        let repository = try Repository(
            test: #"case "$*" in *"--filter LabSealTests"*) cp own "$report";; esac"#, events: passed("ATests/works") + ended)
        defer { repository.remove() }
        // As if macOS could set limits here, which it can't inside others.
        let run = """
            /usr/bin/python3 -c 'import sys; sys.path.insert(0, "scripts"); import check
            check.limited = lambda *_, **__: ["/usr/bin/env"]
            sys.exit(check.main())' run unit
            """
        let parts: [(events: [String], status: CanaryStatus)] = [
            (ended, .inconclusive), (skipped("LabSealTests/seals") + ended, .inconclusive), (passed("LabSealTests/seals") + ended, .passed),
        ]
        for (events, status) in parts {
            try events.joined(separator: "\n").write(to: repository.root.appending(path: "own"), atomically: true, encoding: .utf8)
            let result = try await repository.result(run, exitCode: status == .passed ? 0 : 4)
            let step = try #require(result.steps.first { $0.id == "tests-own-limits" })
            #expect(step.status == status)
            #expect(step.code == (status == .passed ? nil : "test.noneRan"))
        }
    }

    @Test
    func theTestProcessItselfHasToEndWell() async throws {
        let crashing = try Repository(
            test: "echo 'unexpected signal code 5'; exit 1",
            events: passed("ATests/works") + test("ATests/crashes", [("testStarted", "default", "")]) + test("ATests/waits", []))
        defer { crashing.remove() }
        let crash = try await crashing.result("$check run unit", exitCode: 1)
        #expect(crash.steps.contains { $0.code == "run.crashed" && $0.status == .failed })
        #expect(crash.steps.last == .init(id: "FableTests.ATests/crashes()", status: .inconclusive, code: "test.neverFinished"))
        #expect(crash.counts["skipped"] == 1)

        let quitting = try Repository(events: passed("ATests/works"))
        defer { quitting.remove() }
        #expect(try await quitting.result("$check run unit", exitCode: 4).steps.contains { $0.code == "run.endedEarly" })

        let complaining = try Repository(test: "exit 3", events: passed("ATests/works") + ended)
        defer { complaining.remove() }
        #expect(try await complaining.result("$check run unit", exitCode: 1).exitCode == 3)

        let broken = try Repository(build: "echo 'A.swift:1:1: error: no such type'; exit 1")
        defer { broken.remove() }
        #expect(try await broken.result("$check run unit", exitCode: 1).steps
            == [.init(id: "build", status: .failed, code: "build.failed", detail: "A.swift:1:1: error: no such type")])
    }

    @Test
    func aRunThatIsStoppedLeavesAResult() async throws {
        let slow = try Repository(test: "sleep 60", events: test("ATests/hangs", [("testStarted", "default", "")]), limit: 2)
        defer { slow.remove() }
        let late = try await slow.result("$check run unit", exitCode: 4)
        #expect(late.ending == .timedOut)
        #expect(late.steps.contains { $0.code == "run.timedOut" })

        let stopped = try Repository(test: ": > started; sleep 60", events: passed("ATests/works"))
        defer { stopped.remove() }
        let result = try await stopped.result("""
            $check run unit & run=$!
            for each in $(seq 300); do [ -e started ] && break; sleep 0.1; done
            kill -TERM $run; wait $run
            """, exitCode: 4)
        #expect(result.ending == .interrupted)
        #expect(result.steps.last?.code == "run.interrupted")
    }

    @Test
    func aRunOutlivesItsTerminalAndItsReader() async throws {
        let repository = try Repository(test: "[ -e started ] || { : > started; sleep 1; }", events: passed("ATests/works") + ended)
        defer { repository.remove() }
        let hungUp = try await repository.result("""
            trap '' HUP
            $check run unit & run=$!
            for each in $(seq 300); do [ -e started ] && break; sleep 0.1; done
            kill -HUP $run; wait $run
            """, exitCode: 0)
        #expect(hungUp.ending == .exited)

        // Nobody reads the progress. The exit code still has to be right.
        _ = try await repository.result("{ $check run unit; echo $? > code; } 2>&1 > answer | :; cat answer; exit $(cat code)", exitCode: 0)
    }

    @Test
    func nothingIsLeftOfACrashedTestProcess() async throws {
        let repository = try Repository(test: "sleep 300 & echo $! >> left; exit 1", events: passed("ATests/works"))
        defer { repository.remove() }
        _ = try await repository.result("$check run unit", exitCode: 1)
        let left = try String(contentsOf: repository.root.appending(path: "left"), encoding: .utf8).split(separator: "\n").compactMap { pid_t($0) }
        #expect(!left.isEmpty)
        // It ends a moment after it was killed.
        for _ in 0..<50 where left.contains(where: { kill($0, 0) == 0 }) { try await Task.sleep(for: .milliseconds(100)) }
        #expect(left.allSatisfy { kill($0, 0) != 0 })
    }

    @Test
    func anUnexpectedErrorIsNoVerdict() async throws {
        let repository = try Repository()
        defer { repository.remove() }
        // No folder for the results can be made.
        let output = try await repository.run(": > .build; $check run unit")
        #expect(output.exitCode == 4)
        let answer = try JSONDecoder().decode(Answer<CheckResult>.self, from: Data(output.standardOutput.utf8))
        #expect(answer.problems.map(\.code) == ["internal.unexpected"])
        // Here it isn't about a check.
        #expect(try await repository.run("rm checks/checks.json; $check list").exitCode == 1)
    }

    @Test
    func anOlderSwiftReportsInXML() async throws {
        let repository = try Repository(test: "mv \"$report\" \"${report%.xml}-swift-testing.xml\"; exit 1", events: ["""
            <testsuites><testsuite><testcase classname="FableTests.ATests" name="works()" />
            <testcase classname="FableTests.ATests" name="breaks()"><failure message="no" /></testcase>
            <testcase classname="FableTests.ATests" name="waits()"><skipped /></testcase></testsuite></testsuites>
            """], eventStream: false)
        defer { repository.remove() }
        let result = try await repository.result("$check run unit", exitCode: 1)
        #expect(result.counts == ["passed": 1, "failed": 1, "skipped": 1, "unsupported": 0, "inconclusive": 0])
        #expect(result.environment.notRecorded.contains("testEventStream"))
    }

    /// The lab of `lab-journey` and `lab-killed` is their own to remove.
    @Test(arguments: [
        ("lab-journey", "engine.notInstalled", 1, CanaryStatus.skipped, 4), ("lab-journey", "lab.sealUnavailable", 4, .inconclusive, 4),
        ("lab-journey", "internal.unexpected", 1, .failed, 1), ("lab-killed", "lab.busy", 3, .inconclusive, 4),
    ] as [(String, String, Int, CanaryStatus, Int32)])
    func aLabCheckWithoutALabIsNoPass(check: String, code: String, fableExits: Int, status: CanaryStatus, exitCode: Int32) async throws {
        let repository = try Repository(build: #"""
            mkdir -p .build/debug
            printf '#!/bin/sh\necho "{\\"problems\\": [{\\"code\\": \\"\#(code)\\", \\"message\\": \\"No.\\"}]}"\nexit \#(fableExits)\n' > .build/debug/Fable
            chmod +x .build/debug/Fable
            """#)
        defer { repository.remove() }
        let result = try await repository.result("$check run \(check)", exitCode: exitCode)
        #expect(result.status == status)
        #expect(result.steps.count == 2 && result.steps.last?.status == status)
        #expect(!FileManager.default.fileExists(atPath: repository.root.appending(path: ".build/check-\(check)").path))
    }

    @Test
    func anEngineCheckIsFablesOwnAnswer() async throws {
        let repository = try Repository(build: """
            mkdir -p .build/debug
            printf '#!/bin/sh\\necho "$@"\\nexit 3\\n' > .build/debug/Fable
            chmod +x .build/debug/Fable
            """)
        defer { repository.remove() }
        let output = try await repository.run("$check run engine-dxmt --lab 'my lab'")
        #expect(output.exitCode == 3)
        #expect(output.standardOutput.hasPrefix("--cli case run cases/dxmt-engine-test.json --lab /"))
        #expect(output.standardOutput.hasSuffix("/my lab\n"))
        let refused = try await repository.run("$check run engine-dxmt")
        #expect(refused.exitCode == 2)
        let answer = try JSONDecoder().decode(Answer<CheckResult>.self, from: Data(refused.standardOutput.utf8))
        #expect(answer.problems.map(\.code) == ["usage.needsLab"])
        #expect(answer.command == nil)
    }
}

private enum AccountHome {
    /// Not the test's own, which can be a spare one.
    static let path = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? "/"
}

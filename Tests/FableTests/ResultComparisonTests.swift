import Foundation
import Testing
@testable import Fable

struct ResultComparisonTests {
    private func result(
        _ status: CanaryStatus = .passed, code: String? = nil, check: String = "engine.test",
        _ change: (inout CheckResult) -> Void = { _ in }
    ) -> CheckResult {
        let steps: [CheckResult.Step] = [.init(id: "windowsProgram", status: .passed), .init(id: "present", status: status, code: code)]
        var result = CheckResult(
            runID: UUID(), check: check, caseID: "a", caseSHA256: "c1", status: CheckResult.status(of: steps, ending: .exited),
            startedAt: .now, durationSeconds: 1, ending: .exited, exitCode: 0, steps: steps, counts: CheckResult.counts(of: steps),
            environment: .init(
                fableVersion: "1.5", commit: "aaaaaaa", dirty: false, macOS: "27.0", mac: "Mac16,8", backend: .sikarugir11,
                engines: ["sikarugir11": .init(version: "11.0_1", filesID: "f1", matchesRecord: true),
                          "sikarugir-template": .init(version: "1.0.31")],
                notRecorded: ["rosetta"]),
            repeatCommand: [])
        change(&result)
        return result
    }

    private func program(_ sha256: String = "p1", arguments: [String]? = nil, timeout: Double = 10) -> CheckCase {
        CheckCase(id: "a", title: "", backend: .sikarugir11,
                  program: .init(kind: .file, name: "a.exe", sha256: sha256, arguments: arguments, expectedExitCode: 0),
                  timeoutSeconds: timeout)
    }

    @Test
    func twoRunsOfOneCaseAreTheSame() {
        let comparison = CheckComparison.compare(result(), result())
        #expect(comparison.verdict == .same)
        #expect(comparison.cause == .noRecordedChange)
        #expect(comparison.environment.isEmpty)
        // Never as if everything were known.
        #expect(comparison.unknown == ["rosetta"])
    }

    @Test
    func anEngineIsOneChange() {
        let comparison = CheckComparison.compare(result(), result(.failed, code: "present.failed") {
            $0.environment.engines["sikarugir11"] = .init(version: "11.0_2", filesID: "f2", matchesRecord: false)
            $0.environment.engines["sikarugir-template"]?.version = "1.0.32"
            $0.caseSHA256 = "c2"
        })
        #expect(comparison.verdict == .differs)
        #expect(comparison.cause == .oneChange)
        #expect(comparison.environment.count == 3)
        #expect(comparison.environment.contains(.init(name: "engines.sikarugir11.filesID", before: "f1", after: "f2")))
        #expect(comparison.steps == [.init(name: "present", before: "passed", after: "failed")])
        // Something else in the case could have changed too.
        #expect(comparison.unknown.contains("case"))
    }

    @Test
    func fablesVersionAndCommitAreOneChangeAndTwoThingsAreSeveral() {
        let newer = result { $0.environment.fableVersion = "1.6"; $0.environment.commit = "bbbbbbb" }
        #expect(CheckComparison.compare(result(), newer).cause == .oneChange)
        let both = result {
            $0.environment.commit = "bbbbbbb"
            $0.environment.variables = ["WINEDEBUG": "+loaddll"]
        }
        let comparison = CheckComparison.compare(result(), both)
        #expect(comparison.cause == .severalChanges)
        #expect(comparison.verdict == .same)
        #expect(comparison.environment.last == .init(name: "variables.WINEDEBUG", before: nil, after: "+loaddll"))
    }

    @Test
    func whatIsntKnownIsNamedAndNeverAChange() {
        let comparison = CheckComparison.compare(result(), result(.failed) {
            $0.environment.commit = nil
            $0.environment.dirty = nil
            $0.environment.engines["sikarugir11"]?.filesID = nil
            $0.environment.notRecorded = ["rosetta", "engines.sikarugir11.filesID"]
        })
        #expect(comparison.cause == .noRecordedChange)
        #expect(Set(comparison.unknown) == ["rosetta", "commit", "dirty", "engines.sikarugir11.filesID"])
        let without = result { $0.environment.commit = nil; $0.environment.dirty = nil }
        #expect(CheckComparison.compare(without, without).unknown.contains("commit"))
        // The commit isn't all of the source.
        let dirty = result { $0.environment.dirty = true }
        #expect(CheckComparison.compare(dirty, dirty).unknown.contains("dirty"))
    }

    @Test
    func aChangeInTheCaseIsNeverPassedOver() {
        let other = result { $0.caseSHA256 = "c2" }
        let blind = CheckComparison.compare(result(), other)
        #expect(blind.unknown.contains("case"))
        #expect(blind.cause == .oneChange)
        #expect(blind.environment.map(\.name) == ["caseSHA256"])
        let seen = CheckComparison.compare(result(), other, cases: (program(), program(arguments: ["-a", "b"], timeout: 20)))
        #expect(seen.environment.map(\.name) == ["program.arguments", "timeoutSeconds"])
        #expect(seen.cause == .severalChanges)
        #expect(!seen.unknown.contains("case"))
        // Wine can have settings for a program by its name.
        var renamed = program()
        renamed.program.name = "b.exe"
        let named = CheckComparison.compare(result(), other, cases: (program(), renamed))
        #expect(named.environment == [.init(name: "program.name", before: "a.exe", after: "b.exe")])
        #expect(named.cause == .oneChange)
    }

    @Test
    func anotherBackendIsOneChange() {
        let comparison = CheckComparison.compare(result(), result {
            $0.environment.backend = .gptk
            $0.environment.engines = ["gptk": .init(version: "3", filesID: "g")]
        })
        #expect(comparison.cause == .oneChange)
        #expect(comparison.environment.first == .init(name: "backend", before: "sikarugir11", after: "gptk"))
    }

    @Test
    func someRunsCantBeCompared() {
        for (other, cases) in [
            (result(check: "engine.benchmark"), (nil, nil)),
            (result(.inconclusive), (nil, nil)), (result(.skipped), (nil, nil)),
            (result(), (program(), program("p2"))),
        ] as [(CheckResult, (CheckCase?, CheckCase?))] {
            let comparison = CheckComparison.compare(result(), other, cases: cases)
            #expect(comparison.verdict == .notComparable)
            #expect(comparison.reason != nil)
            #expect(comparison.cause == nil)
        }
    }

    @Test
    func theSameStatusForAnotherReasonDiffers() {
        let comparison = CheckComparison.compare(result(.failed, code: "present.failed"), result(.failed, code: "run.crashed"))
        #expect(comparison.steps == [.init(name: "present", before: "present.failed", after: "run.crashed")])
        #expect(CheckComparison.compare(result(.failed) { $0.exitCode = 5 }, result(.failed) { $0.exitCode = 7 }).steps
            == [.init(name: "exitCode", before: "5", after: "7")])
    }

    /// As scripts/check.py writes the Swift tests: only those that didn't pass.
    @Test
    func aRunOfFewerTestsIsntTheSame() {
        let all = result { $0.counts["passed"] = 500 }, few = result { $0.counts["passed"] = 3 }
        #expect(CheckComparison.compare(all, few).steps == [.init(name: "counts.passed", before: "500", after: "3")])
        #expect(CheckComparison.compare(all, all).verdict == .same)

        func filtered(_ name: String) -> CheckResult {
            result(check: "unit") {
                $0.caseSHA256 = nil
                $0.repeatCommand = ["scripts/check.py", "run", "unit", "--filter", name]
            }
        }
        #expect(CheckComparison.compare(filtered("LabTests"), filtered("LabTests")).verdict == .same)
        let others = CheckComparison.compare(filtered("LabTests"), filtered("PEFileTests"))
        #expect(others.verdict == .notComparable)
        #expect(others.reason != nil)
    }

    @Test
    func timingsAreComparedOnlyWhereTheyMeanSomething() {
        func timed(_ draws: Double, _ shade: Double, _ change: (inout CheckResult) -> Void = { _ in }) -> CheckResult {
            result(check: "engine.benchmark") {
                $0.measurements = [.init(id: "draws", value: draws, unit: "ms"), .init(id: "shade", value: shade, unit: "ms")]
                change(&$0)
            }
        }
        // Within what repeated runs vary: 15% and 5%.
        #expect(CheckComparison.compare(timed(10, 10), timed(11.4, 10.4)).verdict == .same)
        let slower = CheckComparison.compare(timed(10, 10), timed(11.4, 10.6))
        #expect(slower.verdict == .differs)
        #expect(slower.measurements == [.init(name: "shade", before: "10.00 ms", after: "10.60 ms")])

        let elsewhere = CheckComparison.compare(timed(10, 10), timed(20, 20) { $0.environment.mac = "Mac14,2" })
        #expect(elsewhere.measurements.isEmpty)
        #expect(elsewhere.unknown.contains("measurements.draws"))
        // Whether it was the same scene isn't known.
        #expect(CheckComparison.compare(timed(10, 10), timed(20, 20) { $0.caseSHA256 = "c2" }).unknown.contains("measurements.shade"))
    }
}

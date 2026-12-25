import Foundation
import Testing
@testable import Fable

struct CheckResultTests {
    private typealias Step = CheckResult.Step

    private func status(_ steps: [(CanaryStatus, Bool)], _ ending: CheckResult.Ending = .exited) -> CanaryStatus {
        CheckResult.status(of: steps.map { Step(id: "a", status: $0.0, required: $0.1) }, ending: ending)
    }

    @Test
    func onlyProvenRunsPass() {
        #expect(status([(.passed, true), (.passed, true)]) == .passed)
        #expect(status([]) == .inconclusive)
        #expect(status([(.passed, true)], .interrupted) == .inconclusive)
        #expect(status([(.failed, true)], .interrupted) == .inconclusive)
        #expect(status([(.passed, true)], .timedOut) == .inconclusive)
        #expect(status([(.skipped, false)]) == .inconclusive)
        #expect(status([(.passed, true), (.skipped, false)]) == .passed)
        #expect(status([(.passed, true), (.failed, false)]) == .passed)
    }

    @Test
    func theWorstRequiredStepDecides() {
        for other in CanaryStatus.allCases {
            #expect(status([(other, true), (.failed, true)]) == .failed)
            if other != .failed { #expect(status([(other, true), (.inconclusive, true)]) == .inconclusive) }
        }
        #expect(status([(.passed, true), (.skipped, true)]) == .skipped)
        #expect(status([(.passed, true), (.unsupported, true)]) == .unsupported)
        #expect(status([(.failed, true), (.skipped, true)], .timedOut) == .failed)
    }

    @Test
    func aVerdictHasOneExitCode() {
        #expect(CanaryStatus.allCases.map { CommandMode.ExitCode($0).rawValue } == [0, 1, 4, 4, 4])
    }

    @Test
    func countsNameEveryStatus() {
        #expect(CheckResult.counts(of: [Step(id: "a", status: .passed), Step(id: "b", status: .passed), Step(id: "c", status: .skipped)])
            == ["passed": 2, "failed": 0, "skipped": 1, "unsupported": 0, "inconclusive": 0])
    }

    @Test
    func aResultIsReadAsItWasWritten() throws {
        let steps = [Step(id: "present", status: .failed, code: StepCode.presentFailed.rawValue, detail: "no frame")]
        let result = CheckResult(
            runID: UUID(), check: "engine.test", status: .failed, startedAt: Date(timeIntervalSince1970: 1_000),
            durationSeconds: 41.2, ending: .exited, exitCode: 0, steps: steps, counts: CheckResult.counts(of: steps),
            measurements: [.init(id: "draws", value: 7.5, unit: "ms")], matchesObserved: true, findings: ["doctor-vcredist"],
            environment: .init(
                fableVersion: "dev", macOS: "27.0", mac: "Mac16,8", backend: .sikarugir11,
                engines: ["sikarugir11": .init(version: "11.0_1", filesID: "a2", matchesRecord: true)],
                variables: ["WINEDEBUG": "+loaddll"], droppedVariables: ["DXVK_HUD"], notRecorded: ["rosetta"]),
            artifacts: [.init(name: "stderr.txt", bytes: 3, sha256: "51")], repeatCommand: ["Fable", "--cli"])
        let data = try CheckFormat.encoder.encode(result)
        #expect(try CheckFormat.decoder.decode(CheckResult.self, from: data) == result)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#""startedAt" : "1970-01-01T00:16:40Z""#))
        #expect(!text.contains("caseID"))
        // From a newer Fable.
        let newer = text.replacingOccurrences(of: #""check" :"#, with: #""later" : 1, "check" :"#)
        #expect(try CheckFormat.decoder.decode(CheckResult.self, from: Data(newer.utf8)) == result)
    }

    @Test
    func aCaseIsReadAsItWasWritten() throws {
        let value = CheckCase(
            id: "mine", title: "Mine", backend: .gptk, engines: ["gptk": .init(version: "3")],
            program: .init(kind: .file, name: "repro.exe", sha256: "ab", arguments: ["-test"], expectedExitCode: 0),
            environment: ["WINEDEBUG": "+loaddll"], timeoutSeconds: 10,
            observed: [.init(id: "exitCode", status: .failed, code: StepCode.programExitCode.rawValue)])
        #expect(try CheckFormat.decoder.decode(CheckCase.self, from: try CheckFormat.encoder.encode(value)) == value)
    }

    @Test
    func anEngineIsKnownByTheFilesItHasNow() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "FableEngine-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("a".utf8).write(to: root.appending(path: "a.dylib"))
        #expect(try CheckResult.Engine(version: "1", filesAt: root).matchesRecord == nil)

        let record = try RuntimeIntegrity.record(root: root, componentID: "wine", version: "1", origin: .installed)
        try Data("finder".utf8).write(to: root.appending(path: ".DS_Store"))
        #expect(try CheckResult.Engine(version: "1", filesAt: root) == .init(version: "1", filesID: record.id, matchesRecord: true))

        try Data("b".utf8).write(to: root.appending(path: "a.dylib"))
        let changed = try CheckResult.Engine(version: "1", filesAt: root)
        #expect(changed.matchesRecord == false)
        #expect(changed.filesID != record.id)
        #expect(throws: (any Error).self) { try CheckResult.Engine(version: "1", filesAt: root.appending(path: "gone")) }
    }
}

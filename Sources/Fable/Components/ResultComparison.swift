import Foundation

/// What changed between two results.
struct CheckComparison: Codable, Equatable, Sendable {
    enum Verdict: String, Codable, Sendable { case same, differs, notComparable }

    /// How much of what was recorded changed. `oneChange` doesn't prove that
    /// it was the cause.
    enum Cause: String, Codable, Sendable { case oneChange, severalChanges, noRecordedChange }

    struct Change: Codable, Equatable, Sendable {
        var name: String
        var before: String?
        var after: String?
    }

    var format = "fable.comparison"
    var schemaVersion = 1
    var before: UUID
    var after: UUID
    var verdict: Verdict
    /// Why they can't be compared.
    var reason: String?
    var cause: Cause?
    var environment: [Change] = []
    /// Not recorded on one side at least.
    var unknown: [String] = []
    var steps: [Change] = []
    var measurements: [Change] = []

    /// `cases` are the ones the runs were made from, where known. Without
    /// them, what only a case holds (the program, its arguments, the time
    /// limit) counts as unknown, unless both runs had the same case.
    static func compare(
        _ before: CheckResult, _ after: CheckResult, cases: (before: CheckCase?, after: CheckCase?) = (nil, nil)
    ) -> CheckComparison {
        var comparison = CheckComparison(before: before.runID, after: after.runID, verdict: .notComparable)
        let programs = (cases.before?.program, cases.after?.program)
        if before.check != after.check {
            comparison.reason = "The two runs are different checks: \(before.check) and \(after.check)."
        } else if let one = programs.0, let other = programs.1,
                  one.kind != other.kind || one.sha256 != other.sha256 && !isSameGame(cases) {
            comparison.reason = "The two runs used different programs."
        } else if before.caseSHA256 == nil, after.caseSHA256 == nil, before.repeatCommand != after.repeatCommand {
            // Runs of scripts/check.py: only the command names the filter.
            comparison.reason = "The two runs didn't run the same tests."
        } else if let run = [before, after].first(where: { ![.passed, .failed].contains($0.status) }) {
            comparison.reason = "Run \(run.runID.uuidString) has no verdict: it is \(run.status.rawValue)."
        }
        guard comparison.reason == nil else { return comparison }

        var changes = Changes()
        changes.compareEnvironment(before.environment, after.environment, ofGame: before.check == CheckCase.gameCheck)
        let isSameCase = before.caseSHA256 == after.caseSHA256
        if let one = cases.before, let other = cases.after {
            changes.compareCases(one, other)
        } else if !isSameCase {
            changes.unknown.append("case")
            // Then something in it did change, even if nothing else says what.
            if let old = before.caseSHA256, let new = after.caseSHA256, !changes.explainsCase {
                changes.change("caseSHA256", old, new)
            }
        }
        comparison.environment = changes.list
        comparison.cause = switch changes.groups.count {
        case 0: .noRecordedChange
        case 1: .oneChange
        default: .severalChanges
        }

        comparison.steps = outcomes(before, after)
        let isSameProgram = isSameCase || (programs.0 != nil && programs.1 != nil)
        for name in Set((before.measurements + after.measurements).map(\.id)).sorted() {
            guard let old = before.measurements.first(where: { $0.id == name }),
                  let new = after.measurements.first(where: { $0.id == name }),
                  let phase = BenchmarkResult.Phase.ID(rawValue: name), old.unit == new.unit, old.value > 0,
                  isSameProgram, before.environment.mac == after.environment.mac
            else {
                // Not the same Mac and scene, or no telling how much it varies.
                changes.unknown.append("measurements.\(name)")
                continue
            }
            if abs(new.value - old.value) / old.value > EngineBenchmark.noiseMargin(for: phase) {
                func text(_ measured: CheckResult.Measurement) -> String { String(format: "%.2f ", measured.value) + measured.unit }
                comparison.measurements.append(Change(name: name, before: text(old), after: text(new)))
            }
        }
        for name in changes.unknown + before.environment.notRecorded + after.environment.notRecorded
        where !comparison.unknown.contains(name) {
            comparison.unknown.append(name)
        }
        comparison.verdict = comparison.steps.isEmpty && comparison.measurements.isEmpty ? .same : .differs
        return comparison
    }

    /// Then another program is a change to it, such as a patch.
    private static func isSameGame(_ cases: (before: CheckCase?, after: CheckCase?)) -> Bool {
        cases.before?.game != nil && cases.before?.game?.gameID == cases.after?.game?.gameID
    }

    /// Steps that ended otherwise: their status, or the code behind it when
    /// only that changed. A step that one run doesn't list has no value there.
    private static func outcomes(_ before: CheckResult, _ after: CheckResult) -> [Change] {
        var changes: [Change] = [], seen = Set<String>()
        for id in (before.steps + after.steps).map(\.id) where seen.insert(id).inserted {
            let old = before.steps.first { $0.id == id }, new = after.steps.first { $0.id == id }
            if old?.status != new?.status {
                changes.append(Change(name: id, before: old?.status.rawValue, after: new?.status.rawValue))
            } else if old?.code != new?.code {
                changes.append(Change(name: id, before: old?.code, after: new?.code))
            }
        }
        if before.ending != after.ending {
            changes.append(Change(name: "ending", before: before.ending.rawValue, after: after.ending.rawValue))
        }
        if before.exitCode != after.exitCode, !changes.contains(where: { $0.name == "exitCode" }) {
            changes.append(Change(name: "exitCode", before: before.exitCode.map(String.init), after: after.exitCode.map(String.init)))
        }
        // The Swift tests list only those that didn't pass, and count them all.
        if [before, after].contains(where: { $0.counts.values.reduce(0, +) != $0.steps.count }) {
            for status in CanaryStatus.allCases.map(\.rawValue) where before.counts[status] != after.counts[status] {
                changes.append(Change(name: "counts.\(status)", before: before.counts[status].map(String.init),
                                      after: after.counts[status].map(String.init)))
            }
        }
        return changes
    }

    /// What was recorded about two runs and isn't the same.
    private struct Changes {
        var list: [Change] = []
        /// What belongs together, such as an engine's version and its files,
        /// is one change.
        var groups: Set<String> = []
        var unknown: [String] = []

        /// Whether some of it is part of a case as well.
        var explainsCase: Bool {
            list.contains { change in
                change.name == "backend" || ["engines.", "variables.", "bottle."].contains { change.name.hasPrefix($0) }
            }
        }

        /// A value that every run has, so one that is missing isn't known.
        mutating func compare(_ name: String, _ before: String?, _ after: String?, group: String? = nil) {
            if let before, let after {
                if before != after { change(name, before, after, group: group) }
            } else if before != after {
                unknown.append(name)
            }
        }

        mutating func change(_ name: String, _ before: String?, _ after: String?, group: String? = nil) {
            list.append(Change(name: name, before: before, after: after))
            groups.insert(group ?? name)
        }

        /// Something of a game's settings, which can hold a password.
        mutating func changeWithoutValues(_ name: String) {
            if !list.contains(where: { $0.name == name }) { change(name, nil, nil) }
        }

        mutating func compareEnvironment(_ before: CheckResult.Environment, _ after: CheckResult.Environment, ofGame isGame: Bool) {
            compare("fableVersion", before.fableVersion, after.fableVersion, group: "fable")
            compare("commit", before.commit, after.commit, group: "fable")
            if before.commit == nil, after.commit == nil { unknown.append("commit") }
            // The commit then isn't all of the source.
            if before.dirty != false || after.dirty != false, before.commit != nil || after.commit != nil { unknown.append("dirty") }
            compare("macOS", before.macOS, after.macOS)
            compare("mac", before.mac, after.mac)
            compare("swift", before.swift, after.swift)
            compare("backend", before.backend?.rawValue, after.backend?.rawValue)
            for id in Set(before.engines.keys).union(after.engines.keys).sorted() {
                let name = "engines.\(id)", old = before.engines[id], new = after.engines[id]
                if old == nil || new == nil, before.backend != after.backend {
                    // Another backend brings its own engine.
                    change("\(name).version", old?.version, new?.version, group: "backend")
                } else {
                    // The template is part of the engine it was copied into.
                    let group = id == Sikarugir11Manager.templateComponentID ? "engines.\(Sikarugir11Manager.engineComponentID)" : name
                    compare("\(name).version", old?.version, new?.version, group: group)
                    compare("\(name).filesID", old?.filesID, new?.filesID, group: group)
                }
            }
            compare("bottle.id", before.bottle?.id.uuidString, after.bottle?.id.uuidString, group: "bottle")
            compare("bottle.stateID", before.bottle?.stateID, after.bottle?.stateID, group: "bottle")
            compare("bottle.windows", before.bottle?.windows, after.bottle?.windows, group: "bottle")
            if isGame {
                // Whether a value changed, only the cases say.
                let names = [before, after].map { Set($0.variableNames ?? Array($0.variables.keys)) }
                for name in names[0].symmetricDifference(names[1]).sorted() { changeWithoutValues("variables.\(name)") }
                return
            }
            for name in Set(before.variables.keys).union(after.variables.keys).sorted()
            where before.variables[name] != after.variables[name] {
                change("variables.\(name)", before.variables[name], after.variables[name])
            }
        }

        mutating func compareCases(_ before: CheckCase, _ after: CheckCase) {
            func text(_ arguments: [String]?) -> String? { arguments?.joined(separator: " ") }
            compare("program.name", before.program.name, after.program.name)
            if before.program.arguments != after.program.arguments {
                change("program.arguments", text(before.program.arguments), text(after.program.arguments))
            }
            compare("program.expectedExitCode", before.program.expectedExitCode.map(String.init),
                    after.program.expectedExitCode.map(String.init))
            if let old = before.game, let new = after.game {
                compare("program.sha256", before.program.sha256, after.program.sha256, group: "bottle")
                compare("game.programPath", old.programPath, new.programPath)
                if old.arguments != new.arguments { changeWithoutValues("game.arguments") }
                let variables = [before, after].map { $0.environment ?? [:] }
                for name in Set(variables[0].keys).union(variables[1].keys).sorted() where variables[0][name] != variables[1][name] {
                    changeWithoutValues("variables.\(name)")
                }
                compare("game.inBottle", old.inBottle.map { "\($0)" }, new.inBottle.map { "\($0)" })
                compare("game.watchSeconds", old.watchSeconds.map { "\($0)" }, new.watchSeconds.map { "\($0)" })
            }
            compare("timeoutSeconds", before.timeoutSeconds.map { "\($0)" }, after.timeoutSeconds.map { "\($0)" })
        }
    }
}

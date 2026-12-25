import Foundation

/// The folder a run leaves in the lab: `results/RUNID`, with `result.json`,
/// the `case.json` that repeats it, and what the run printed.
enum ResultFolder {
    static let resultName = "result.json"
    static let caseName = "case.json"

    /// The result goes first: it has to be there whatever happens to the rest.
    /// The case is written as it is, or it wouldn't repeat the same run.
    static func save(
        _ result: CheckResult, case value: CheckCase, in folder: URL,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) throws {
        let text = String(decoding: try CheckFormat.encoder.encode(result), as: UTF8.self)
        try Data(CommandMode.shorteningHome(home, in: text).utf8)
            .write(to: folder.appending(path: resultName), options: .atomic)
        try CheckFormat.encoder.encode(value).write(to: folder.appending(path: caseName), options: .atomic)
    }

    /// The result file of a run in the lab, or the one at a path. A run ID is
    /// used only after it was read as one, so it can't lead out of the lab.
    static func file(_ runIDOrPath: String, lab: Lab?) throws -> URL {
        guard let id = UUID(uuidString: runIDOrPath) else { return URL(filePath: runIDOrPath) }
        guard let lab else {
            throw CommandMode.UsageError(code: "usage.needsLab", message: "a run ID needs --lab DIR, the lab it is in")
        }
        let file = lab.results.appending(path: "\(id.uuidString)/\(resultName)")
        guard FileAccess.of(file) != .missing else {
            throw CommandMode.Problem(code: "result.notFound", subject: id.uuidString,
                                      message: "There is no result of this run in the lab.")
        }
        return file
    }

    static func load(_ runIDOrPath: String, lab: Lab?) throws -> CheckResult {
        try load(file(runIDOrPath, lab: lab))
    }

    static func load(_ file: URL) throws -> CheckResult {
        do {
            let result = try CheckFormat.decoder.decode(CheckResult.self, from: try Data(contentsOf: file))
            guard result.format == "fable.result", result.schemaVersion == 1 else { throw CocoaError(.fileReadCorruptFile) }
            return result
        } catch {
            throw CommandMode.Problem(code: "result.unreadable", subject: file.path,
                                      message: "This isn't a result that this Fable can read.")
        }
    }

    /// The case beside a result, unless it was changed since the run.
    static func loadCase(of result: CheckResult, at file: URL) -> CheckCase? {
        guard let value = try? CaseFile.load(file.deletingLastPathComponent().appending(path: caseName)),
              let hash = try? CaseFile.sha256(value), hash == result.caseSHA256
        else { return nil }
        return value
    }

    /// Every run in the lab, oldest first, and the names of folders without a
    /// result that can be read: a run that is still going, or was killed.
    static func list(_ lab: Lab) -> (results: [CheckResult], unreadable: [String]) {
        guard FileAccess.of(lab.results) != .missing else { return ([], []) }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: lab.results.path) else {
            return ([], [lab.results.lastPathComponent])
        }
        var results: [CheckResult] = [], unreadable: [String] = []
        for name in names.sorted() where !name.hasPrefix(".") {
            if let result = try? load(lab.results.appending(path: "\(name)/\(resultName)")), result.runID.uuidString == name {
                results.append(result)
            } else {
                unreadable.append(name)
            }
        }
        return (results.sorted { $0.startedAt < $1.startedAt }, unreadable)
    }
}

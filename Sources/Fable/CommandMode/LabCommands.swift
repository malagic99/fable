import Foundation

@MainActor
enum LabCommands {
    /// What the engine test needs, and the default Wine, which makes bottles.
    private static let usual = [
        WineManager.componentID, SikarugirManager.componentID, Sikarugir11Manager.templateComponentID, Sikarugir11Manager.engineComponentID,
        DXMTManager.componentID, GPTKManager.componentID, DXVKManager.componentID,
    ]
    private static let known = usual + RuntimeIntegrity.engineComponentIDs.filter { !usual.contains($0) }

    static let all: [Command] = [
        Command(spec: CommandSpec(
            path: ["lab", "create"], summary: "Make a lab and copy the installed engines into it",
            arguments: [.init(name: "--engines", kind: .option, value: "ID,ID",
                              help: "Which engines to copy. Without it: \(usual.joined(separator: ", ")), where installed. A lab that is already there gets the ones it lacks")],
            effect: .writesLab, needsLab: true, createsLab: true, readsRealData: true,
            example: ["lab", "create", "--lab", ".build/fable-lab"]), run: create),
        Command(spec: CommandSpec(
            path: ["lab", "show"], summary: "The lab's engines, which of their files were changed, and its runs",
            needsLab: true, example: ["lab", "show", "--lab", ".build/fable-lab"]), run: show),
        Command(spec: CommandSpec(
            path: ["lab", "clean"], summary: "Stop and remove what a killed run left behind; finished results stay",
            effect: .writesLab, needsLab: true, example: ["lab", "clean", "--lab", ".build/fable-lab"]), run: clean),
        Command(spec: CommandSpec(
            path: ["lab", "delete"], summary: "Clean the lab, then remove it",
            effect: .writesLab, needsLab: true, example: ["lab", "delete", "--lab", ".build/fable-lab"]), run: delete),
    ]

    private struct EngineInfo: Encodable {
        let component: String
        let version: String
        /// When it was copied. Left out for one that was put there later.
        var originalFilesID: String?
        /// Whether the copy was what the engine's own record says.
        var matchedRecord: Bool?
        /// Now. Left out when it is gone, and by `create`, which doesn't look.
        var filesID: String?
        /// Since it was copied.
        var changed: Bool?
        /// For one that was changed: which files.
        var differences: Differences?
        /// Why `differences` is left out: "noRecord" or "recordUnreadable".
        var differencesUnknown: String?
    }

    /// Paths start in the engine's own folder.
    private struct Differences: Encodable {
        struct Files: Encodable {
            let count: Int
            /// The first 20.
            let names: [String]

            init(_ all: [String]) {
                count = all.count
                names = Array(all.sorted().prefix(20))
            }
        }

        let changed: Files
        let missing: Files
        let added: Files

        init(_ report: RuntimeIntegrity.Report) {
            changed = Files(report.modified + report.relinked)
            missing = Files(report.missing)
            added = Files(report.added)
        }
    }

    private struct LabInfo: Encodable {
        let folder: String
        let createdAt: Date
        let fableVersion: String
        var engines: [EngineInfo]
        /// Left out when it can't be told.
        var runActive: Bool?
        var results: Int?

        init(_ lab: Lab, _ record: Lab.Record) {
            folder = lab.root.path
            createdAt = record.createdAt
            fableVersion = record.fableVersion
            engines = record.engines.flatMap { component, versions in
                versions.map {
                    EngineInfo(component: component, version: $0, originalFilesID: $1.filesID, matchedRecord: $1.matchesRecord)
                }
            }.sorted { ($0.component, $0.version) < ($1.component, $1.version) }
        }
    }

    private struct RemovedInfo: Encodable {
        let folder: String
        /// Runs that were killed, or kept with --keep.
        let removedRuns: [String]
        /// Killed before they had a result. `delete` removes every result.
        var removedResults: [String]?
        /// Bottles whose `bottle create` was killed. `delete` removes every one.
        var removedBottles: [String]?
        /// Engines whose copying was killed.
        var removedEngines: [String]?
    }

    private static func create(_ mode: CommandMode, _ arguments: ParsedArguments) async throws -> CommandMode.Finding {
        guard let place = arguments.lab else { throw LabError.notALab }
        // Where the app has its engines. `mode.folder` is the new lab's.
        let source = AppPaths.usualApplicationSupport
        let ids = try chosenEngines(arguments.options["--engines"], in: source)
        do {
            // winetricks leaves a cut-off download where a whole one would be.
            // That must not keep the engines out of a lab.
            let lab = try await Lab.make(
                at: place, copying: ids, optional: arguments.options["--engines"] == nil ? [DXVKManager.componentID] : [],
                from: source, stop: mode.stop, progress: mode.progress)
            return try made(lab)
        } catch let incomplete as Lab.Incomplete {
            return try made(incomplete.lab, without: incomplete.problems)
        } catch is CancellationError {
            return CommandMode.Finding(problems: [CommandMode.Problem(
                code: StepCode.runInterrupted.rawValue, message: "Stopped before every engine was copied.")], exitCode: .notJudged)
        }
    }

    private static func made(_ lab: Lab, without failed: [CommandMode.Problem] = []) throws -> CommandMode.Finding {
        let info = LabInfo(lab, try lab.record())
        return CommandMode.Finding(data: info, problems: failed + info.engines.filter { $0.matchedRecord == false }.map {
            CommandMode.Problem(
                code: "engine.changed", subject: "\($0.component) \($0.version)",
                message: "The lab was made, but this engine's files aren't the ones in its record. “engines verify” names them.")
        })
    }

    private static func chosenEngines(_ list: String?, in source: URL) throws -> [String] {
        guard let list else { return usual }
        let ids = list.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        for id in ids {
            guard known.contains(id) else {
                throw CommandMode.UsageError(message: "“\(id)” isn't an engine. Allowed: \(known.joined(separator: ", "))")
            }
            guard try !Lab.copyableVersions(of: id, in: source).isEmpty else {
                throw CommandMode.Problem(
                    code: StepCode.engineNotInstalled.rawValue, subject: id, message: id == DXVKManager.componentID
                        ? "Fable has no copy of DXVK, so no lab was made. It downloads one when DXVK is first put into a bottle."
                        : "This engine isn't installed, so no lab was made.")
            }
        }
        return ids
    }

    private static func show(_ mode: CommandMode, _ arguments: ParsedArguments) async throws -> CommandMode.Finding {
        guard let lab = mode.lab else { throw LabError.notALab }
        var info = LabInfo(lab, try lab.record())
        // And what was put there since.
        for engine in try known.flatMap({ try Lab.finishedVersions(of: $0, in: lab.data) })
        where !info.engines.contains(where: { $0.component == engine.component && $0.version == engine.version }) {
            info.engines.append(EngineInfo(component: engine.component, version: engine.version))
        }
        info.engines = try await Task.detached { [engines = info.engines] in
            try engines.map { engine in
                var engine = engine
                let folder = lab.place(of: engine.component, engine.version)
                let now = Lab.kind(of: folder) == nil ? nil : try RuntimeManifest(version: engine.version, filesAt: folder)
                engine.filesID = now?.id
                engine.changed = engine.originalFilesID.map { $0 != engine.filesID }
                // With the whole engine gone, all its files are missing.
                if engine.changed == true { compare(&engine, now?.entries ?? [:], in: lab) }
                return engine
            }
        }.value
        info.runActive = lab.isInUse
        info.results = try names(in: lab.results).filter { UUID(uuidString: $0) != nil }.count
        return CommandMode.Finding(data: info)
    }

    private nonisolated static func compare(_ engine: inout EngineInfo, _ now: [String: RuntimeManifest.Entry], in lab: Lab) {
        do {
            let copied = try lab.files(of: engine.component, engine.version)
            // Programs in the lab can write to it, too.
            guard copied.id == engine.originalFilesID else { throw CocoaError(.fileReadCorruptFile) }
            engine.differences = Differences(RuntimeIntegrity.compare(manifest: copied, disk: now))
        } catch CocoaError.fileReadNoSuchFile {
            // The lab is older than these records.
            engine.differencesUnknown = "noRecord"
        } catch {
            engine.differencesUnknown = "recordUnreadable"
        }
    }

    private static func clean(_ mode: CommandMode, _ arguments: ParsedArguments) async throws -> CommandMode.Finding {
        guard let lab = mode.lab else { throw LabError.notALab }
        let removed = try await lab.exclusively {
            let runs = try await removeRuns(in: lab, mode)
            let bottles = try await LabBottles(lab: lab, runtime: try mode.engineRuntime()).removeUnfinished()
            let results = try removeUnfinishedResults(in: lab)
            return RemovedInfo(folder: lab.root.path, removedRuns: runs, removedResults: results, removedBottles: bottles,
                               removedEngines: try await Task.detached { try lab.removeUnfinishedCopies() }.value)
        }
        return CommandMode.Finding(data: removed)
    }

    private static func delete(_ mode: CommandMode, _ arguments: ParsedArguments) async throws -> CommandMode.Finding {
        guard let lab = mode.lab, let given = arguments.lab else { throw LabError.notALab }
        // Deleting what a link leads to would surprise whoever sees a link.
        guard Lab.kind(of: given) == S_IFDIR else {
            throw LabError.notAllowed("This is a link to a lab. To delete the lab, give its own folder.")
        }
        let runs = try await lab.exclusively {
            let runs = try await removeRuns(in: lab, mode)
            try await LabBottles(lab: lab, runtime: try mode.engineRuntime()).stopAll()
            try await Task.detached { try lab.remove() }.value
            return runs
        }
        return CommandMode.Finding(data: RemovedInfo(folder: lab.root.path, removedRuns: runs))
    }

    /// Stops what still runs in the lab and removes its throwaway folders.
    private static func removeRuns(in lab: Lab, _ mode: CommandMode) async throws -> [String] {
        let runs = try folders(in: lab.work)
        guard !runs.isEmpty else { return [] }
        await EngineProbe.stopLeftovers(in: lab.work, on: try mode.engineRuntime())
        if let left = try folders(in: lab.work).first {
            // Its Wine may still run, so its files stay too.
            throw CommandMode.Problem(
                code: "lab.leftovers", subject: "work/\(left)", message: "This couldn't be stopped and removed. If the engine's files were changed, restore them first. Then try again, or remove it by hand.")
        }
        return runs
    }

    /// Removes the folders of runs that were killed before they had a result.
    /// Only while holding the lab's lock: a run that is going has none yet.
    private static func removeUnfinishedResults(in lab: Lab) throws -> [String] {
        let unfinished = try folders(in: lab.results).filter {
            UUID(uuidString: $0) != nil && Lab.kind(of: lab.results.appending(path: "\($0)/\(ResultFolder.resultName)")) == nil
        }
        for name in unfinished {
            do { try FileManager.default.removeItem(at: lab.results.appending(path: name)) } catch {
                throw CommandMode.Problem(
                    code: "lab.leftovers", subject: "results/\(name)", message: "This couldn't be removed: \(error.localizedDescription)")
            }
        }
        return unfinished
    }

    /// The folders of runs in `work` or `results`. A file or a link that
    /// someone put there isn't a run's.
    private static func folders(in folder: URL) throws -> [String] {
        try names(in: folder).filter { Lab.kind(of: folder.appending(path: $0)) == S_IFDIR }
    }

    /// What is in one of the lab's own folders, which mustn't be a link: it
    /// would lead to files that aren't the lab's.
    private static func names(in folder: URL) throws -> [String] {
        guard let kind = Lab.kind(of: folder) else { return [] }
        guard kind == S_IFDIR else {
            throw CommandMode.Problem(code: "lab.damaged", subject: folder.lastPathComponent, message: "This isn't a folder of the lab's own.")
        }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }
}

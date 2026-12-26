import Darwin
import Foundation

/// The commands. What they print is made of its own small types, never of
/// `Bottle`, `Game` or the settings: those hold keys, launch arguments and
/// environment values, and printing them would freeze how Fable stores things.
extension CommandMode {

    // MARK: version

    struct VersionInfo: Encodable {
        let version: String
        var build: String?
        var commit: String?
        var builtFromChangedSource: Bool?
        let macOS: String
        let mac: String
        /// Left out when it can't be told.
        var fableIsOpen: Bool?
    }

    func version() -> Finding {
        let build = BuildInfo.current
        return Finding(data: VersionInfo(
            version: Self.fableVersion, build: build?.build, commit: build?.commit,
            builtFromChangedSource: build?.dirty,
            macOS: ProcessInfo.processInfo.operatingSystemVersionString,
            mac: HardwareProfile.current.summary, fableIsOpen: fableIsOpen()))
    }

    /// From the process id in the lock file. Trying the lock instead would
    /// hold it for a moment, and a Fable starting just then would quit.
    private func fableIsOpen() -> Bool? {
        let file = folder.appending(path: AppInstanceLock.filename)
        switch (FileAccess.of(folder), FileAccess.of(file)) {
        case (.blocked, _), (_, .blocked): return nil
        case (_, .missing): return false
        default: break
        }
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0
        else { return nil }
        // Another program may have the number by now.
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0 else { return false }
        return (String(decoding: path.prefix(Int(length)), as: UTF8.self) as NSString)
            .lastPathComponent.hasPrefix("Fable")
    }

    // MARK: bottles

    struct EngineUse: Encodable {
        let component: String
        let version: String
        /// Set up in full. Left out when the engines can't be read.
        var installed: Bool?
    }

    struct LastLaunch: Encodable {
        let backend: String
        let versions: [String: String]
        let date: Date
    }

    struct BottleInfo: Encodable {
        let id: UUID
        let name: String
        let status: String
        let windowsVersion: String
        let createdAt: Date
        let backend: String
        let gameCount: Int
        /// "pinned" or "followNewest"; left out before the first launch.
        var enginePolicy: String?
        let pinnedEngines: [EngineUse]
        var lastLaunch: LastLaunch?
    }

    func bottlesList() -> Finding {
        let (bottles, problems) = readBottles()
        return Finding(data: bottles.map(describe), problems: unique(problems + bottles.flatMap { engineProblems(of: $0) }))
    }

    func describe(_ bottle: Bottle) -> BottleInfo {
        BottleInfo(
            id: bottle.id, name: bottle.name, status: bottle.status.rawValue,
            windowsVersion: bottle.unknownWindowsVersion ?? bottle.windowsVersion.rawValue, createdAt: bottle.createdAt,
            backend: bottle.unknownBackend ?? bottle.graphicsBackend.rawValue, gameCount: bottle.games.count,
            enginePolicy: bottle.runtime?.policy.rawValue, pinnedEngines: pins(of: bottle),
            lastLaunch: bottle.runtime?.lastLaunch.map {
                LastLaunch(backend: $0.backend.rawValue, versions: $0.versions, date: $0.date)
            })
    }

    var components: ComponentManager {
        ComponentManager(
            componentsDirectory: folder.appending(path: "Components", directoryHint: .isDirectory),
            downloadsDirectory: folder.appending(path: "Downloads", directoryHint: .isDirectory))
    }

    private enum EngineState { case missing, incomplete, complete, unknown }

    private struct EngineFolder {
        /// Links included: a bottle pinned to one runs it.
        var versions: [String] = []
        /// There, but macOS won't open them.
        var blocked: [String] = []
        /// What the app takes for the newest.
        var newest: String?
    }

    /// The versions of an engine on disk; nil when macOS won't show them.
    private func engineFolder(_ component: String) -> EngineFolder? {
        let place = components.componentsDirectory.appending(path: component, directoryHint: .isDirectory)
        guard FileAccess.of(place) != .blocked else { return nil }
        var result = EngineFolder(newest: VersionCompare.newest(components.installedVersions(for: component)))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: place.path))?.sorted() ?? [] where !name.hasPrefix(".") {
            var isFolder: ObjCBool = false
            let version = place.appending(path: name)
            if FileAccess.of(version) == .blocked {
                result.blocked.append(name)
            } else if FileManager.default.fileExists(atPath: version.path, isDirectory: &isFolder), isFolder.boolValue {
                result.versions.append(name)
            }
        }
        return result
    }

    private func state(of component: String, _ version: String) -> EngineState {
        guard let folder = engineFolder(component), !folder.blocked.contains(version) else { return .unknown }
        guard folder.versions.contains(version), let root = components.installedDirectory(for: component, version: version)
        else { return .missing }
        return RuntimeIntegrity.isFullyAssembled(componentID: component, root: root) ? .complete : .incomplete
    }

    private static func unreadableEngines(_ component: String) -> Problem {
        Problem(code: "engines.unreadableFolder", subject: component,
                message: "This engine's folder can't be opened, so nothing is known about it.")
    }

    private func pins(of bottle: Bottle) -> [EngineUse] {
        bottle.enginePins.sorted { $0.key < $1.key }.map {
            let state = state(of: $0.key, $0.value)
            return EngineUse(component: $0.key, version: $0.value, installed: state == .unknown ? nil : state == .complete)
        }
    }

    /// Set to a graphics engine only another version of Fable knows, so
    /// nothing starts: `game`'s own choice, or the bottle's.
    static func unknownBackend(of bottle: Bottle, game: Game? = nil) -> Problem? {
        guard let name = game.map({ bottle.unknownBackend(for: $0) }) ?? bottle.unknownBackend else { return nil }
        let own = game.flatMap { $0.unknownBackend == nil ? nil : $0 }
        return Problem(
            code: "backend.unknown", subject: (own?.id ?? bottle.id).uuidString,
            message: "“\(own?.name ?? bottle.name)” is set to the graphics engine \(name), which this version of Fable doesn't know.")
    }

    private func engineProblems(of bottle: Bottle, game: Game? = nil) -> [Problem] {
        [Self.unknownBackend(of: bottle, game: game)].compactMap { $0 } + pinProblems(of: bottle)
    }

    /// Fable can't start such a bottle on the engine it is meant to use.
    private func pinProblems(of bottle: Bottle) -> [Problem] {
        guard !bottle.engineRecordIsUnreadable else {
            return [Problem(code: "engine.recordUnreadable", subject: bottle.id.uuidString,
                            message: "Which engine “\(bottle.name)” is pinned to can't be read, so Fable asks before it runs anything there.")]
        }
        return bottle.enginePins.sorted { $0.key < $1.key }.compactMap { component, version in
            let pinned = "“\(bottle.name)” is pinned to \(component) \(version), which"
            return switch state(of: component, version) {
            case .complete: nil
            case .missing:
                Problem(code: "engine.pinnedMissing", subject: bottle.id.uuidString, message: "\(pinned) isn't installed.")
            case .incomplete:
                Problem(code: "engine.pinnedIncomplete", subject: bottle.id.uuidString, message: "\(pinned) wasn't set up completely.")
            case .unknown: Self.unreadableEngines(engineFolder(component) == nil ? component : "\(component) \(version)")
            }
        }
    }

    private func unique(_ problems: [Problem]) -> [Problem] {
        problems.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private func readBottles() -> ([Bottle], [Problem]) {
        let found = BottleFolder.read(folder.appending(path: "Bottles", directoryHint: .isDirectory))
        var problems = found.unreadable.map {
            Problem(code: "bottle.\($0.reason.rawValue)", subject: $0.folder,
                    message: "This bottle folder was left out: \($0.reason.text).")
        }
        if found.couldNotList {
            problems.append(Problem(code: "bottles.unreadableFolder", message: "The bottles folder can't be opened."))
        }
        return (found.bottles, problems)
    }

    // MARK: games

    struct GameInfo: Encodable {
        let id: UUID
        let name: String
        let bottleID: UUID
        let bottleName: String
        let backend: String
        /// "game" when the game has its own choice, else "bottle".
        let backendSetBy: String
        /// Inside the bottle's C: drive.
        let executable: String
        /// Whether the program that starts it is on disk. Left out when its
        /// folder can't be opened.
        var executableFound: Bool?
        var steamAppID: Int?
        /// `GameConfidence`: verified, caveat, limited, blocked, played,
        /// engineChecked or unknown.
        let label: String
        /// Left out when the running programs can't be read.
        var running: Bool?
    }

    struct EvidenceInfo: Encodable {
        let code: String
        var recipe: String?
        /// "builtIn", or "imported" from a file someone shared, which Fable
        /// hasn't checked.
        var recipeSource: String?
        var testedBackend: String?
        /// Of a recipe that isn't confirmed.
        var suggestedBackend: String?
        var engine: String?
        var seconds: Double?
        var secondsOnOtherEngines: Double?
        var date: Date?
        var failedStep: String?
        var crashed: Bool?
        var note: String?
    }

    struct GameDetail: Encodable {
        let game: GameInfo
        let evidence: EvidenceInfo
        /// The engine it runs on in this bottle, when one is recorded.
        var engine: String?
        let pinnedEngines: [EngineUse]
        let controllerMode: String
        /// On any engine.
        let secondsPlayed: Double
        /// What of it counts for the label: on the engine it runs on now. All
        /// of it when Fable didn't record which engine that was.
        let secondsOnThisEngine: Double
        var lastPlayedAt: Date?
        /// Backend to what the crash looked like there.
        let crashes: [String: String]
        /// Names only, never values: they can hold keys and passwords.
        let environmentNames: [String]
        let hasLaunchArguments: Bool
    }

    /// What labels are made from, read once per command.
    private struct Library {
        var bottles: [Bottle]
        var problems: [Problem]
        let stats: [UUID: GameStatsStore.Stats]
        let recipes: UserRecipeStore
        let quirks: QuirkService
        let tests: [String: CanaryResult]
        /// nil when they can't be read.
        let commands: [String]?
    }

    private func readLibrary() -> Library {
        var (bottles, problems) = readBottles()
        let stats = decode([UUID: GameStatsStore.Stats].self, "game-stats.json", &problems)
        let tests = decode([String: CanaryResult].self, "canary-results.json", &problems)
        let antiCheat = antiCheat()
        if antiCheat == nil {
            problems.append(Problem(code: "antiCheat.unreadable", message: "The anti-cheat list can't be read, so labels don't take it into account."))
        }
        let commands = runningCommands()
        if commands.isEmpty {
            problems.append(Problem(code: "programs.unreadable", message: "The running programs can't be read."))
        }
        problems += recipeProblems()
        return Library(
            bottles: bottles, problems: problems, stats: stats ?? [:],
            recipes: UserRecipeStore(directory: folder.appending(path: "Recipes", directoryHint: .isDirectory)),
            quirks: QuirkService(antiCheat: antiCheat), tests: tests ?? [:],
            commands: commands.isEmpty ? nil : commands)
    }

    /// The recipe store skips what it can't read, and a label can rest on it.
    private func recipeProblems() -> [Problem] {
        let recipes = folder.appending(path: "Recipes", directoryHint: .isDirectory)
        guard let files = try? FileManager.default.contentsOfDirectory(at: recipes, includingPropertiesForKeys: nil) else {
            return FileAccess.of(recipes) == .missing ? [] : [Problem(
                code: "recipes.unreadableFolder", message: "The recipes folder can't be opened, so labels don't take it into account.")]
        }
        return files.filter { $0.pathExtension == "fablerecipe" }.compactMap { file in
            if let data = try? Data(contentsOf: file), (try? JSONDecoder().decode(RecipeDocument.self, from: data)) != nil { return nil }
            return Problem(code: "recipe.unreadable", subject: file.lastPathComponent,
                           message: "This recipe can't be read, so labels don't take it into account.")
        }
    }

    /// nil when there is no such file. One that can't be read is a problem,
    /// not an empty answer.
    private func decode<T: Decodable>(_ type: T.Type, _ name: String, _ problems: inout [Problem]) -> T? {
        let file = folder.appending(path: name)
        guard FileAccess.of(file) != .missing else { return nil }
        // Fable writes play time with plain dates and test results with ISO ones.
        // Plain ones first: play time read with the others only loses its dates.
        for strategy in [JSONDecoder.DateDecodingStrategy.deferredToDate, .iso8601] {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = strategy
            if let data = try? Data(contentsOf: file), let value = try? decoder.decode(type, from: data) { return value }
        }
        problems.append(Problem(code: "file.unreadable", subject: name, message: "\(name) can't be read, so what it holds is missing here."))
        return nil
    }

    func gamesList(inBottle wanted: String?) -> Finding {
        var library = readLibrary()
        if let wanted {
            library.bottles = library.bottles.filter {
                $0.id.uuidString.caseInsensitiveCompare(wanted) == .orderedSame
                    || $0.name.caseInsensitiveCompare(wanted) == .orderedSame
            }
            guard !library.bottles.isEmpty else {
                return Finding(problems: library.problems + [Problem(
                    code: "bottle.notFound", subject: wanted, message: "No bottle has this id or name. “bottles list\(inLab)” shows them.")])
            }
        }
        let games = library.bottles.flatMap { bottle in bottle.games.map { describe($0, in: bottle, library) } }
        let unreadable = library.bottles.flatMap { bottle in
            bottle.games.flatMap { fileProblems(of: $0, in: bottle) }
        }.filter { $0.code == "game.filesUnreadable" }
        return Finding(data: games, problems: library.problems + unreadable)
    }

    private func assessment(_ game: Game, in bottle: Bottle, _ library: Library) -> GameConfidence.Assessment {
        GameConfidence.assessment(
            game, in: bottle, recipes: library.recipes, quirks: library.quirks, stats: library.stats[game.id],
            bottles: folder.appending(path: "Bottles", directoryHint: .isDirectory),
            engineTest: { library.tests[CanaryStore.key(backend: $0, engineKey: $1)] })
    }

    private func describe(_ game: Game, in bottle: Bottle, _ library: Library) -> GameInfo {
        let files = FileAccess.of(executable(of: game, in: bottle))
        return GameInfo(
            id: game.id, name: game.name, bottleID: bottle.id, bottleName: bottle.name,
            backend: bottle.unknownBackend(for: game) ?? (game.graphicsBackend ?? bottle.graphicsBackend).rawValue,
            backendSetBy: game.graphicsBackend == nil && game.unknownBackend == nil ? "bottle" : "game",
            executable: game.executablePath, executableFound: files == .blocked ? nil : files == .readable,
            steamAppID: game.storeAppID ?? game.steamAppID,
            label: String(describing: assessment(game, in: bottle, library).confidence),
            running: library.commands.map {
                ProcessActivity.isRunning(commands: $0, bottle: bottle.id, executablePath: game.executablePath)
            })
    }

    private func executable(of game: Game, in bottle: Bottle) -> URL {
        folder.appending(path: "Bottles/\(bottle.id.uuidString)/prefix/drive_c")
            .appending(path: game.executablePath.replacingOccurrences(of: "\\", with: "/"))
    }

    private func fileProblems(of game: Game, in bottle: Bottle) -> [Problem] {
        switch FileAccess.of(executable(of: game, in: bottle)) {
        case .readable: []
        case .missing: [Problem(code: "game.filesMissing", subject: game.id.uuidString,
                                message: "The program that starts “\(game.name)” isn't on disk.")]
        case .blocked: [Self.unreadableFiles(game)]
        }
    }

    private static func unreadableFiles(_ game: Game) -> Problem {
        Problem(code: "game.filesUnreadable", subject: game.id.uuidString,
                message: "The files of “\(game.name)” can't be opened, so whether they are all there isn't known.")
    }

    /// For hints: a lab's games are listed only with this.
    private var inLab: String { lab == nil ? "" : " --lab DIR" }

    private func gameNotFound(_ id: UUID) -> Problem {
        Problem(code: "game.notFound", subject: id.uuidString, message: "No game has this id. “games list\(inLab)” shows them.")
    }

    /// `body` for the game with this id, or with this name when only one has it.
    func forGame(_ wanted: String, _ body: (UUID) -> Finding) -> Finding {
        if let id = UUID(uuidString: wanted) { return body(id) }
        let (bottles, problems) = readBottles()
        let named = bottles.flatMap { bottle in
            bottle.games.filter { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }.map { (id: $0.id, bottle: bottle.name) }
        }
        guard let id = named.first?.id else {
            // Nothing could be looked at.
            if problems.contains(where: { $0.code == "bottles.unreadableFolder" }) { return Finding(problems: problems) }
            return Finding(problems: problems + [Problem(
                code: "game.notFound", subject: wanted, message: "No game has this id or name. “games list\(inLab)” shows them.")])
        }
        guard named.allSatisfy({ $0.id == id }) else {
            let ids = named.map { "\($0.id.uuidString) in “\($0.bottle)”" }.joined(separator: ", ")
            return Finding(problems: problems + [Problem(
                code: "game.ambiguous", subject: wanted, message: "\(named.count) games have this name. Give the id of one: \(ids)")])
        }
        return body(id)
    }

    func gameShow(_ id: UUID) -> Finding {
        let library = readLibrary()
        let matches = library.bottles.flatMap { bottle in bottle.games.filter { $0.id == id }.map { (bottle, $0) } }
        guard let (bottle, game) = matches.first else {
            return Finding(problems: library.problems + [gameNotFound(id)])
        }
        var problems = library.problems + fileProblems(of: game, in: bottle) + engineProblems(of: bottle, game: game)
        if matches.count > 1 {
            // An old copied bottle. Opening Fable gives the copies new ids.
            problems.append(Problem(code: "game.duplicateID", subject: id.uuidString,
                                    message: "\(matches.count) bottles hold a game with this id. This is the oldest one's."))
        }
        let stats = library.stats[id]
        let backend = game.graphicsBackend ?? bottle.graphicsBackend
        return Finding(data: GameDetail(
            game: describe(game, in: bottle, library),
            evidence: describe(assessment(game, in: bottle, library).evidence,
                               imported: library.recipes.recipe(forExecutablePath: game.executablePath) != nil),
            engine: bottle.runtime?.engineKey(for: backend), pinnedEngines: pins(of: bottle),
            controllerMode: game.controllerMode.rawValue,
            secondsPlayed: stats?.totalSeconds ?? 0,
            secondsOnThisEngine: stats?.evidenceSeconds(onEngine: bottle.runtime?.engineKey(for: backend), backend: backend) ?? 0,
            lastPlayedAt: stats?.lastPlayedAt,
            crashes: stats?.crashSignatures ?? [:],
            environmentNames: game.environment.keys.sorted(),
            hasLaunchArguments: !game.arguments.trimmingCharacters(in: .whitespaces).isEmpty), problems: problems)
    }

    private func describe(_ evidence: GameConfidence.Evidence, imported: Bool) -> EvidenceInfo {
        switch evidence {
        case .blocker(let title):
            return EvidenceInfo(code: "blocker", note: title)
        case .caveat(let title):
            return EvidenceInfo(code: "caveat", note: title)
        case .recipe(let name, let backend):
            return EvidenceInfo(code: "recipe", recipe: name, recipeSource: "builtIn", testedBackend: backend.rawValue)
        case .recipeForOtherBackend(let tested, _):
            return EvidenceInfo(code: "recipeForOtherBackend", recipeSource: "builtIn", testedBackend: tested.rawValue)
        case .unconfirmedRecipe(let name, let backend):
            return EvidenceInfo(code: "unconfirmedRecipe", recipe: name, recipeSource: imported ? "imported" : "builtIn",
                                suggestedBackend: backend.rawValue)
        case .played(let seconds, let engine):
            return EvidenceInfo(code: "played", engine: engine, seconds: seconds)
        case .playedBeforeUpdate(let seconds, let engine):
            return EvidenceInfo(code: "playedBeforeUpdate", engine: engine, seconds: seconds)
        case .crashedSinceUpdate:
            return EvidenceInfo(code: "crashedSinceUpdate", crashed: true)
        case .engineChecked(let engine, let date):
            return EvidenceInfo(code: "engineChecked", engine: engine, date: date)
        case .engineTestFailed(let step):
            return EvidenceInfo(code: "engineTestFailed", failedStep: step.rawValue)
        case .none(let here, let elsewhere, let crashed):
            return EvidenceInfo(code: "none", seconds: here, secondsOnOtherEngines: elsewhere, crashed: crashed)
        }
    }

    // MARK: engines

    struct EngineInfo: Encodable {
        let component: String
        let version: String
        /// The highest version on disk. Without a pin, most backends run it;
        /// Sikarugir 11 and DXMT run the version this Fable was made for.
        let newest: Bool
        /// False when setting it up was cut short.
        let complete: Bool
        /// "installed": recorded by Fable as it installed the engine.
        /// "adopted": recorded later, from what was already there. Left out
        /// when there is no record.
        var record: String?
        var recordedAt: Date?
        let pinnedByBottles: [UUID]
    }

    func enginesList() -> Finding {
        var (bottles, problems) = readBottles()
        problems += bottles.flatMap(pinProblems)
        // The last two are set up without a record of their files.
        let components = RuntimeIntegrity.engineComponentIDs + [Sikarugir11Manager.templateComponentID, DXMTManager.componentID]
        let engines = components.flatMap { component -> [EngineInfo] in
            guard let folder = engineFolder(component) else {
                problems.append(Self.unreadableEngines(component))
                return []
            }
            problems += folder.blocked.map { Self.unreadableEngines("\(component) \($0)") }
            return folder.versions.compactMap { version in
                guard let root = self.components.installedDirectory(for: component, version: version) else { return nil }
                let manifest = try? RuntimeIntegrity.load(root: root)
                if manifest == nil, RuntimeIntegrity.hasManifest(root: root) {
                    problems.append(Problem(code: "engine.unreadableRecord", subject: "\(component) \(version)",
                                            message: "The record of this engine's files can't be read."))
                }
                let complete = component == DXMTManager.componentID
                    ? DXMTManager.isAssembled(root) : RuntimeIntegrity.isFullyAssembled(componentID: component, root: root)
                if !complete {
                    problems.append(Problem(code: "engine.incomplete", subject: "\(component) \(version)",
                                            message: "This engine wasn't set up completely."))
                }
                return EngineInfo(
                    component: component, version: version, newest: version == folder.newest, complete: complete,
                    record: manifest?.origin.rawValue, recordedAt: manifest?.createdAt,
                    pinnedByBottles: bottles.filter { $0.enginePins[component] == version }.map(\.id))
            }
        }
        return Finding(data: engines, problems: unique(problems))
    }

    struct EngineCheck: Encodable {
        let component: String
        let version: String
        /// "intact", "changed", or "notChecked" with the reason in `problems`.
        let state: String
        var record: String?
        var recordedAt: Date?
        var recordID: String?
        var checkedFiles: Int?
        var missing: [String]?
        var modified: [String]?
        var relinked: [String]?
        var added: [String]?
    }

    /// Hashes the whole engine, a few hundred MB.
    func enginesVerify(_ component: String, version wanted: String?) -> Finding {
        guard let folder = engineFolder(component) else {
            return Finding(problems: [Self.unreadableEngines(component)])
        }
        // With one blocked, the newest that can be read may not be the newest.
        if let blocked = folder.blocked.first(where: { wanted == nil || $0 == wanted }) {
            return Finding(problems: [Self.unreadableEngines("\(component) \(blocked)")])
        }
        guard let version = wanted ?? folder.newest, folder.versions.contains(version),
              let root = components.installedDirectory(for: component, version: version)
        else {
            return Finding(problems: [Problem(
                code: "engine.notInstalled", subject: [component, wanted].compactMap { $0 }.joined(separator: " "),
                message: "This engine isn't installed.")])
        }
        let subject = "\(component) \(version)"
        do {
            let report = try RuntimeIntegrity.verify(root: root.resolvingSymlinksInPath())
            let check = EngineCheck(
                component: component, version: version, state: report.isIntact ? "intact" : "changed",
                record: report.origin.rawValue, recordedAt: report.recordedAt, recordID: report.manifestID,
                checkedFiles: report.checkedFiles, missing: report.missing, modified: report.modified,
                relinked: report.relinked, added: report.added)
            return Finding(data: check, problems: report.isIntact ? [] : [Problem(
                code: "engine.changed", subject: subject,
                message: "\(report.differenceCount) files differ from the engine's record.")])
        } catch {
            // Not checked is never reported as fine.
            let problem = switch error {
            case RuntimeIntegrity.IntegrityError.noManifest:
                Problem(code: "engine.noRecord", subject: subject,
                        message: "There is no record of this engine's files to compare with.")
            case RuntimeIntegrity.IntegrityError.unreadableManifest:
                Problem(code: "engine.unreadableRecord", subject: subject,
                        message: "The record of this engine's files can't be read.")
            default:
                Problem(code: "engine.checkFailed", subject: subject, message: error.localizedDescription)
            }
            return Finding(data: EngineCheck(component: component, version: version, state: "notChecked"),
                           problems: [problem])
        }
    }

    // MARK: engine tests

    struct StepInfo: Encodable {
        let id: String
        let status: String
        var detail: String?
    }

    struct EngineTestInfo: Encodable {
        let backend: String
        var engine: String?
        var recordID: String?
        let date: Date
        let durationSeconds: Double
        let steps: [StepInfo]
        let allPassed: Bool
        /// It got as far as showing a frame in a window.
        let provesRuntime: Bool
        var fableVersion: String?
    }

    struct BenchmarkInfo: Encodable {
        struct Phase: Encodable {
            let id: String
            let frames: Int
            let medianMs: Double
            let averageMs: Double
            let p99Ms: Double
        }

        let backend: String
        var engine: String?
        var recordID: String?
        let date: Date
        /// Only results with the same scene can be compared.
        var scene: String?
        let phases: [Phase]
        let framePresented: String
        var failure: String?
        var mac: String?
        var fableVersion: String?
    }

    struct TestResults: Encodable {
        let engineTests: [EngineTestInfo]
        let benchmarks: [BenchmarkInfo]
    }

    /// Failed tests are data here, not problems: this lists what was saved.
    func enginesTests() -> Finding {
        var problems: [Problem] = []
        let tests = decode([String: CanaryResult].self, "canary-results.json", &problems) ?? [:]
        let benchmarks = decode([String: BenchmarkResult].self, "benchmark-results.json", &problems) ?? [:]
        return Finding(data: TestResults(
            engineTests: tests.sorted { $0.key < $1.key }.map(\.value).map { test in
                EngineTestInfo(
                    backend: test.backend.rawValue, engine: test.engineKey, recordID: test.manifestID,
                    date: test.date, durationSeconds: test.durationSeconds,
                    steps: test.rungs.map { StepInfo(id: $0.id.rawValue, status: $0.status.rawValue, detail: $0.detail) },
                    allPassed: test.allPassed, provesRuntime: test.provesRuntime, fableVersion: test.fableVersion)
            },
            benchmarks: benchmarks.sorted { $0.key < $1.key }.map(\.value).map { result in
                BenchmarkInfo(
                    backend: result.backend.rawValue, engine: result.engineKey, recordID: result.manifestID,
                    date: result.date, scene: result.scene,
                    phases: result.phases.map {
                        .init(id: $0.id.rawValue, frames: $0.frames, medianMs: $0.medianMs,
                              averageMs: $0.averageMs, p99Ms: $0.p99Ms)
                    },
                    framePresented: result.framePresented.rawValue, failure: result.failure,
                    mac: result.hardware, fableVersion: result.fableVersion)
            }), problems: problems)
    }

    // MARK: runs

    /// Newest first. The records are cleaned when they are written.
    func runsList(ofGame id: UUID?) -> Finding {
        let (bottles, unreadable) = readBottles()
        var problems = unreadable, runs: [RunRecord] = []
        let store = RunStore(bottles: folder.appending(path: "Bottles", directoryHint: .isDirectory))
        if let id, !bottles.contains(where: { $0.games.contains { $0.id == id } }) { problems.append(gameNotFound(id)) }
        for bottle in bottles {
            guard let games = store.games(in: bottle.id) else {
                problems.append(Problem(code: "runs.unreadableFolder", subject: bottle.id.uuidString,
                                        message: "The run records of “\(bottle.name)” can't be opened."))
                continue
            }
            for game in games where id == nil || id == game {
                let found = store.runs(of: game, in: bottle.id)
                runs += found.records
                problems += found.unreadable.map {
                    Problem(code: "run.unreadable", subject: $0, message: "This run record is damaged, or from a newer Fable.")
                }
            }
        }
        return Finding(data: runs.sorted { $0.startedAt > $1.startedAt }, problems: problems)
    }

    // MARK: doctor

    struct Diagnosis: Encodable {
        struct Match: Encodable {
            let id: String
            let severity: String
            let title: String
            let detail: String
            let suggestion: String
        }

        /// The file's name; left out when there was none to read.
        var log: String?
        var logWrittenAt: Date?
        /// The log was too long, and only its end was read.
        var onlyTheEnd: Bool?
        let findings: [Match]
    }

    func doctor(log: URL) -> Finding {
        diagnose(log, extra: [])
    }

    func doctor(game id: UUID) -> Finding {
        let (bottles, unreadable) = readBottles()
        var problems = unreadable
        let match = bottles.lazy.compactMap { bottle in bottle.games.first { $0.id == id }.map { (bottle, $0) } }.first
        guard let (bottle, game) = match else { return Finding(problems: problems + [gameNotFound(id)]) }
        problems += fileProblems(of: game, in: bottle) + engineProblems(of: bottle, game: game)
        let stats = decode([UUID: GameStatsStore.Stats].self, "game-stats.json", &problems)?[id]
        let extra = stats?.crossBackendCrash.map {
            [GameDoctor.crossBackendFinding(signature: $0.signature, backends: $0.backends)]
        } ?? []
        guard FileAccess.of(logs) != .blocked else {
            problems.append(Problem(code: "logs.unreadableFolder", message: "The logs folder can't be opened."))
            return Finding(data: Diagnosis(findings: extra.map(describe)), problems: problems + extra.compactMap(problem))
        }
        guard let log = newestLog(of: game, in: bottle) else {
            problems.append(Problem(code: "log.notFound", subject: id.uuidString,
                                    message: "There is no log of “\(game.name)” in “\(bottle.name)” under their current names."))
            return Finding(data: Diagnosis(findings: extra.map(describe)), problems: problems + extra.compactMap(problem))
        }
        var finding = diagnose(log, extra: extra)
        finding.problems = problems + finding.problems
        return finding
    }

    private var logs: URL { folder.appending(path: "Logs", directoryHint: .isDirectory) }

    /// Log names hold only the names, which two games in a bottle can share.
    /// The header says which program was started, so it decides. A log from
    /// before headers counts only when the name leaves no doubt.
    private func newestLog(of game: Game, in bottle: Bottle) -> URL? {
        let id = bottle.id.uuidString.lowercased()
        // The Steam bridge and console programs are given the Windows path.
        let programs = [
            "/prefix/drive_c/\(game.executablePath)".replacingOccurrences(of: "\\", with: "/").lowercased(),
            WineProgram.windowsPath(ofGameAt: game.executablePath),
        ]
        let nameIsShared = bottle.games.count { $0.name == game.name } > 1
        return GameInstaller.logs(bottle.name, game.name, in: logs).first { log in
            // The newest one, and it can't be read: an older one isn't the answer.
            guard FileAccess.of(log) == .readable else { return true }
            let file = log.resolvingSymlinksInPath()
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let handle = try? FileHandle(forReadingFrom: file) else { return false }
            defer { try? handle.close() }
            let start = String(decoding: (try? handle.read(upToCount: 65_536)) ?? Data(), as: UTF8.self)
            let header = (start.range(of: GameDoctor.launchHeaderEnd).map { start[..<$0.lowerBound] } ?? start[...])
                .split(whereSeparator: \.isNewline).filter { $0.hasPrefix("fable: ") }.map { $0.lowercased() }
            guard let command = header.first(where: { $0.hasPrefix("fable: command ") }) else { return !nameIsShared }
            return header.contains { $0.contains(id) } && programs.contains { command.contains($0) }
        }
    }

    private func diagnose(_ log: URL, extra: [CompatibilityFinding]) -> Finding {
        let file = log.resolvingSymlinksInPath()
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        // The Doctor finds nothing in a file it can't read, which would pass
        // for a clean log.
        guard values?.isRegularFile == true, FileAccess.of(file) == .readable else {
            return Finding(problems: [Problem(code: "log.unreadable", subject: log.path,
                                              message: "There is no file here that can be read.")])
        }
        let findings = extra + GameDoctor.diagnose(logFile: file)
        return Finding(data: Diagnosis(
            log: log.lastPathComponent, logWrittenAt: values?.contentModificationDate,
            onlyTheEnd: (values?.fileSize ?? 0) > GameDoctor.maxDiagnosableBytes,
            findings: findings.map(describe)), problems: findings.compactMap(problem))
    }

    private func describe(_ finding: CompatibilityFinding) -> Diagnosis.Match {
        .init(id: finding.id, severity: finding.severity.rawValue, title: finding.title,
              detail: finding.detail, suggestion: finding.suggestion)
    }

    private func problem(_ finding: CompatibilityFinding) -> Problem? {
        finding.severity == .info ? nil : Problem(code: finding.id, message: finding.title)
    }
}

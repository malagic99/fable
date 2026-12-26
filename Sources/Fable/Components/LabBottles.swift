import Foundation

/// Makes, fills and removes the bottles of a lab: `bottle create`, `bottle
/// delete`, `game add` and `game copy`. Hold the lab's lock around each.
@MainActor
struct LabBottles {
    typealias Problem = CommandMode.Problem

    /// Those whose engine a lab can have. DXVK is set up by a download, and
    /// CrossOver is the user's own.
    static let backends: [GraphicsBackend] = [.sikarugir, .sikarugir11, .dxmt, .gptk, .off]
    /// Where games go, in drive_c.
    static let gamesFolder = "Games"
    /// Of a copy that isn't finished. Hidden, and no game is registered in it.
    static let partialPrefix = ".partial-"

    let lab: Lab
    let runtime: EngineRuntime
    /// Seconds for making a bottle. It took 29 to 41 on the Mac this was made on.
    var timeLimit: Double = 600
    var inherited = ProcessInfo.processInfo.environment

    private var folder: URL { lab.data.appending(path: "Bottles", directoryHint: .isDirectory) }

    private func folder(of bottle: Bottle) -> URL {
        folder.appending(path: bottle.id.uuidString, directoryHint: .isDirectory)
    }

    private func driveC(of bottle: Bottle) -> URL {
        folder(of: bottle).appending(path: "prefix/drive_c", directoryHint: .isDirectory)
    }

    /// By its ID or its name.
    func bottle(_ wanted: String) throws -> Bottle {
        let bottles = BottleFolder.read(folder).bottles
        if let bottle = bottles.first(where: { $0.id.uuidString.caseInsensitiveCompare(wanted) == .orderedSame }) { return bottle }
        let named = bottles.filter { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
        guard let bottle = named.first else {
            throw Problem(code: "bottle.notFound", subject: wanted, message: "The lab has no bottle with this ID or name. “bottles list --lab DIR” shows them.")
        }
        guard named.count == 1 else {
            throw Problem(code: "bottle.ambiguous", subject: wanted, message: "\(named.count) bottles have this name. Give the ID.")
        }
        return bottle
    }

    // MARK: Making one

    /// Throws a `Problem`, or a `CancellationError` when it was stopped. Then
    /// nothing of the bottle is left, unless the problem says so.
    func create(
        _ name: String, backend: GraphicsBackend, windowsVersion: WindowsVersion, stop: StopSignal,
        progress: @Sendable (String) -> Void
    ) async throws -> Bottle {
        try requireEngine(of: backend)
        // Every bottle is made with it, as in the app.
        try requireEngine(of: .off)
        guard Rosetta.isInstalled(marker: runtime.rosettaMarker) else {
            throw Problem(code: StepCode.rosettaMissing.rawValue, message: "Rosetta isn't installed, and Wine needs it.")
        }
        try lab.checkRoom(for: [], size: { _ in 0 })

        let manager = BottleManager(bottlesDirectory: folder)
        let bottle: Bottle
        do { bottle = try manager.createBottle(name: name, windowsVersion: windowsVersion) } catch BottleError.duplicateName {
            throw Problem(code: "bottle.nameTaken", subject: name, message: "The lab already has a bottle with this name.")
        }
        progress("Making the bottle")
        let runtime = runtime, place = manager.directory(for: bottle), prefix = manager.prefixDirectory(for: bottle)
        let inherited = inherited.filter { name, _ in EngineProbe.keptVariables.contains(name) || name.hasPrefix("LC_") }
        do {
            try await Self.run(within: timeLimit, stop: stop, whenCutShort: { _ = await stopWine(in: bottle) }) {
                try await BottleProvisioning.finish(
                    bottle, bottleManager: manager, wineManager: runtime.wine, inherited: inherited,
                    prepareWine: { try BottleHome.make(inBottle: place) },
                    setUp: {
                        // Ctrl-C can have ended the wait for it.
                        guard await stopWine(in: bottle) else { throw Self.stillRunning(bottle) }
                        try BottleHome.link(prefix: prefix)
                        try BottleProvisioning.setGraphics(
                            backend, for: bottle, bottleManager: manager, wineManager: runtime.wine, dxmtManager: runtime.dxmt)
                        manager.applyRecommendedPerformanceIfDefault(for: bottle.id)
                        try manager.setRuntime(Self.stamp(runtime.launchVersions(for: backend)), for: bottle.id)
                        if stop.isStopped { throw CancellationError() }
                    },
                    // What is still there afterwards couldn't be removed.
                    discard: { try? await delete(bottle, from: manager) })
            }
        } catch {
            guard Lab.kind(of: place) == nil else { throw Self.leftover("data/Bottles/\(bottle.id.uuidString)", after: error) }
            switch error {
            case is CancellationError, is Problem: throw error
            case is TimeOver:
                throw Problem(code: StepCode.runTimedOut.rawValue, message: "The bottle wasn't ready after \(Int(timeLimit)) seconds, so it was removed.")
            default:
                throw Problem(code: "bottle.notMade", message: String(error.localizedDescription.prefix(2000)))
            }
        }
        guard let made = manager.bottle(with: bottle.id) else { throw BottleError.notFound }
        return made
    }

    /// The versions a bottle keeps, as the app pins them.
    private static func stamp(_ versions: [String: String]) -> BottleRuntime? {
        let pins = versions.filter { !BottleRuntime.informationalComponentIDs.contains($0.key) }
        return pins.isEmpty ? nil : BottleRuntime(pins: pins)
    }

    private func requireEngine(of backend: GraphicsBackend) throws {
        guard Self.backends.contains(backend) else {
            throw Problem(code: "backend.unsupported", subject: backend.rawValue,
                          message: "A lab can't have this backend. Allowed: \(Self.backends.map(\.rawValue).joined(separator: ", "))")
        }
        guard (try? runtime.wineBinary(for: backend)) != nil else {
            let id = backend.testedComponentIDs.first ?? backend.rawValue
            throw Problem(code: StepCode.engineNotInstalled.rawValue, subject: id,
                          message: "The lab doesn't have this engine. “lab create --engines \(id) --lab DIR” adds it, if Fable has it installed.")
        }
    }

    // MARK: Removing

    /// Stops Wine in the bottle first. Throws a `Problem`, and keeps the
    /// files, when Wine may still run there.
    func delete(_ bottle: Bottle) async throws {
        try await delete(bottle, from: BottleManager(bottlesDirectory: folder))
    }

    private func delete(_ bottle: Bottle, from manager: BottleManager) async throws {
        guard await stopWine(in: bottle) else { throw Self.stillRunning(bottle) }
        guard await (try manager.deleteBottle(bottle.id)).value else {
            throw Problem(code: "lab.leftovers", subject: "data/Bottles",
                          message: "The bottle is gone from the lab, but not all of its files could be removed. “lab clean” tries again.")
        }
    }

    /// Stops Wine in every bottle, so that the lab can be removed.
    func stopAll() async throws {
        for bottle in BottleFolder.read(folder).bottles {
            guard await stopWine(in: bottle) else { throw Self.stillRunning(bottle) }
        }
    }

    /// Stops Wine in every bottle and removes what a killed command left: a
    /// bottle that was being made, and files that were being removed or
    /// copied. Returns the IDs of those bottles.
    func removeUnfinished() async throws -> [String] {
        try await stopAll()
        let bottles = BottleFolder.read(folder).bottles, unfinished = bottles.filter { $0.status != .ready }
        let old = Self.hidden(BottleManager.trashPrefix, in: folder) + bottles.flatMap {
            Self.hidden(Self.partialPrefix, in: driveC(of: $0).appending(path: Self.gamesFolder, directoryHint: .isDirectory))
        }
        let folders = unfinished.map(folder(of:)) + old
        do {
            try await Task.detached { for folder in folders { try FileManager.default.removeItem(at: folder) } }.value
        } catch {
            throw Problem(code: "lab.leftovers", subject: "data/Bottles", message: "This couldn't be removed: \(error.localizedDescription)")
        }
        return unfinished.map(\.id.uuidString)
    }

    private nonisolated static func hidden(_ prefix: String, in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix(prefix) }.map { folder.appending(path: $0) }
    }

    private static func stillRunning(_ bottle: Bottle) -> Problem {
        Problem(code: "bottle.stillRunning", subject: bottle.id.uuidString,
                message: "Wine couldn't be stopped in “\(bottle.name)”, so its files stay. If an engine's files were changed, restore them, then try again.")
    }

    private static func leftover(_ what: String, after error: any Error) -> Problem {
        Problem(code: "lab.leftovers", subject: what,
                message: "This couldn't be finished, nor what there is of it removed: \(String(error.localizedDescription.prefix(500)))")
    }

    /// Stops whatever runs in the bottle. False when something may still run.
    ///
    /// Any engine's server can stop and wait for another's (measured with all
    /// five, 2026-12-24), so one that works is enough: a lab is where engines
    /// get broken. The default Wine goes first, which made the bottle.
    func stopWine(in bottle: Bottle) async -> Bool {
        let prefix = folder(of: bottle).appending(path: "prefix", directoryHint: .isDirectory)
        guard Lab.kind(of: prefix) != nil else { return true }
        var servers: [URL] = []
        EnginePins.$current.withValue(bottle.enginePins) {
            for backend in [.off] + Self.backends {
                guard let wine = try? runtime.wineBinary(for: backend) else { continue }
                let server = wine.deletingLastPathComponent().appending(path: "wineserver")
                if !servers.contains(server) { servers.append(server) }
            }
        }
        let environment = runtime.wine.environment(forPrefix: prefix)
        for server in servers {
            guard await EngineCanary.stopWine(wineserver: server, environment: environment) else { continue }
            if await Self.isIdle(prefix) { return true }
        }
        guard servers.isEmpty else { return false }
        // Without an engine, Fable has to do it itself.
        _ = await WineProcesses.end(inPrefix: prefix, endsServer: true)
        return await Self.isIdle(prefix)
    }

    /// Whether no program is left in `prefix`, for which it waits a moment.
    private static func isIdle(_ prefix: URL) async -> Bool {
        await Task.detached {
            for _ in 0..<50 {
                guard WineProcesses.isAnythingRunning(inPrefix: prefix) else { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return false
        }.value
    }

    // MARK: Games

    struct Added: Sendable {
        var game: Game
        var bottle: Bottle
        /// In drive_c.
        var folder: String
        /// It has Steam's library or came from Steam, which can't sign in here.
        var needsSteam: Bool
        var notCopied: [NotCopied]?
    }

    /// Something the game had in its own bottle and may miss here.
    struct NotCopied: Encodable, Equatable, Sendable {
        enum Kind: String, Encodable, Sendable { case winetricks, dependency, windowsVersion, engine, backend, setting }

        let kind: Kind
        let name: String
        /// In the game's own bottle, where there is a value to compare.
        var original: String?
        /// In the lab's. Left out when there is none.
        var lab: String?
        let message: String
    }

    /// Copies a game's folder into the bottle and registers it. A link in it
    /// is replaced by what it leads to, and refused when that is elsewhere: it
    /// could be the user's Documents, as in a Wine prefix.
    func add(
        _ given: URL, program path: String, to bottle: Bottle, name: String?, backend: GraphicsBackend?, arguments: String,
        homes: [URL] = [FileManager.default.homeDirectoryForCurrentUser, AppPaths.accountHome], stop: StopSignal,
        progress: @Sendable (String) -> Void
    ) async throws -> Added {
        guard bottle.status == .ready else { throw Self.notReady(bottle) }
        if let backend { try requireEngine(of: backend) }
        guard let source = given.asOnDisk, Lab.kind(of: source) == S_IFDIR, FileAccess.of(source) == .readable else {
            throw Problem(code: "folder.unreadable", subject: given.path, message: "This isn't a folder, or it can't be opened.")
        }
        guard !homes.contains(where: { GameOwnFolder.isSharedOnMac(source, home: $0) }), !lab.root.isIn(source),
              !driveC(of: bottle).isIn(source)
        else {
            throw Problem(code: "game.sharedFolder", subject: given.path, message: "This folder holds more than one game's files. Give the game's own.")
        }
        let program = try Self.programPath(path)
        let file = source.appending(path: program)
        guard FileAccess.of(file) == .readable, Lab.kind(of: file.resolvingSymlinksInPath()) == S_IFREG else {
            throw Problem(code: "program.unreadable", subject: path, message: "The folder has no such program, or it can't be opened.")
        }
        let needsSteam = await Task.detached { GameLauncher.usesSteamAPI(in: source) }.value
        let game = Game(
            name: name ?? (file.lastPathComponent as NSString).deletingPathExtension, executablePath: program,
            arguments: arguments, graphicsBackend: backend)
        return Added(game: game, bottle: bottle, folder: "", needsSteam: needsSteam)
            .placed(try await copy(source, named: source.lastPathComponent, of: game, to: bottle, stop: stop, progress: progress))
    }

    /// Copies one game out of the real data folder `real`: the folder that is
    /// its own and what Fable needs to start it, nothing else.
    func copy(
        _ id: UUID, from real: URL, to bottle: Bottle,
        homes: [URL] = [FileManager.default.homeDirectoryForCurrentUser, AppPaths.accountHome],
        runningCommands: () -> [String], stop: StopSignal, progress: @Sendable (String) -> Void
    ) async throws -> Added {
        guard bottle.status == .ready else { throw Self.notReady(bottle) }
        guard FileAccess.of(real) != .blocked else {
            throw Problem(code: "data.unreadableFolder", message: "Fable's data folder is there, but it can't be opened.")
        }
        let bottles = BottleFolder.read(real.appending(path: "Bottles", directoryHint: .isDirectory)).bottles
        let matches = bottles.flatMap { bottle in bottle.games.filter { $0.id == id }.map { (bottle: bottle, game: $0) } }
        guard let (original, game) = matches.first else {
            throw Problem(code: "game.notFound", subject: id.uuidString, message: "No game of Fable's own has this ID.")
        }
        guard matches.count == 1 else {
            throw Problem(code: "game.duplicateID", subject: id.uuidString,
                          message: "\(matches.count) games have this ID, so it can't be told which one is meant. Opening Fable gives them new ones.")
        }
        let prefix = real.appending(path: "Bottles/\(original.id.uuidString)/prefix", directoryHint: .isDirectory)
        let closed = [real, AppPaths.realApplicationSupport, lab.root], others = original.games.filter { $0.id != id }
        let own = try await Task.detached {
            try GameOwnFolder.find(
                game, others: others, driveC: prefix.appending(path: "drive_c", directoryHint: .isDirectory), closed: closed, homes: homes)
        }.value
        func refuseWhileRunning() throws {
            let commands = runningCommands()
            guard !commands.isEmpty else {
                throw Problem(code: "programs.unreadable", message: "The running programs can't be read, so whether the game runs isn't known.")
            }
            guard !own.isInUse(commands: commands, bottle: original.id) else {
                throw Problem(code: "game.running", subject: id.uuidString, message: "“\(game.name)” is running, so its files can change. Quit it first.")
            }
        }
        try refuseWhileRunning()

        if let problem = CommandMode.unknownBackend(of: original, game: game) { throw problem }
        let backend = game.graphicsBackend ?? original.graphicsBackend
        var copy = Game(
            name: game.name, executablePath: own.program, arguments: game.arguments, environment: game.environment,
            // Its bottle's, when this one has another.
            graphicsBackend: game.graphicsBackend ?? (backend == bottle.graphicsBackend ? nil : backend))
        copy.controllerMode = game.controllerMode
        let needsSteam = await Task.detached {
            game.steamAppID != nil || GameLauncher.usesSteamAPI(in: own.folder)
        }.value || GameLauncher.needsSteamRunning(game)
        let notCopied = self.notCopied(from: original, prefix: prefix, to: bottle, backend: backend)
        return Added(game: copy, bottle: bottle, folder: "", needsSteam: needsSteam, notCopied: notCopied).placed(
            try await self.copy(own.folder, named: own.name, of: copy, to: bottle, stop: stop, progress: progress,
                                finally: refuseWhileRunning))
    }

    private static func notReady(_ bottle: Bottle) -> Problem {
        Problem(code: "bottle.notReady", subject: bottle.id.uuidString,
                message: "“\(bottle.name)” was never finished. Delete it and make another.")
    }

    /// With slashes. Given the Windows way or the Mac's.
    private static func programPath(_ given: String) throws -> String {
        let path = given.replacingOccurrences(of: "\\", with: "/")
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).filter { $0 != "." }
        guard !parts.isEmpty, !parts.contains(""), !parts.contains(".."), !path.contains(":") else {
            throw CommandMode.UsageError(message: "--program has to be a path inside the folder")
        }
        guard path.lowercased().hasSuffix(".exe") else { throw CommandMode.UsageError(message: "--program has to be an .exe") }
        return parts.joined(separator: "/")
    }

    /// Copies `source` to the bottle's Games folder, under this name or the
    /// next free one, and registers `game`, whose path starts in `source`.
    /// Leaves nothing when it fails or is stopped.
    private func copy(
        _ source: URL, named name: String, of game: Game, to bottle: Bottle, stop: StopSignal,
        progress: @Sendable (String) -> Void, finally check: () throws -> Void = {}
    ) async throws -> Game {
        let games = driveC(of: bottle).appending(path: Self.gamesFolder, directoryHint: .isDirectory)
        let partial = games.appending(path: Self.partialPrefix + UUID().uuidString, directoryHint: .isDirectory)
        let lab = lab, old = Self.hidden(Self.partialPrefix, in: games)
        progress("Copying \(name)")
        do {
            try await Self.run(within: nil, stop: stop) {
                try await DirectoryCopier.copy(source, to: partial, staysInside: true, stopsInsideFiles: true, beforeCopying: { size in
                    for folder in old {
                        try Task.checkCancellation()
                        try FileManager.default.removeItem(at: folder)
                    }
                    try lab.checkRoom(for: [source], size: { _ in size })
                })
            }
            try check()
            let place = DirectoryCopier.freeLocation(for: games.appending(path: name, directoryHint: .isDirectory))
            try FileManager.default.moveItem(at: partial, to: place)
            var game = game
            game.executablePath = "\(Self.gamesFolder)/\(place.lastPathComponent)/\(game.executablePath)"
            do { try BottleManager(bottlesDirectory: folder).addGame(game, to: bottle.id) } catch {
                try FileManager.default.moveItem(at: place, to: partial)
                throw error
            }
            return game
        } catch {
            await Task.detached { try? FileManager.default.removeItem(at: partial) }.value
            guard Lab.kind(of: partial) == nil else { throw Self.leftover(partial.lastPathComponent, after: error) }
            switch error {
            case is CancellationError, is Problem: throw error
            case DirectoryCopyError.linkOutside(let path):
                throw Problem(code: "game.linksOutside", subject: path, message: "This link in the game's folder leads out of it, so nothing was copied.")
            case DirectoryCopyError.brokenLink(let path):
                throw Problem(code: "game.brokenLink", subject: path, message: "This link in the game's folder leads nowhere, so nothing was copied.")
            default: throw Problem(code: "game.copyFailed", subject: name, message: error.localizedDescription)
            }
        }
    }

    // MARK: What a copied game may miss

    private func notCopied(from original: Bottle, prefix: URL, to bottle: Bottle, backend: GraphicsBackend) -> [NotCopied] {
        let here = folder(of: bottle).appending(path: "prefix", directoryHint: .isDirectory)
        var all = original.installedWinetricksVerbs.subtracting(bottle.installedWinetricksVerbs).sorted().map {
            NotCopied(kind: .winetricks, name: $0, message: "Installed with winetricks in the game's own bottle.")
        }
        all += DependencyCatalog.all.filter {
            DependencyInstaller.isInstalled($0, prefix: prefix) && !DependencyInstaller.isInstalled($0, prefix: here)
        }.map { NotCopied(kind: .dependency, name: $0.id, message: "\($0.name) is installed in the game's own bottle.") }

        let windows = [(original, prefix), (bottle, here)].map { WinePrefixInspector.windowsVersion(ofPrefix: $1) ?? $0.windowsVersion }
        if windows[0] != windows[1] {
            all.append(NotCopied(kind: .windowsVersion, name: "windows", original: windows[0].rawValue, lab: windows[1].rawValue,
                                 message: "The bottles report different versions of Windows."))
        }

        if Self.backends.contains(backend) {
            for id in backend.engineComponentIDs {
                let installed = runtime.components.installedVersions(for: id)
                let version = bottle.enginePins[id] ?? VersionCompare.newest(installed)
                guard let pinned = original.enginePins[id], pinned != version else { continue }
                all.append(NotCopied(
                    kind: .engine, name: id, original: pinned, lab: version,
                    message: installed.contains(pinned) ? "The lab has the engine the game runs on, but this bottle uses another version."
                        : "The lab doesn't have the engine version the game runs on."))
            }
        } else {
            all.append(NotCopied(kind: .backend, name: backend.rawValue, original: backend.rawValue,
                                 message: "The game runs on this backend, which a lab can't have. Choose another one for the lab."))
        }

        let settings: [(String, Bool)] = [
            ("performance", original.performance != bottle.performance), ("dxmtConfig", original.dxmtConfig != bottle.dxmtConfig),
            ("retinaMode", original.retinaMode != bottle.retinaMode),
            ("playStationPadsAsXInput", original.playStationPadsAsXInput != bottle.playStationPadsAsXInput),
        ]
        return all + settings.filter(\.1).map {
            NotCopied(kind: .setting, name: $0.0, message: "This setting of the bottle is another one here.")
        }
    }

    // MARK: Stopping

    private struct TimeOver: Error {}

    /// Runs `work`. When `stop` is given or the time is over, cancels it and
    /// calls `whenCutShort`, then waits for it to end. Throws a
    /// `CancellationError` or `TimeOver` for those, unless it still finished.
    private static func run(
        within seconds: Double?, stop: StopSignal, whenCutShort: @escaping @MainActor () async -> Void = {},
        _ work: @escaping @MainActor () async throws -> Void
    ) async throws {
        // Short work can be done before `watching` first looks.
        if stop.isStopped { throw CancellationError() }
        let working = Task { try await work() }
        let watching = Task {
            let limit = TimeLimit(seconds: seconds ?? .infinity)
            while !stop.isStopped, !limit.isOver {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
            }
            working.cancel()
            await whenCutShort()
            return true
        }
        let result = await working.result
        watching.cancel()
        let wasCutShort = await watching.value
        guard case .failure(let error) = result else { return }
        // Ctrl-C in a terminal ends Wine as well, maybe before `stop` is set.
        if !stop.isStopped { try? await Task.sleep(for: .milliseconds(200)) }
        if stop.isStopped { throw CancellationError() }
        throw wasCutShort ? TimeOver() : error
    }
}

private extension LabBottles.Added {
    func placed(_ game: Game) -> Self {
        var added = self
        added.game = game
        added.folder = game.executablePath.split(separator: "/").prefix(2).joined(separator: "/")
        return added
    }
}

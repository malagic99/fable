import AppKit
import Combine
import SwiftUI

enum Page: Codable, Hashable { case game, covers, upkeep, bottles, bottle(UUID) }

enum Sheet: Identifiable, Hashable {
    case add, addFile(URL), uninstall(String), deleteBottle(UUID), forceStop(UUID), goBack(UUID), rename(UUID)
    case why(String), options(String), pictures(String), triggers(String), bottleTriggers(UUID)
    // Fable's existing dialogs, unchanged.
    case installer(URL, UUID), gog(URL, UUID), copyIn(URL, UUID), heroic, macSteam, steamAccount, newBottle
    case feedback
    var id: Self { self }
}

/// What the new interface remembers between launches. Kept in this app's own
/// preferences, so Fable's settings file never learns about it.
struct Saved: Codable, Equatable {
    var look = Look.dark
    var selected: String?
    var page = Page.game
    var filter = "All"
    /// How much to show. Someone from before the question keeps what they had.
    var level = Level.some
    /// A bottle the first setup was still making when Fable last closed.
    var unfinished: UUID?
    /// Seconds each game usually takes to open.
    var starts: [String: Int] = [:]
    /// "Did it play properly?", as answered.
    var answers: [String: String] = [:]
    /// Games that stopped by themselves last time, and why if Fable knows.
    var crashed: [String: String] = [:]

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        look = (try? c.decode(Look.self, forKey: .look)) ?? .dark
        selected = try? c.decode(String.self, forKey: .selected)
        page = (try? c.decode(Page.self, forKey: .page)) ?? .game
        filter = (try? c.decode(String.self, forKey: .filter)) ?? "All"
        level = (try? c.decode(Level.self, forKey: .level)) ?? .some
        unfinished = try? c.decode(UUID.self, forKey: .unfinished)
        starts = (try? c.decode([String: Int].self, forKey: .starts)) ?? [:]
        answers = (try? c.decode([String: String].self, forKey: .answers)) ?? [:]
        crashed = (try? c.decode([String: String].self, forKey: .crashed)) ?? [:]
    }
}

/// Fable's managers, as the new interface uses them.
@MainActor struct Kit {
    let bottles: BottleManager, launcher: GameLauncher, activity: ActivityMonitor, stats: GameStatsStore
    let settings: SettingsManager, mac: NativeGamesStore, owned: SteamOwnedStore
    let quirks: QuirkService, recipes: UserRecipeStore, art: ArtworkStore, toasts: ToastCenter
    let wine: WineManager, disk: BottleDiskUsageStore, metrics: RunningGameMetricsStore
}

/// Turns what the managers know into what the screens show, and the screens'
/// buttons into the managers' own calls. It starts no program by itself.
@MainActor @Observable final class AppModel {
    var s: Saved { didSet { if s != oldValue { save() } } }
    var query = ""
    var sheet: Sheet?
    /// The first setup is on screen, in place of the library.
    var setup = false
    /// Kept here, not in the window: closing it must not lose sight of a setup
    /// that's still working, or a second one would start beside it.
    @ObservationIgnored var setUp: SetUp?
    private(set) var games: [Item] = []
    private(set) var launch: Launch?
    /// Downloads Steam is working on, by Steam's number for the game.
    private(set) var installs: [Int: SteamInstall] = [:]
    /// Asked of Steam from here, and not yet seen in its files.
    private(set) var asked: Set<Int> = []
    @ObservationIgnored let kit: Kit
    @ObservationIgnored var coverClick = Date.distantPast
    let banners: Banners
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var watching: Set<AnyCancellable> = []
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var launching: Task<Void, Never>?
    @ObservationIgnored private var background: [Task<Void, Never>] = []
    /// Steam's own list of finished installs, read off the main thread.
    @ObservationIgnored private var steamInstalled: Set<Int> = []
    /// Steam's number for each folder it installed a game in. Most games in a
    /// bottle's record have no number of their own.
    @ObservationIgnored private var steamFolders: [String: Int] = [:]
    /// Games the player stopped here: whatever code they end with is no crash.
    @ObservationIgnored private var stopped: Set<Game.ID> = []
    @ObservationIgnored private var startedAt: [Game.ID: Date] = [:]
    @ObservationIgnored private var uninstalling: [String: (bottle: Bottle.ID, game: Game.ID, steam: Int)] = [:]
    static let savedKey = "newui.saved"

    init(kit: Kit, defaults: UserDefaults = .standard) {
        self.kit = kit
        self.defaults = defaults
        banners = Banners(own: kit.art.directory.appending(path: "Wide", directoryHint: .isDirectory))
        s = defaults.data(forKey: Self.savedKey).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        rebuild()
    }
    private func save() { if let d = try? JSONEncoder().encode(s) { defaults.set(d, forKey: Self.savedKey) } }

    /// Follows the managers from here on, and looks at Steam's files now and then.
    func start() {
        guard watching.isEmpty else { return }
        let changes: [ObservableObjectPublisher] = [
            kit.bottles.objectWillChange, kit.launcher.objectWillChange, kit.activity.objectWillChange, kit.stats.objectWillChange,
            kit.settings.objectWillChange, kit.mac.objectWillChange, kit.owned.objectWillChange, kit.quirks.objectWillChange, kit.recipes.objectWillChange,
        ]
        for c in changes { c.sink { [weak self] _ in MainActor.assumeIsolated { self?.changed() } }.store(in: &watching) }
        background.append(Task { [weak self] in
            while !Task.isCancelled {
                await self?.readSteam()
                try? await Task.sleep(for: .seconds(self?.asked.isEmpty == false || self?.installs.isEmpty == false || self?.uninstalling.isEmpty == false ? 3 : 20))
            }
        })
        background.append(Task { [weak self] in
            while !Task.isCancelled, let self {
                let on = kit.settings.settings.steamOwnedEnabled
                if on, NSApp.isActive || kit.owned.accounts.isEmpty { await kit.owned.accountsDidChange(await kit.bottles.signedInSteamAccounts(), autoRefresh: true) }
                try? await Task.sleep(for: .seconds(60))
            }
        })
    }
    /// The managers announce a change before making it, so look a moment later.
    private func changed() {
        guard !pending else { return }
        pending = true
        Task { pending = false; rebuild() }
    }

    // MARK: Library

    func rebuild() {
        noteExits()
        let settings = kit.settings.settings, bottles = kit.bottles.bottles
        var out: [Item] = []
        for t in LibraryTitles.titles(LibraryIndex.entries(from: bottles)) {
            let e = LibraryTitles.choose(
                t, preferredBottle: settings.preferredBottleByTitle[t.key].flatMap(UUID.init(uuidString:)),
                lastPlayed: { kit.stats.stats[$0.game.id]?.lastPlayedAt }, confidence: { self.assess($0).confidence })
            let stats = kit.stats.stats[e.game.id], a = assess(e)
            let exe = (e.game.executablePath.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent.lowercased()
            out.append(Item(
                id: t.key, name: e.game.name, place: .bottle(e.bottle.id, e.game.id), steamID: e.game.storeAppID ?? e.game.steamAppID ?? (t.key.hasPrefix("steam:") ? Int(t.key.dropFirst(6)) : nil) ?? Self.steamFolder(of: e.game.executablePath).flatMap { steamFolders[$0] },
                runs: Self.runs(a.confidence),
                // "Not played here yet" is about proof, and reads as wrong to
                // someone who just played it. Then it says nothing.
                why: a.confidence == .engineChecked || a.confidence == .unknown ? "" : a.evidence.text, seconds: stats?.totalSeconds ?? 0, lastPlayed: stats?.lastPlayedAt,
                running: t.entries.contains { isOpen($0.game, in: $0.bottle) },
                crash: s.crashed[t.key], isStore: LibraryTitles.launcherExecutables.contains(exe),
                copies: t.entries.map { .init(bottle: $0.bottle.id, name: $0.bottle.name) },
                fromSteam: e.game.steamAppID == nil && GameLauncher.needsSteamRunning(e.game)))
        }
        for g in kit.mac.games {
            out.append(Item(id: "mac:\(g.id.uuidString)", name: g.name, place: .mac(g.id), steamID: g.steamAppID, runs: .likely,
                            why: "It’s made for the Mac.", lastPlayed: kit.stats.stats[g.id]?.lastPlayedAt, running: kit.mac.isRunning(g)))
        }
        if settings.steamOwnedEnabled {
            let known = kit.owned.knownAccountIDs(saved: settings.steamOwnedSteamID)
            let titles = kit.owned.titles(for: known)
            // A game added by hand has no Steam number. Its name gives it away,
            // or it would be listed again as one to install.
            let byName = Dictionary(titles.map { (Self.plain($0.name), $0.appID) }, uniquingKeysWith: { a, _ in a })
            for i in out.indices where out[i].steamID == nil && !out[i].isStore { out[i].steamID = byName[Self.plain(out[i].name)] }
            let here = Set(out.compactMap(\.steamID)).union(steamInstalled)
            let owners = Dictionary(titles.map { ($0.appID, $0) }, uniquingKeysWith: { a, _ in a })
            for i in out.indices { if let t = out[i].steamID.flatMap({ owners[$0] }) { out[i].owners = t.ownerIDs.map(kit.owned.displayName(of:)); out[i].steamMinutes = t.playtimeMinutes } }
            for t in SteamOwnedGames.notInstalled(titles, installed: here) {
                let (r, w) = answer(forGameNamed: t.name)
                out.append(Item(id: "steam:\(t.appID)", name: t.name, place: .steam, steamID: t.appID, runs: r, why: w,
                                owners: t.ownerIDs.map(kit.owned.displayName(of:)), steamMinutes: t.playtimeMinutes))
            }
        }
        // Every bottle has its own Steam: say which is which.
        let names = Dictionary(grouping: out.filter(\.isStore), by: \.name)
        for i in out.indices where out[i].isStore && names[out[i].name, default: []].count > 1 { if let c = out[i].copies.first { out[i].home = c.name } }
        // Two lines must never share an id: the list would show one twice.
        var seen = Set<String>()
        out = out.filter { seen.insert($0.id).inserted }
        if out != games { games = out }
        asked.subtract(out.filter(\.installed).compactMap(\.steamID))
    }
    /// The folder under Steam's own that a game runs from, in lower case.
    static func steamFolder(of path: String) -> String? {
        let parts = path.replacingOccurrences(of: "\\", with: "/").lowercased().split(separator: "/").map(String.init)
        guard let i = parts.firstIndex(of: "steamapps"), parts.count > i + 3, parts[i + 1] == "common" else { return nil }
        return parts[i + 2]
    }
    private func assess(_ e: LibraryEntry) -> GameConfidence.Assessment {
        GameConfidence.assessment(e.game, in: e.bottle, recipes: kit.recipes, quirks: kit.quirks, stats: kit.stats.stats[e.game.id])
    }
    static func runs(_ c: GameConfidence) -> Runs {
        switch c {
        case .verified, .played: .likely
        case .caveat: .might
        case .engineChecked, .unknown: .unknown
        case .blocked: .no
        }
    }
    /// For a game that isn't here yet, only its name can be looked up: in the
    /// anti-cheat list, and among the setups Fable was tested with.
    func answer(forGameNamed name: String) -> (Runs, String) {
        let found = kit.quirks.findings(forGameNamed: name)
        if let f = found.first(where: { $0.severity == .knownBlocker }) { return (.no, f.detail) }
        if let f = found.first(where: { $0.severity == .caveat }) { return (.might, f.detail) }
        let n = Self.plain(name)
        if GameRecipeCatalog.all.contains(where: { Self.plain($0.name) == n }) { return (.likely, "Fable has a setup for it that was tested on a Mac.") }
        return (.unknown, "Fable has no test of this one yet. Installing it is the way to find out.")
    }

    func setLevel(_ l: Level) {
        s.level = l
        // Classic Fable has a switch for the same thing. Only turned on here:
        // someone may have set it there, and Fable shares it with this beta.
        if l == .expert, !kit.settings.settings.advancedMode { kit.settings.settings.advancedMode = true }
        if l != .expert, s.page == .bottles { s.page = .upkeep }
    }

    var selected: Item? { s.selected.flatMap(game) ?? listed.first }
    func game(_ id: String) -> Item? { games.first { $0.id == id } }
    /// The list: by section, then most recently or most played, then by name.
    var listed: [Item] {
        if query.isEmpty {
            return games.sorted {
                let a = Item.sections.firstIndex(of: $0.section)!, b = Item.sections.firstIndex(of: $1.section)!
                if a != b { return a < b }
                if let x = $0.lastPlayed, let y = $1.lastPlayed, x != y { return x > y }
                return $0.steamMinutes != $1.steamMinutes ? $0.steamMinutes > $1.steamMinutes : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
        return games.map { (Self.match($0.name, query), $0) }.filter { $0.0 > 0 }
            .sorted { ($0.0 + ($0.1.installed ? 1 : 0), $1.1.name) > ($1.0 + ($1.1.installed ? 1 : 0), $0.1.name) }.map(\.1)
    }
    static func plain(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .replacingOccurrences(of: "['’.]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
    /// 8 the name starts with it, 6 its initials do, 4 every word starts a word, 2 it's in there.
    static func match(_ name: String, _ query: String) -> Int {
        let n = plain(name), q = plain(query)
        guard !q.isEmpty else { return 1 }
        if n.hasPrefix(q) { return 8 }
        let words = n.split(separator: " ")
        if String(words.compactMap(\.first)).hasPrefix(q.replacingOccurrences(of: " ", with: "")) { return 6 }
        if q.split(separator: " ").allSatisfy({ w in words.contains { $0.hasPrefix(w) } }) { return 4 }
        return n.contains(q) ? 2 : 0
    }
    /// The accounts whose games are listed. One account needs no naming.
    var accounts: [String] {
        guard kit.settings.settings.steamOwnedEnabled else { return [] }
        return kit.owned.knownAccountIDs(saved: kit.settings.settings.steamOwnedSteamID).filter { kit.owned.fetchedAt(for: $0) != nil }.map(kit.owned.displayName(of:))
    }
    func owner(_ g: Item) -> String? {
        guard accounts.count > 1, !g.owners.isEmpty else { return nil }
        return g.owners.count == accounts.count && g.owners.count == 2 ? "Both accounts" : g.owners.joined(separator: ", ")
    }
    /// Something was typed and nothing in the library fits it.
    var noMatch: Bool { !query.isEmpty && listed.isEmpty }
    var bottles: [Bottle] { _ = games; return kit.bottles.bottles }
    func bottle(_ id: UUID) -> Bottle? { kit.bottles.bottle(with: id) }
    /// The bottle and its record of a game that runs in one.
    func entry(_ g: Item) -> (bottle: Bottle, game: Game)? {
        guard case .bottle(let b, let id) = g.place, let bottle = bottle(b), let game = bottle.games.first(where: { $0.id == id }) else { return nil }
        return (bottle, game)
    }

    // MARK: Moving around

    func open(_ id: String) { s.selected = id; s.page = .game }
    func step(_ d: Int) {
        let l = listed
        guard !l.isEmpty else { return }
        let i = l.firstIndex { $0.id == selected?.id } ?? -1
        open(l[max(0, min(l.count - 1, i + d))].id)
    }
    func say(_ text: String) { kit.toasts.show(text, seconds: 4) }
    func problem(_ error: Error) { kit.toasts.error(error.localizedDescription) }
    /// Runs one of the managers' steps and says why if it can't.
    func attempt(_ work: @escaping @MainActor () async throws -> Void) { Task { do { try await work() } catch { problem(error) } } }

    // MARK: Play

    /// Whether the game itself is open. Fable keeps a game that ended on its
    /// books until the bottle is quiet, up to half a minute while Steam is
    /// open; the player sees it closed at once.
    func isOpen(_ g: Game, in b: Bottle) -> Bool {
        kit.launcher.running[g.id].map(\.isRunning) == true || kit.activity.isRunning(g, in: b)
    }
    private func needsSteam(_ g: Game) -> Bool { g.steamAppID == nil && GameLauncher.needsSteamRunning(g) }

    func play(_ id: String) {
        guard let g = game(id), g.installed else { return }
        if case .mac(let mac) = g.place {
            guard let native = kit.mac.games.first(where: { $0.id == mac }) else { return }
            kit.stats.touch(mac); kit.mac.launch(native); say("Opening \(g.name).")
            return
        }
        guard let e = entry(g) else { return }
        guard e.bottle.status == .ready else { say("\(e.bottle.name) isn’t finished setting up. Open it from Help to repair it."); return }
        if let l = launch, l.live { if l.game != id { say("\(game(l.game)?.name ?? "A game") is still open. Quit it first.") }; return }
        guard !g.running else { return }
        if g.isStore, (e.game.executablePath as NSString).lastPathComponent.lowercased() == "steam.exe", GameLauncher.steamWindowIsBlack(on: e.game.graphicsBackend ?? e.bottle.graphicsBackend) {
            openSteam(in: e.bottle.id); return
        }
        open(id)
        launch = Launch(game: id, steps: needsSteam(e.game) ? LaunchStep.allCases : [.ready, .game])
        stopped.remove(e.game.id)
        let before = launching
        launching = Task { [weak self] in
            // One that was cancelled may still be letting go of the bottle.
            await before?.value
            guard let self else { return }
            // The last run may still be on Fable's books, and Fable starts a
            // game only once.
            for _ in 0..<80 where kit.launcher.running[e.game.id].map({ !$0.isRunning }) == true && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(500)) }
            guard !Task.isCancelled else { return }
            await run(e.game, in: e.bottle, id: id)
        }
    }
    private func to(_ step: LaunchStep) {
        guard var l = launch, l.step != step, l.steps.contains(step) else { return }
        l.times[l.step] = Int(Date().timeIntervalSince(l.stepBegan).rounded())
        l.step = step; l.stepBegan = Date(); launch = l
    }
    private func run(_ game: Game, in bottle: Bottle, id: String) async {
        let known = Set(await GameWindows.visible().map(\.number))
        let steam = GameLauncher.steamClient(in: bottle, driveC: kit.bottles.driveCDirectory(for: bottle))?.id
        let steps = Task { [weak self] in
            while !Task.isCancelled, let self {
                if let steam, kit.launcher.isRunning(steam), !kit.launcher.isRunning(game.id) { to(.steam) }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        do {
            try await kit.launcher.launchSmart(game, in: bottle)
            steps.cancel()
        } catch {
            steps.cancel()
            if !Task.isCancelled { launch?.state = .failed(error.localizedDescription) }
            return
        }
        if Task.isCancelled {
            // Cancelled too late to stop the start itself, so stop what it started.
            if kit.launcher.isRunning(game.id) { kit.launcher.stop(game.id) }
            return
        }
        to(.game)
        await follow(game, in: bottle, id: id, known: known)
    }
    /// From the program starting to the game ending: when its window appears,
    /// and when nothing of it is left.
    private func follow(_ game: Game, in bottle: Bottle, id: String, known: Set<Int>) async {
        let began = Date()
        var opened: Date?, gone = 0
        while !Task.isCancelled, launch?.game == id, launch?.live == true {
            let mine = kit.launcher.running[game.id].map(\.isRunning) == true
            // Reading the process list is work the Mac could spend on the game,
            // so only while waiting for it or while Fable is in front.
            if opened == nil || !mine || NSApp.isActive {
                if !mine {
                    let alive = await Self.isAlive(game, in: bottle.id)
                    // Steam games often stop and are started again by Steam.
                    gone = alive ? 0 : gone + 1
                    if gone >= (opened == nil ? 8 : 2) { break }
                } else { gone = 0 }
                if opened == nil, let w = await GameWindows.visible().first(where: { !known.contains($0.number) && $0.isGame }) {
                    opened = Date()
                    launch?.window = w.pid
                    s.starts[id] = max(1, Int(Date().timeIntervalSince(launch?.began ?? began)))
                } else if opened == nil, Date().timeIntervalSince(began) > 180 { opened = Date() }
                if opened != nil, launch?.state == .starting {
                    to(.game)
                    // On a copy: reading `launch` while changing it is a crash.
                    if var l = launch { l.times[.game] = Int(Date().timeIntervalSince(l.stepBegan).rounded()); l.state = .open; launch = l }
                    s.crashed[id] = nil
                }
            }
            try? await Task.sleep(for: .seconds(opened == nil ? 1 : 3))
        }
        guard !Task.isCancelled, launch?.game == id, launch?.live == true else { return }
        rebuild()
        if s.crashed[id] != nil { launch?.state = .crashed }
        else { launch?.state = opened == nil ? .failed("It closed again before a window appeared.") : .ended(minutes: Int(Date().timeIntervalSince(opened!) / 60)) }
    }
    nonisolated private static func isAlive(_ game: Game, in bottle: Bottle.ID) async -> Bool {
        await Task.detached(priority: .utility) {
            ProcessActivity.isRunning(commands: ProcessActivity.runningCommands(), prefixToken: bottle.uuidString,
                                      exeBasename: (game.executablePath.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent,
                                      windowsPath: ProcessActivity.windowsPath(fromExecutablePath: "/drive_c/" + game.executablePath))
        }.value
    }
    /// A program that ended badly right after starting, or with a failure
    /// Fable knows, stopped by itself. Many games end a long session with an
    /// odd code, which means nothing.
    private func noteExits() {
        let now = Date()
        for (id, p) in kit.launcher.running where startedAt[id] == nil && p.isRunning { startedAt[id] = now }
        for (id, began) in startedAt {
            let code: Int32
            if let p = kit.launcher.running[id] { guard let ended = p.exitCode else { continue }; code = ended }
            else { code = kit.launcher.lastExitCode[id] ?? 0 }
            startedAt[id] = nil
            let quit = stopped.remove(id) != nil, seconds = now.timeIntervalSince(began)
            guard code != 0, code != 15, !quit, let key = games.first(where: { if case .bottle(_, id) = $0.place { true } else { false } })?.id else { continue }
            if Self.isCrash(code: code, seconds: seconds, known: false, stopped: quit) { s.crashed[key] = "" }
            guard let log = kit.launcher.lastLog[id] else { continue }
            Task {
                let found = await Task.detached { GameDoctor.diagnose(logFile: log) }.value.first { $0.severity != .info }
                guard let found, Self.isCrash(code: code, seconds: seconds, known: true, stopped: quit) else { return }
                s.crashed[key] = found.title
                if launch?.game == key, case .ended = launch?.state { launch?.state = .crashed }
                rebuild()
            }
        }
    }
    static func isCrash(code: Int32, seconds: Double, known: Bool, stopped: Bool) -> Bool {
        !stopped && code != 0 && code != 15 && (known || seconds < 60)
    }
    func cancelLaunch() {
        // A second click of a double-click on Play lands on Cancel: ignore it.
        guard let l = launch, l.state == .starting, Date().timeIntervalSince(l.began) > 0.6 else { return }
        launching?.cancel(); launch?.state = .cancelled
        if let e = game(l.game).flatMap(entry) { stopped.insert(e.game.id); if kit.launcher.isRunning(e.game.id) { kit.launcher.stop(e.game.id) } }
    }
    func quit(_ id: String) {
        guard let g = game(id), let e = entry(g) else { return }
        stopped.insert(e.game.id)
        // The copy that runs may be in another bottle than the one shown.
        let there = kit.bottles.bottles.flatMap { b in b.games.map { (b, $0) } }
            .first { LibraryTitles.identity(of: $0.1) == LibraryTitles.identity(of: e.game) && isOpen($0.1, in: $0.0) }
        kit.launcher.stopSmart(there?.1 ?? e.game, in: there?.0 ?? e.bottle)
    }
    func showGame() { if let pid = launch?.window { NSRunningApplication(processIdentifier: pid)?.activate() } }
    func answer(_ id: String, _ a: String) { s.answers[id] = a }
    /// The main button, for Return.
    func main() {
        guard !noMatch, let g = selected else { return }
        if g.installed { play(g.id) } else { open(g.id) }
    }

    // MARK: Steam

    /// Every game Steam has finished or is downloading, in any bottle.
    private func readSteam() async {
        let roots = kit.bottles.bottles.compactMap { kit.bottles.steamRoot(for: $0) }
        let mac = SteamAppManifest.nativeSteamRoot()
        let (done, busy, folders) = await Task.detached(priority: .utility) { () -> (Set<Int>, [Int: SteamInstall], [String: Int]) in
            var done = Set<Int>(), busy: [Int: SteamInstall] = [:], folders: [String: Int] = [:]
            for root in roots + [mac].compactMap({ $0 }) { done.formUnion(SteamOwnedGames.installedAppIDs(steamRoot: root)) }
            for root in roots {
                let apps = root.appending(path: "steamapps", directoryHint: .isDirectory)
                for f in (try? FileManager.default.contentsOfDirectory(at: apps, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent.hasPrefix("appmanifest_") && f.pathExtension == "acf" {
                    guard let text = SteamAppManifest.readText(at: f) else { continue }
                    if let (id, i) = SteamInstall.parse(text) { busy[id] = i }
                    if let id = SteamAppManifest.value(of: "appid", in: text).flatMap({ Int($0) }), let d = SteamAppManifest.value(of: "installdir", in: text) { folders[d.lowercased()] = id }
                }
            }
            return (done, busy, folders)
        }.value
        // One that was being installed from here and is done: put it in the
        // list now, not at the next half-minute look.
        if !done.isDisjoint(with: asked.union(installs.keys)) { for b in kit.bottles.bottles { _ = await kit.bottles.syncSteamLibrary(for: b.id) } }
        asked.subtract(busy.keys); asked.subtract(done)
        if busy != installs { installs = busy }
        // A game Steam has removed leaves the list, and may come back later.
        for (id, u) in uninstalling where !done.contains(u.steam) && busy[u.steam] == nil {
            uninstalling[id] = nil
            do { try kit.bottles.removeUninstalledSteamGame(u.game, appID: u.steam, from: u.bottle); say("\(game(id)?.name ?? "The game") is uninstalled.") } catch { problem(error) }
        }
        // Finished: Fable's own Steam sync adds it to a bottle within half a minute.
        if done != steamInstalled || folders != steamFolders { steamInstalled = done; steamFolders = folders; rebuild() }
    }
    /// The bottles with Steam, the owner's first and one whose Steam window can be seen before others.
    func steamBottles(for g: Item) -> [Bottle] {
        let owners = Set(kit.owned.titles(for: kit.owned.knownAccountIDs(saved: kit.settings.settings.steamOwnedSteamID)).first { $0.appID == g.steamID }?.ownerIDs ?? [])
        let all = SteamOwnedGames.preferring(kit.bottles.steamBottleAccounts(), owners: Array(owners))
        return all.filter { !GameLauncher.steamWindowIsBlack(on: $0.graphicsBackend) } + all.filter { GameLauncher.steamWindowIsBlack(on: $0.graphicsBackend) }
    }
    /// Whether Steam was put in a bottle, even if it hasn't been opened there yet.
    func hasSteam(_ b: Bottle) -> Bool { FileManager.default.fileExists(atPath: kit.bottles.driveCDirectory(for: b).appending(path: SteamPaths.exeRelative).path) }
    func install(_ id: String, in bottle: Bottle.ID? = nil) {
        guard let g = game(id), !g.installed, let app = g.steamID else { return }
        guard let b = bottle.flatMap(self.bottle) ?? steamBottles(for: g).first else {
            // A Steam that was only just set up still has to fetch the rest of itself.
            if let new = bottles.first(where: { $0.status == .ready && hasSteam($0) }) { openSteam(in: new.id); say("Steam has to finish updating first. Sign in there, then try again.") }
            else { sheet = .newBottle; say("It needs a bottle with Steam in it. Make one here first.") }
            return
        }
        open(id); asked.insert(app)
        attempt { [self] in
            do { try await steam("steam://install/\(app)", in: b) } catch { asked.remove(app); throw error }
        }
    }
    /// Hands one of Steam's own links to the Steam in a bottle, which asks the player itself.
    private func steam(_ link: String, in bottle: Bottle) async throws {
        guard var client = GameLauncher.steamClient(in: bottle, driveC: kit.bottles.driveCDirectory(for: bottle)) else { throw GameLaunchError.noSteamClient(bottle.name) }
        // On Wine 11 its window would be black, so it opens on Wine 10.
        if GameLauncher.steamWindowIsBlack(on: client.graphicsBackend ?? bottle.graphicsBackend) {
            if !kit.launcher.isRunning(client.id) { try await kit.launcher.openSteamWindowOnWine10(in: bottle) }
            client.graphicsBackend = .sikarugir
        } else { try await kit.launcher.prepareEngine(for: client, in: bottle) }
        try kit.launcher.launch(Game(name: "Steam", executablePath: client.executablePath, arguments: client.arguments + " " + link, environment: client.environment, graphicsBackend: client.graphicsBackend), in: bottle)
    }
    func stopWaiting(_ g: Item) { if let id = g.steamID { asked.remove(id) } }
    func openSteam(in id: Bottle.ID) {
        guard let b = bottle(id) else { return }
        say("Opening Steam.")
        attempt { [self] in
            guard let client = GameLauncher.steamClient(in: b, driveC: kit.bottles.driveCDirectory(for: b)) else { throw GameLaunchError.noSteamClient(b.name) }
            if GameLauncher.steamWindowIsBlack(on: client.graphicsBackend ?? b.graphicsBackend) { try await kit.launcher.openSteamWindowOnWine10(in: b) }
            else if kit.launcher.isRunning(client.id) { try await steam("steam://open/main", in: b) }
            else { try await kit.launcher.launchSmart(client, in: b) }
        }
    }
    func uninstall(_ id: String) {
        guard let g = game(id) else { return }
        if g.running || (launch?.game == id && launch?.live == true) { say("Quit \(g.name) first."); return }
        if case .mac(let mac) = g.place { if let n = kit.mac.games.first(where: { $0.id == mac }) { kit.mac.remove(n) }; return }
        guard let e = entry(g) else { return }
        guard g.fromSteam, let app = g.steamID else { takeOffList(id); return }
        attempt { [self] in try await steam("steam://uninstall/\(app)", in: e.bottle); uninstalling[id] = (e.bottle.id, e.game.id, app); say("Steam asks you to confirm.") }
    }
    /// The files stay where they are.
    func takeOffList(_ id: String) {
        guard let g = game(id), let e = entry(g) else { return }
        do { try kit.bottles.removeGame(e.game.id, from: e.bottle.id); say("\(g.name) is off the list. Its files are still in \(e.bottle.name).") } catch { problem(error) }
    }

    // MARK: Settings of a game

    func edit(_ g: Item, _ change: (inout Game) -> Void) {
        guard var e = entry(g) else { return }
        change(&e.game)
        do { try kit.bottles.updateGame(e.game, in: e.bottle.id) } catch { problem(error) }
    }
    func performance(_ id: Bottle.ID, _ change: (inout PerformanceOptions) -> Void) {
        guard var p = bottle(id)?.performance else { return }
        change(&p)
        do { try kit.bottles.setPerformance(p, for: id) } catch { problem(error) }
    }
    func setTriggers(_ p: TriggerProfile, for id: Bottle.ID) {
        do { try kit.bottles.setTriggerProfile(p, for: id); kit.launcher.refreshTriggers() } catch { problem(error) }
    }
    /// Which Wine draws this game. Moving a bottle to a newer Wine can't be
    /// taken back, so Fable saves the way back first.
    func setGraphics(_ g: Item, _ backend: GraphicsBackend?, then: (() -> Void)? = nil) {
        guard let e = entry(g) else { return }
        let from = e.game.graphicsBackend ?? e.bottle.graphicsBackend, to = backend ?? e.bottle.graphicsBackend
        attempt { [self] in
            if RestorePoints.isOneWay(from: from, to: to) {
                guard kit.launcher.isBottleIdle(e.bottle) else { throw GameLaunchError.runtimeConflict(e.bottle.name) }
                try await kit.launcher.stopWine(in: e.bottle)
                try kit.bottles.takeRestorePoint(e.bottle.id, reason: .backendSwitch(from: from, to: to))
            }
            edit(g) { $0.graphicsBackend = backend }
            then?()
        }
    }
    func move(_ g: Item, to bottle: Bottle.ID) { kit.settings.settings.preferredBottleByTitle[g.id] = bottle.uuidString }
    func shortcut(_ id: String) {
        guard let g = game(id), let e = entry(g) else { return }
        attempt { [self] in
            try await kit.launcher.prepareEngine(for: e.game, in: e.bottle)
            let plan = try kit.launcher.makeLaunchPlan(e.game, in: e.bottle)
            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Desktop")
            NSWorkspace.shared.activateFileViewerSelecting([try ShortcutGenerator.createApp(named: g.name, plan: plan, in: desktop)])
        }
    }

    // MARK: Something wrong

    func diagnose(_ g: Item) async -> Diagnosis {
        guard let e = entry(g) else { return Diagnosis(checks: [], answer: "This one runs without Fable’s help, so Fable can’t look inside it.", fix: nil) }
        var checks: [Check] = []
        let backend = e.game.graphicsBackend ?? e.bottle.graphicsBackend
        let exe = kit.bottles.driveCDirectory(for: e.bottle).appending(path: e.game.executablePath.replacingOccurrences(of: "\\", with: "/"))
        let there = FileManager.default.fileExists(atPath: exe.path)
        checks.append(Check(title: "The game’s files", detail: there ? "The program that starts it is there." : "The program that starts it is missing.", ok: there))
        switch kit.launcher.engineTest(for: backend, pins: e.bottle.enginePins) {
        case .checked: checks.append(Check(title: "What runs it", detail: "\(backend.shortName) passed Fable’s test on this Mac."))
        case .failed: checks.append(Check(title: "What runs it", detail: "\(backend.shortName) failed Fable’s test on this Mac.", ok: false))
        case nil: checks.append(Check(title: "What runs it", detail: "\(backend.shortName). Not tested on this Mac yet."))
        }
        let quirks = kit.quirks.findings(forGameNamed: g.name)
        if let q = quirks.first(where: { $0.severity != .info }) { checks.append(Check(title: "Known about this game", detail: q.title, ok: q.severity != .knownBlocker)) }
        let log = kit.launcher.lastLog[e.game.id] ?? Self.newestLog(bottle: e.bottle.name, game: e.game.name)
        var found = await Task.detached { log.map { GameDoctor.diagnose(logFile: $0) } ?? [] }.value.filter { $0.severity != .info }
        if let c = kit.stats.crossBackendCrash(e.game.id) { found.insert(GameDoctor.crossBackendFinding(signature: c.signature, backends: c.backends), at: 0) }
        checks.append(Check(title: "The last run", detail: log == nil ? "No record of one." : found.first?.title ?? (g.crash != nil ? "It stopped, and left no message Fable recognizes." : "Nothing in its record that Fable knows as a problem."), ok: found.isEmpty && g.crash == nil))
        if !there { return Diagnosis(checks: checks, answer: "Install the game again, or in Steam choose “Verify integrity of game files”.", fix: nil) }
        if let b = quirks.first(where: { $0.severity == .knownBlocker }) { return Diagnosis(checks: checks, answer: b.detail, fix: nil) }
        let advice = BackendRecommendation.make(recipe: kit.recipes.recipe(forExecutablePath: e.game.executablePath) ?? GameRecipeCatalog.recipe(forExecutablePath: e.game.executablePath), findings: found, crossOverAvailable: false)
        if let advice, advice.reason != .flagship, advice.backend != backend { return Diagnosis(checks: checks, answer: advice.text, fix: advice.backend) }
        if let f = found.first { return Diagnosis(checks: checks, answer: [f.detail, f.suggestion].filter { !$0.isEmpty }.joined(separator: " "), fix: nil) }
        return Diagnosis(checks: checks, answer: g.crash != nil ? "Fable doesn’t know how to fix this one. Trying again sometimes works." : "Fable found nothing wrong.", fix: nil)
    }
    /// Log names end in the date and time, so the newest sorts last.
    static func newestLog(bottle: String, game: String, in folder: URL = AppPaths.logs) -> URL? {
        let name = GameInstaller.logName(bottle, game), start = name.dropLast("00000000-000000.log".count)
        return (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
            .filter { $0.lastPathComponent.hasPrefix(start) && $0.lastPathComponent.count == name.count }.max { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: Bottles

    func duplicate(_ b: Bottle) {
        var name = "\(b.name) Copy", n = 2
        while kit.bottles.bottles.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { name = "\(b.name) Copy \(n)"; n += 1 }
        do { _ = try kit.bottles.cloneBottle(b.id, newName: name); say("Duplicated as “\(name)”.") } catch { problem(error) }
    }
    func forceStop(_ b: Bottle) {
        for g in b.games { stopped.insert(g.id) }
        attempt { [self] in try await kit.wine.forceKillPrefix(kit.bottles.prefixDirectory(for: b)); say("Everything in \(b.name) has stopped.") }
    }
    func goBack(_ b: Bottle) {
        attempt { [self] in
            try await kit.launcher.stopWine(in: b)
            let p = try kit.bottles.undoToRestorePoint(b.id)
            say("\(b.name) is back as it was on \(dayName(p.date)).")
        }
    }
    func finishInstalls(_ b: Bottle) {
        guard kit.launcher.isBottleIdle(b) else { say("Close Steam and any game in \(b.name) first."); return }
        Task { let done = await kit.bottles.commitStuckSteamInstalls(in: b); say(done.isEmpty ? "No stuck downloads to finish." : "Finished \(done.joined(separator: ", ")).") }
    }
    /// What to do with a file someone dropped or chose.
    func add(_ url: URL) {
        if url.pathExtension.lowercased() == "app" { kit.mac.addApp(at: url); sheet = nil; say("\(url.deletingPathExtension().lastPathComponent) is in your list.") }
        else if ["exe", "msi"].contains(url.pathExtension.lowercased()) { sheet = .addFile(url) }
        else if Picture.isPicture(url) {
            // Dropped on a game's page, a picture is for that page.
            guard sheet == nil, s.page == .game, !noMatch, let g = selected else { say("To use a picture, open a game and drop it there."); return }
            Task { await setPicture(.wide, of: g, from: url) }
        }
        else { say("Fable can add an .exe, an .msi or a Mac app.") }
    }
    func add(_ url: URL, isInstaller: Bool, to id: Bottle.ID) {
        guard let b = bottle(id) else { return }
        if !isInstaller {
            guard GameInstaller.pathInDriveC(of: url, driveC: kit.bottles.driveCDirectory(for: b)) != nil else { sheet = .copyIn(url, id); return }
            do { try GameInstaller().registerGame(executable: url, bottle: b, bottleManager: kit.bottles); sheet = nil } catch { problem(error) }
        } else if InstallerKind.detect(url) != .executable { sheet = .installer(url, id) }
        else { Task { sheet = await InnoExtractor.isInnoSetup(url) ? .gog(url, id) : .installer(url, id) } }
    }
}

/// The windows on screen, to know when a game's own has opened. Reads their
/// size and owner only, which macOS allows without asking.
enum GameWindows {
    struct Window: Sendable { let number: Int, pid: Int32, isGame: Bool }
    static func visible() async -> [Window] {
        await Task.detached(priority: .utility) {
            let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            var commands: [Int32: String] = [:]
            return all.compactMap { w in
                guard let n = w[kCGWindowNumber as String] as? Int, let pid = w[kCGWindowOwnerPID as String] as? Int32,
                      let b = w[kCGWindowBounds as String] as? [String: CGFloat], b["Width"] ?? 0 >= 320, b["Height"] ?? 0 >= 200 else { return nil }
                // Only programs Wine runs have no Mac app behind them.
                if NSRunningApplication(processIdentifier: pid)?.bundleIdentifier != nil { return Window(number: n, pid: pid, isGame: false) }
                let command = commands[pid] ?? Self.command(of: pid)
                commands[pid] = command
                return Window(number: n, pid: pid, isGame: isGame(command))
            }
        }.value
    }
    /// A Windows program that isn't Steam's or Wine's own.
    static func isGame(_ command: String) -> Bool {
        let c = command.lowercased().replacingOccurrences(of: "\\", with: "/")
        guard c.contains(".exe") else { return false }
        return !["/steam.exe", "steamwebhelper.exe", "steamservice.exe", "explorer.exe", "winedevice.exe", "wineboot.exe", "gameoverlayui.exe", "winedbg.exe"].contains { c.contains($0) }
    }
    private static func command(of pid: Int32) -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(filePath: "/bin/ps"); p.arguments = ["-ww", "-o", "command=", "-p", "\(pid)"]
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
}

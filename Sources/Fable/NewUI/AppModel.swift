import AppKit
import Combine
import SwiftUI

enum Page: Codable, Hashable { case game, covers, upkeep, bottles, bottle(UUID) }

enum Sheet: Identifiable, Hashable {
    case add, addFile(URL), uninstall(String), deleteBottle(UUID), forceStop(UUID), goBack(UUID), rename(UUID), replaceKept(UUID)
    case why(String), report(String), options(String), pictures(String), triggers(String), bottleTriggers(UUID)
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
    /// Steam games asked for with Fable's own Install and not on the list yet.
    /// They join it whatever the setting for games installed in Steam says,
    /// even if Fable was closed while they downloaded.
    var wanted: Set<Int> = []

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
        wanted = (try? c.decode(Set<Int>.self, forKey: .wanted)) ?? []
    }
}

/// Fable's managers, as the new interface uses them.
@MainActor struct Kit {
    let bottles: BottleManager, launcher: GameLauncher, activity: ActivityMonitor, stats: GameStatsStore
    let settings: SettingsManager, mac: NativeGamesStore, owned: SteamOwnedStore
    let quirks: QuirkService, recipes: UserRecipeStore, art: ArtworkStore, toasts: ToastCenter
    let wine: WineManager, disk: BottleDiskUsageStore, metrics: RunningGameMetricsStore, tricks: WinetricksManager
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
    /// Goes up when a bottle or a setting changed. The managers aren't
    /// observable themselves, so whatever a screen reads from them has to go
    /// through here (`bottles`, `bottle(_:)`, `entry(_:)`, `settings`), or a
    /// changed setting is saved and never shown.
    private var changes = 0
    private struct Shown: Equatable { let bottles: [Bottle], settings: AppSettings, accounts: [String], restorePoints: Int, unreadable: [Unreadable] }
    @ObservationIgnored private var shown: Shown?
    private(set) var launch: Launch?
    /// Downloads Steam is working on, by Steam's number for the game.
    private(set) var installs: [Int: SteamInstall] = [:]
    /// Asked of Steam from here, and not yet seen in its files.
    private(set) var asked: Set<Int> = []
    /// Installed by a bottle's Steam in another of its libraries, such as one
    /// on another drive. Only Steam itself can start those.
    private(set) var elsewhere: [Int: Bottle.ID] = [:]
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
    /// Per bottle, and under nil the Mac's own Steam. Less what a bottle's
    /// shelf says was deleted since: that can be known a little earlier.
    @ObservationIgnored private var installedIn: [Bottle.ID?: Set<Int>] = [:]
    private var stillInstalled: Set<Int> {
        installedIn.reduce(into: Set()) { all, one in
            let shelf = one.key.flatMap { kit.bottles.bottle(with: $0) }?.steamShelvedGames ?? []
            all.formUnion(one.value.subtracting(shelf.map(\.appID)))
        }
    }
    /// Steam's numbers for each folder it installed a game in. Most games in a
    /// bottle's record have no number of their own. Some games share a folder.
    @ObservationIgnored private var steamFolders: [Bottle.ID: [String: Set<Int>]] = [:]
    /// Games the player stopped here: whatever code they end with is no crash.
    /// Graphics choices being set up; the page shows them at once.
    private(set) var graphicsAsked: [Game.ID: GraphicsChoice] = [:]
    @ObservationIgnored private var graphicsQueue: [Game.ID: [GraphicsChoice]] = [:]
    struct GraphicsChoice: Equatable {
        let id = UUID()
        let backend: GraphicsBackend?
    }
    /// What waits for the answer to `Sheet.replaceKept`.
    @ObservationIgnored var goOn: (() -> Void)?
    @ObservationIgnored private var stopped: Set<Game.ID> = []
    /// Games that went on without the program Fable started.
    @ObservationIgnored private var handedOver: Set<String> = []
    @ObservationIgnored private var startedAt: [Game.ID: Date] = [:]
    @ObservationIgnored private var uninstalling: [String: (bottle: Bottle.ID, game: Game.ID, steam: Int, name: String)] = [:]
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
        // Nothing of Fable's own says when a Mac game opens or quits. The
        // system announces only some apps, so follow its list of what runs.
        NSWorkspace.shared.publisher(for: \.runningApplications).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.followMacGames() } }.store(in: &watching)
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
    private func followMacGames() {
        guard !kit.mac.games.isEmpty else { return }
        let open = Set(kit.mac.games.filter(kit.mac.isRunning).map { "mac:\($0.id.uuidString)" })
        if open != Set(games.filter { $0.isMac && $0.running }.map(\.id)) { changed() }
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
        let now = Shown(bottles: bottles, settings: settings, accounts: listedAccounts, restorePoints: kit.bottles.restorePointChanges, unreadable: unreadableNow)
        if now != shown {
            if shown != nil { changes += 1 }
            shown = now
        }
        var out: [Item] = []
        for t in LibraryTitles.titles(LibraryIndex.entries(from: bottles)) {
            let e = LibraryTitles.choose(
                t, preferredBottle: settings.preferredBottleByTitle[t.key].flatMap(UUID.init(uuidString:)),
                lastPlayed: { kit.stats.stats[$0.game.id]?.lastPlayedAt }, confidence: { self.assess($0).confidence })
            let stats = kit.stats.stats[e.game.id], a = assess(e)
            let exe = (e.game.executablePath.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent.lowercased()
            out.append(Item(
                id: t.key, name: e.game.name, place: .bottle(e.bottle.id, e.game.id), steamID: e.game.storeAppID ?? e.game.steamAppID ?? (t.key.hasPrefix("steam:") ? Int(t.key.dropFirst(6)) : nil) ?? steamNumber(of: e.game, in: e.bottle.id),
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
            let here = Set(out.compactMap(\.steamID)).union(stillInstalled)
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
        // Given up on too early: it runs after all.
        if let l = launch, case .failed = l.state, game(l.game)?.running == true { launch = nil }
        asked.subtract(out.filter(\.installed).compactMap(\.steamID))
    }
    /// Steam's number for a game by its folder, unless it shares that with another.
    private func steamNumber(of g: Game, in bottle: Bottle.ID) -> Int? {
        guard let folder = Self.steamFolder(of: g.executablePath), let ids = steamFolders[bottle]?[folder], ids.count == 1 else { return nil }
        return ids.first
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
        case .caveat, .limited: .might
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
        if let setup = GameRecipeCatalog.all.first(where: { Self.plain($0.name) == n }) {
            // One without recorded play behind it is a suggestion, not a test.
            return setup.isConfirmed ? (.likely, "Fable has a setup for it that was tested on a Mac.")
                : (.unknown, "Fable has a setup to suggest, but no test of it yet. Installing it is the way to find out.")
        }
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
    var accounts: [String] { _ = changes; return listedAccounts }
    private var listedAccounts: [String] {
        let settings = kit.settings.settings
        guard settings.steamOwnedEnabled else { return [] }
        return kit.owned.knownAccountIDs(saved: settings.steamOwnedSteamID).filter { kit.owned.fetchedAt(for: $0) != nil }.map(kit.owned.displayName(of:))
    }
    func owner(_ g: Item) -> String? {
        guard accounts.count > 1, !g.owners.isEmpty else { return nil }
        return g.owners.count == accounts.count && g.owners.count == 2 ? "Both accounts" : g.owners.joined(separator: ", ")
    }
    /// Something was typed and nothing in the library fits it.
    var noMatch: Bool { !query.isEmpty && listed.isEmpty }
    /// As they are now, for a screen to read and follow.
    var bottles: [Bottle] { _ = changes; return kit.bottles.bottles }
    /// A bottle, or all of them, that is on the disk and can't be read. Fable
    /// leaves such a folder alone, and so does everything here.
    struct Unreadable: Identifiable, Equatable {
        let name: String, why: String, folder: URL
        var id: URL { folder }
    }
    var unreadable: [Unreadable] { _ = changes; return unreadableNow }
    private var unreadableNow: [Unreadable] {
        let b = kit.bottles, all = b.bottlesDirectory
        return (b.couldNotListBottles ? [Unreadable(name: L10n.string("bottle.unreadable.list.title"), why: L10n.string("bottle.unreadable.list"), folder: all)] : [])
            + b.unreadableBottles.map { Unreadable(name: $0.name ?? $0.folder, why: $0.reason.explanation, folder: all.appending(path: $0.folder)) }
    }
    func bottle(_ id: UUID) -> Bottle? { _ = changes; return kit.bottles.bottle(with: id) }
    var settings: AppSettings { _ = changes; return kit.settings.settings }
    func restorePoint(_ id: UUID) -> RestorePoint? { _ = changes; return kit.bottles.restorePoint(for: id) }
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
    /// A no to one of Fable's own questions isn't a problem.
    func problem(_ error: Error) { if !(error is CancellationError) { kit.toasts.error(error.localizedDescription) } }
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
        guard !g.running else { return }
        // A store has its own window and stays open beside the games, so it
        // isn't a game being played.
        if g.isStore { openStore(g, e.game, in: e.bottle); return }
        if let l = launch, l.live { if l.game != id { say("\(game(l.game)?.name ?? "A game") is still open. Quit it first.") }; return }
        open(id)
        handedOver.remove(id)
        openedStores = []
        launch = Launch(game: id, steps: needsSteam(e.game) ? LaunchStep.allCases : [.ready, .game])
        stopped.remove(e.game.id)
        let before = launching
        launching = Task { [weak self] in
            // One that was cancelled may still be letting go of the bottle.
            await before?.value
            guard let self else { return }
            // The last run may still be on Fable's books, and Fable starts a
            // game only once.
            await leftTheBooks(e.game.id)
            guard !Task.isCancelled else { return }
            // How the last run ended says nothing about this one.
            s.crashed[id] = nil
            await run(e.game, in: e.bottle, id: id)
        }
    }
    /// Opened by the player while a game was starting. Some leave Fable's books
    /// at once, because their first program only starts the real one.
    @ObservationIgnored private var openedStores: Set<Game.ID> = []
    private func leftTheBooks(_ id: Game.ID) async {
        for _ in 0..<80 where kit.launcher.running[id].map({ !$0.isRunning }) == true && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(500)) }
    }
    private func openStore(_ g: Item, _ store: Game, in bottle: Bottle) {
        open(g.id)
        if (store.executablePath as NSString).lastPathComponent.lowercased() == "steam.exe" { openSteam(in: bottle.id); return }
        say("Opening \(g.name).")
        attempt { [self] in
            openedStores.insert(store.id)
            await leftTheBooks(store.id)
            try await kit.launcher.launchSmart(store, in: self.bottle(bottle.id) ?? bottle)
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
            let started = try await kit.launcher.launchSmart(game, in: bottle)
            steps.cancel()
            guard started else { launch?.state = .cancelled; return }
        } catch {
            steps.cancel()
            if !Task.isCancelled { launch?.state = error is CancellationError ? .cancelled : .failed(error.localizedDescription) }
            return
        }
        if Task.isCancelled {
            // Cancelled too late to stop the start itself, so stop what it started.
            closeWhatOpens(of: game, in: bottle, id: id)
            return
        }
        to(.game)
        await follow(game, in: bottle, id: id, known: known)
    }
    /// From the program starting to the game ending: when its window appears,
    /// and when nothing of it is left.
    private func follow(_ game: Game, in bottle: Bottle, id: String, known: Set<Int>) async {
        let began = Date(), places = places(of: game, in: bottle)
        var opened: Date?, gone = 0, alone = 0
        while !Task.isCancelled, launch?.game == id, launch?.live == true {
            let mine = kit.launcher.running[game.id].map(\.isRunning) == true
            // Reading the process list is work the Mac could spend on the game,
            // so only while waiting for it or while Fable is in front.
            if opened == nil || !mine || NSApp.isActive {
                let here = await Self.programs(in: bottle.id)
                if !mine {
                    let alive = here.contains { $0.belongs(toAnyOf: places) || $0.pid == launch?.window }
                    gone = alive ? 0 : gone + 1
                    alone = alive ? alone + 1 : alone
                    // Running well without the program Fable started, which
                    // was a launcher, or a game that Steam started again. How
                    // that one ended says nothing about the game.
                    if alone == 3 { handedOver.insert(id); s.crashed[id] = nil }
                    // Steam can take a minute to start a game again.
                    let failed = s.crashed[id].map { !$0.isEmpty } == true
                    let patience = opened != nil ? 2 : needsSteam(game) && !failed && here.contains { $0.name == "steam.exe" } ? 90 : 8
                    if gone >= patience { break }
                } else { gone = 0 }
                // A store opened meanwhile, or another game, has a new window too.
                let others = bottle.games.filter { $0.id != game.id && (kit.launcher.isRunning($0.id) || openedStores.contains($0.id)) }.map(\.executablePath)
                let mayBe = here.filter { $0.belongs(toAnyOf: places) || !$0.belongs(toAnyOf: others) }
                if opened == nil, let w = await GameWindows.visible().first(where: { w in !known.contains(w.number) && w.isGame && mayBe.contains { $0.pid == w.pid } }) {
                    opened = Date()
                    launch?.window = w.pid
                    s.starts[id] = max(1, Int(Date().timeIntervalSince(launch?.began ?? began)))
                } else if opened == nil, mine || gone == 0, Date().timeIntervalSince(began) > 180 { opened = Date() }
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
    private func places(of game: Game, in bottle: Bottle) -> [String] {
        WineProgram.places(ofGameAt: game.executablePath, driveC: kit.bottles.driveCDirectory(for: bottle))
    }
    nonisolated private static func programs(in bottle: Bottle.ID) async -> [WineProgram] {
        await Task.detached(priority: .utility) { WineProgram.running().filter { $0.isIn(bottle) && !$0.isHelper } }.value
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
            guard code != 0, code != 15, !quit, let key = games.first(where: { if case .bottle(_, id) = $0.place { true } else { false } })?.id, !handedOver.contains(key) else { continue }
            if Self.isCrash(code: code, seconds: seconds, known: false, stopped: quit) { s.crashed[key] = "" }
            guard let log = kit.launcher.lastLog[id] else { continue }
            Task {
                let found = await Task.detached { GameDoctor.diagnose(logFile: log) }.value.first { $0.severity != .info }
                guard let found, Self.isCrash(code: code, seconds: seconds, known: true, stopped: quit), !handedOver.contains(key) else { return }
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
        guard let e = game(l.game).flatMap(entry) else { return }
        stopped.insert(e.game.id)
        if l.step == .game { closeWhatOpens(of: e.game, in: e.bottle, id: l.game) }
        else if kit.launcher.isRunning(e.game.id) { kit.launcher.stop(e.game.id) }
    }
    /// Stops a game whose start was cancelled after it had begun. Steam may
    /// still be about to open it, so this waits for that too.
    private func closeWhatOpens(of game: Game, in bottle: Bottle, id: String) {
        let onBooks = kit.launcher.isRunning(game.id), places = places(of: game, in: bottle)
        let cancelled = launch?.game == id ? launch?.began : nil
        Task { [weak self] in
            let first = await Self.programs(in: bottle.id).filter { $0.belongs(toAnyOf: places) }
            guard let self else { return }
            if onBooks { kit.launcher.stop(game.id) } else if !first.isEmpty { kit.launcher.stopSmart(game, in: bottle) }
            guard needsSteam(game) else { return }
            let old = Set(first.map(\.pid))
            var closed = false
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(1))
                // Pressing Play on it again means it is wanted after all.
                // So does another game from the same folder: they can't be told apart.
                if let l = launch, l.began != cancelled, l.game == id || self.game(l.game).flatMap(entry).map({
                    WineProgram(pid: 0, prefix: "", path: WineProgram.windowsPath(ofGameAt: $0.game.executablePath), engine: "").belongs(toAnyOf: places)
                }) == true { return }
                let here = await Self.programs(in: bottle.id), mine = here.filter { $0.belongs(toAnyOf: places) }
                if mine.contains(where: { !old.contains($0.pid) }), !closed { closed = true; kit.launcher.stopSmart(game, in: bottle) }
                // Steam starts it again once. A later start is the player's.
                else if closed, mine.isEmpty { return }
                else if mine.isEmpty, !here.contains(where: { $0.name == "steam.exe" }) { return }
            }
        }
    }
    func quit(_ id: String) {
        guard let g = game(id), let e = entry(g) else { return }
        stopped.insert(e.game.id)
        // The copy that runs may be in another bottle than the one shown.
        let there = kit.bottles.bottles.flatMap { b in b.games.map { (b, $0) } }
            .first { LibraryTitles.identity(of: $0.1) == LibraryTitles.identity(of: e.game) && isOpen($0.1, in: $0.0) }
        let (bottle, program) = there ?? (e.bottle, e.game)
        kit.launcher.stopSmart(program, in: bottle)
        // A launcher's game can be in a folder of its own. Its window is known.
        guard launch?.game == id, let window = launch?.window else { return }
        Task { for p in await Self.programs(in: bottle.id) where p.pid == window && p.name != "steam.exe" { kill(p.pid, SIGTERM) } }
    }
    func showGame() { if let pid = launch?.window { NSRunningApplication(processIdentifier: pid)?.activate() } }
    func answer(_ id: String, _ a: String) { s.answers[id] = a }
    /// The main button, for Return.
    func main() {
        guard !noMatch, let g = selected else { return }
        if g.installed { play(g.id) } else { open(g.id) }
    }

    // MARK: Steam

    /// What Steam's own files say, read off the main thread.
    private struct SteamFiles: Sendable {
        var each: [Bottle.ID?: Set<Int>] = [:], busy: [Int: SteamInstall] = [:], folders: [Bottle.ID: [String: Set<Int>]] = [:]
        var held: [Bottle.ID: Set<Int>] = [:], elsewhere: [Int: Bottle.ID] = [:]
    }
    /// Every game Steam has finished or is downloading, in any bottle.
    func readSteam(processes: @escaping @Sendable () -> [String] = ProcessActivity.runningCommands) async {
        let steams = kit.bottles.bottles.compactMap { b in kit.bottles.steamRoot(for: b).map { (id: b.id, root: $0, driveC: kit.bottles.driveCDirectory(for: b)) } }
        let mac = SteamAppManifest.nativeSteamRoot()
        // Only games the player owns are offered to install, so only then does
        // it matter what is on other drives.
        let owned = kit.settings.settings.steamOwnedEnabled
        // Reading the process list is work the Mac could spend on a game.
        let before = installs, playing = launch?.live == true
        let files = await Task.detached(priority: .utility) { () -> SteamFiles in
            var f = SteamFiles()
            for s in steams { f.each[s.id] = SteamOwnedGames.installedAppIDs(steamRoot: s.root) }
            if let mac { f.each[nil] = SteamOwnedGames.installedAppIDs(steamRoot: mac) }
            for s in steams {
                for library in owned ? SteamRecords.otherLibraries(steamRoot: s.root, driveC: s.driveC) : [] {
                    for id in SteamOwnedGames.installedAppIDs(steamRoot: library) { f.elsewhere[id] = s.id }
                    for text in SteamRecords.texts(in: library) ?? [] { if let (id, i) = SteamInstall.parse(text) { f.busy[id] = i; f.busy[id]?.bottle = s.id } }
                }
                guard let ids = SteamRecords.ids(in: s.root), let texts = SteamRecords.texts(in: s.root) else { continue }
                f.held[s.id] = ids
                for text in texts {
                    if let (id, i) = SteamInstall.parse(text) { f.busy[id] = i; f.busy[id]?.bottle = s.id }
                    if let id = SteamAppManifest.value(of: "appid", in: text).flatMap({ Int($0) }), let d = SteamAppManifest.value(of: "installdir", in: text) { f.folders[s.id, default: [:]][d.lowercased(), default: []].insert(id) }
                }
            }
            let commands = f.busy.isEmpty || playing ? nil : processes()
            for (id, i) in f.busy { f.busy[id]?.steamOpen = commands.map { SteamInstall.isSteamOpen(in: i.bottle, commands: $0) } ?? before[id]?.steamOpen ?? true }
            return f
        }.value
        let each = files.each, busy = files.busy, folders = files.folders, held = files.held
        let done = each.values.reduce(into: Set<Int>()) { $0.formUnion($1) }
        installedIn = each
        // One that was being installed from here and is done: put it in the
        // list now, not at the next half-minute look.
        if !done.isDisjoint(with: asked.union(installs.keys).union(s.wanted)) {
            for b in kit.bottles.bottles {
                let changes = await kit.bottles.syncSteamLibrary(for: b.id, addNew: kit.settings.settings.autoAddSteamGames, asked: s.wanted.intersection(each[b.id] ?? []))
                if !changes.deleted.isEmpty { say(L10n.string("steam.deleted", changes.deleted.joined(separator: ", "), b.name)) }
            }
            // Kept until it's really there: Steam may not have written down yet
            // how the game starts.
            let listed = Set(kit.bottles.bottles.flatMap { b in b.games.flatMap { g -> Set<Int> in
                g.storeAppID.map { [$0] } ?? Self.steamFolder(of: g.executablePath).flatMap { folders[b.id]?[$0] } ?? []
            } })
            if !s.wanted.isDisjoint(with: listed) { s.wanted.subtract(listed) }
        }
        asked.subtract(busy.keys); asked.subtract(done)
        if busy != installs { installs = busy }
        // It can't join the list from there, so stop waiting for it.
        if files.elsewhere != elsewhere { elsewhere = files.elsewhere }
        asked.subtract(elsewhere.keys)
        if !s.wanted.isDisjoint(with: elsewhere.keys) { s.wanted.subtract(elsewhere.keys) }
        // A game Steam has removed leaves the list, and may come back later.
        // Only the bottle it was deleted from counts: another may still have it.
        for (id, u) in uninstalling where held[u.bottle].map({ !$0.contains(u.steam) }) ?? (bottle(u.bottle) == nil) {
            uninstalling[id] = nil
            guard bottle(u.bottle) != nil else { continue }
            // Already gone means following Steam's library took it off, and said so.
            do { if try await kit.bottles.removeUninstalledSteamGame(u.game, appID: u.steam, from: u.bottle) { say("\(u.name) is uninstalled.") } } catch { problem(error) }
        }
        // Finished: Fable's own Steam sync adds it to a bottle within half a minute.
        if done != steamInstalled || folders != steamFolders { steamInstalled = done; steamFolders = folders; rebuild() }
    }
    /// The bottles with Steam: those an owner signed in to first, and among
    /// equals one whose Steam window can be seen.
    func steamBottles(for g: Item) -> [Bottle] {
        let owners = Set(kit.owned.titles(for: kit.owned.knownAccountIDs(saved: kit.settings.settings.steamOwnedSteamID)).first { $0.appID == g.steamID }?.ownerIDs ?? [])
        let all = kit.bottles.steamBottleAccounts()
        let seen = all.filter { !GameLauncher.steamWindowIsBlack(on: $0.item.graphicsBackend) } + all.filter { GameLauncher.steamWindowIsBlack(on: $0.item.graphicsBackend) }
        return SteamOwnedGames.preferring(seen, owners: Array(owners))
    }
    /// Whether Steam was put in a bottle, even if it hasn't been opened there yet.
    func hasSteam(_ b: Bottle) -> Bool { FileManager.default.fileExists(atPath: kit.bottles.driveCDirectory(for: b).appending(path: SteamPaths.exeRelative).path) }
    func install(_ id: String, in bottle: Bottle.ID? = nil) {
        guard let g = game(id), !g.installed, let app = g.steamID else { return }
        if let there = elsewhere[app] { openSteam(in: there); return }
        guard let b = bottle.flatMap(self.bottle) ?? steamBottles(for: g).first else {
            // A Steam that was only just set up still has to fetch the rest of itself.
            if let new = bottles.first(where: { $0.status == .ready && hasSteam($0) }) { openSteam(in: new.id); say("Steam has to finish updating first. Sign in there, then try again.") }
            else { sheet = .newBottle; say("It needs a bottle with Steam in it. Make one here first.") }
            return
        }
        open(id); asked.insert(app); s.wanted.insert(app)
        attempt { [self] in
            do { try await steam("steam://install/\(app)", in: b) } catch { asked.remove(app); s.wanted.remove(app); throw error }
        }
    }
    /// Hands one of Steam's own links to the Steam in a bottle, which asks the player itself.
    private func steam(_ link: String, in bottle: Bottle) async throws {
        guard var client = GameLauncher.steamClient(in: bottle, driveC: kit.bottles.driveCDirectory(for: bottle)) else { throw GameLaunchError.noSteamClient(bottle.name) }
        // On Wine 11 its window would be black, so it opens on Wine 10.
        if GameLauncher.steamWindowIsBlack(on: client.graphicsBackend ?? bottle.graphicsBackend) {
            // The one that runs may be the hidden one on Wine 11.
            if kit.launcher.engine(ofRunning: client, in: bottle) != .sikarugir || !kit.launcher.steamReallyRuns(client, in: bottle) { try await kit.launcher.openSteamWindowOnWine10(in: bottle) }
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
        guard g.fromSteam else { takeOffList(id); return }
        attempt { [self] in
            // Steam can only uninstall what it has a record of here. Without
            // one it would look uninstalled before anyone confirmed anything.
            let root = kit.bottles.steamRoot(for: e.bottle), known = g.steamID
            let apps = await Task.detached(priority: .userInitiated) { root.map { SteamRecords.apps(for: e.game, known: known, steamRoot: $0) } ?? [] }.value
            guard let app = apps.first, apps.count == 1 else {
                kit.toasts.show(apps.isEmpty ? "Steam in \(e.bottle.name) has no record of \(g.name), so it can’t uninstall it. You can still take it off the list."
                    : "\(g.name) shares its folder with another game, and Fable can’t tell which is which. Uninstall it in Steam’s own window.", seconds: 8)
                return
            }
            try await steam("steam://uninstall/\(app)", in: e.bottle); uninstalling[id] = (e.bottle.id, e.game.id, app, g.name); say("Steam asks you to confirm.")
        }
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
    /// Which Wine draws this game. Moving a bottle to a newer Wine, or putting
    /// DXVK in it, can't be taken back, so Fable saves the way back first.
    /// Asks first when that would replace what the last "Go back" kept.
    func setGraphics(_ g: Item, _ backend: GraphicsBackend?, replacingKept: Bool = false, then: (() -> Void)? = nil) {
        guard let e = entry(g) else { return }
        do { try kit.launcher.refuseWhileHeld(e.bottle) } catch { problem(error); return }
        let from = e.game.graphicsBackend ?? e.bottle.graphicsBackend, to = backend ?? e.bottle.graphicsBackend
        // Without its own files in the bottle, no Direct3D game starts on DXVK.
        let needsDXVK = to == .dxvk && kit.tricks.needsDXVK(in: e.bottle, bottleManager: kit.bottles)
        if !replacingKept, RestorePoints.reasonToSave(from: from, to: to, installsDXVK: needsDXVK) != nil, kit.bottles.undoneStateLoss(for: e.bottle.id) != nil {
            goOn = { [weak self] in self?.setGraphics(g, backend, replacingKept: true, then: then) }
            sheet = .replaceKept(e.bottle.id)
            return
        }
        if needsDXVK, kit.tricks.installing[e.bottle.id]?.isEmpty == false { say("Fable is still installing something in \(e.bottle.name). Try again in a minute."); return }
        let asked = GraphicsChoice(backend: backend)
        graphicsQueue[e.game.id, default: []].append(asked)
        graphicsAsked[e.game.id] = asked
        attempt { [self] in
            // One that was refused gives way to the one still being set up.
            defer {
                graphicsQueue[e.game.id]?.removeAll { $0 == asked }
                graphicsAsked[e.game.id] = graphicsQueue[e.game.id]?.last
            }
            let working = needsDXVK ? kit.toasts.startProgress("Installing DXVK in \(e.bottle.name). It can take a few minutes.") : nil
            defer { if let working { kit.toasts.endProgress(working) } }
            try await kit.launcher.saveRestorePointIfNeeded(in: e.bottle, from: from, to: to, installsDXVK: needsDXVK, replacingUndo: replacingKept)
            if needsDXVK {
                try await kit.launcher.whileInstalling(in: e.bottle, agreed: true) {
                    try await kit.wine.ensureWineInstalled()
                    try await kit.tricks.installDXVKIfNeeded(in: e.bottle, bottleManager: kit.bottles, wineManager: kit.wine)
                }
            }
            // Another choice made during the install wins.
            guard graphicsAsked[e.game.id] == asked else { return }
            graphicsQueue[e.game.id] = nil
            // Settled: a choice only a newer Fable knows no longer counts.
            edit(g) { $0.graphicsBackend = backend; $0.kept.settle(Game.CodingKeys.graphicsBackend) }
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
        if let unknown = e.bottle.unknownBackend(for: e.game) {
            checks.append(Check(title: "What runs it", detail: "Set to “\(unknown)”, which this Fable doesn’t know.", ok: false))
            return Diagnosis(checks: checks, answer: "A newer Fable chose that. Choose something else next to Graphics, under Technical settings.", fix: nil)
        }
        if kit.launcher.missingEngine(for: backend, in: e.bottle, afterDownload: true) != nil {
            checks.append(Check(title: "What runs it", detail: "The version this bottle uses isn’t on this Mac. Press Play, and Fable fetches it, or asks you if it can’t.", ok: false))
        } else { switch kit.launcher.engineTest(for: backend, in: e.bottle) {
        case .checked: checks.append(Check(title: "What runs it", detail: "\(backend.shortName) passed Fable’s test on this Mac."))
        case .failed: checks.append(Check(title: "What runs it", detail: "\(backend.shortName) failed Fable’s test on this Mac.", ok: false))
        case nil: checks.append(Check(title: "What runs it", detail: "\(backend.shortName). Not tested on this Mac yet."))
        } }
        let quirks = kit.quirks.findings(forGameNamed: g.name)
        if let q = quirks.first(where: { $0.severity != .info }) { checks.append(Check(title: "Known about this game", detail: q.title, ok: q.severity != .knownBlocker)) }
        let key = e.bottle.runtime?.engineKey(for: backend)
        if let stats = kit.stats.stats[e.game.id], let key, stats.versionByEngine?[key] != nil {
            let updated = stats.wasUpdated(sinceOn: key)
            checks.append(Check(title: "The game’s version", detail: updated ? "It was updated since it last ran well here. An update can break a game." : "The one that last ran well here.", ok: !updated || g.crash == nil))
        }
        // What Fable wrote down about the run outlives the log, and the app.
        let run = lastRun(g), latest = kit.launcher.lastLog[e.game.id], bottleName = e.bottle.name, gameName = e.game.name
        let (log, all) = await Task.detached { () -> (URL?, [CompatibilityFinding]) in
            let log = latest ?? run.flatMap { ProblemReport.log(of: $0, in: AppPaths.logs) } ?? Self.newestLog(bottle: bottleName, game: gameName)
            return (log, ProblemReport.findings(of: run, log: log, extra: []) ?? [])
        }.value
        var found = all.filter { $0.severity != .info }
        if let c = kit.stats.crossBackendCrash(e.game.id) { found.insert(GameDoctor.crossBackendFinding(signature: c.signature, backends: c.backends.map { GraphicsBackend(rawValue: $0)?.shortName ?? $0 }), at: 0) }
        checks.append(Check(title: "The last run", detail: log == nil && run == nil ? "No record of one." : found.first?.title ?? (g.crash != nil ? "It stopped, and left no message Fable recognizes." : "Nothing in its record that Fable knows as a problem."), ok: found.isEmpty && g.crash == nil))
        if !there { return Diagnosis(checks: checks, answer: "Install the game again, or in Steam choose “Verify integrity of game files”.", fix: nil) }
        if let b = quirks.first(where: { $0.severity == .knownBlocker }) { return Diagnosis(checks: checks, answer: b.detail, fix: nil) }
        let advice = BackendRecommendation.make(recipe: kit.recipes.recipe(forExecutablePath: e.game.executablePath) ?? GameRecipeCatalog.recipe(forExecutablePath: e.game.executablePath), findings: found, crossOverAvailable: false)
        if let advice, advice.reason != .flagship, advice.backend != backend { return Diagnosis(checks: checks, answer: advice.text, fix: advice.backend) }
        if let f = found.first { return Diagnosis(checks: checks, answer: [f.detail, f.suggestion].filter { !$0.isEmpty }.joined(separator: " "), fix: nil) }
        return Diagnosis(checks: checks, answer: g.crash != nil ? "Fable doesn’t know how to fix this one. Trying again sometimes works." : "Fable found nothing wrong.", fix: nil)
    }
    /// What Fable wrote down about the last time it ran.
    func lastRun(_ g: Item) -> RunRecord? { entry(g).flatMap { kit.launcher.runs?.last[$0.game.id] } }
    /// Log names end in the date and time, so the newest sorts last.
    nonisolated static func newestLog(bottle: String, game: String, in folder: URL = AppPaths.logs) -> URL? {
        let name = GameInstaller.logName(bottle, game), start = name.dropLast("00000000-000000.log".count)
        return (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
            .filter { $0.lastPathComponent.hasPrefix(start) && $0.lastPathComponent.count == name.count }.max { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: Bottles

    func duplicate(_ b: Bottle) {
        guard b.status == .ready else { say("\(b.name) isn’t finished setting up. Repair it first."); return }
        guard kit.launcher.isBottleIdle(b), !kit.launcher.isLaunching(in: b.id) else { say("Close Steam and any game in \(b.name) first."); return }
        attempt { [self] in
            // Windows writes its settings to disk when it stops.
            try await kit.launcher.stopWine(in: b)
            var name = "\(b.name) Copy", n = 2
            while kit.bottles.bottles.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { name = "\(b.name) Copy \(n)"; n += 1 }
            _ = try kit.bottles.cloneBottle(b.id, newName: name); say("Duplicated as “\(name)”.")
        }
    }
    func forceStop(_ b: Bottle) {
        for g in b.games { stopped.insert(g.id) }
        kit.launcher.runs?.stopRequested(in: b.id)
        attempt { [self] in
            if let message = await WineProcesses.forceEnd(inPrefix: kit.bottles.prefixDirectory(for: b), ofBottle: b.name) { kit.toasts.error(message) } else { say("Everything in \(b.name) has stopped.") }
        }
    }
    /// The bottles in which anything of Wine's runs.
    func busyBottles() async -> Set<Bottle.ID> {
        let prefixes = bottles.map { ($0.id, kit.bottles.prefixDirectory(for: $0)) }
        return await Task.detached(priority: .userInitiated) {
            Set(prefixes.filter { !WineProcesses.running(inPrefix: $0.1).isEmpty }.map(\.0))
        }.value
    }
    func goBack(_ b: Bottle) {
        attempt { [self] in
            let p = try await kit.launcher.undoToRestorePoint(in: b)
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

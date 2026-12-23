import SwiftUI

enum Page: Codable, Hashable { case game, covers, upkeep, bottle(String) }

enum Sheet: Identifiable, Hashable {
    case add, confirmAdd(String), steam, forgetKey, uninstall(Int), deleteBottle(String), forceStop(String)
    case goBack(String), rename(String), exportBottle(String), newBottle, feedback, report(Int), triggers, why(Int)
    case testEngine(String), options(Int), share(Int), removeEngine(String)
    var id: Self { self }
}

/// What Fable remembers between launches.
struct Saved: Codable {
    var games: [Game] = []
    var bottles: [Bottle] = []
    var page = Page.game
    var selected: Int?
    var filter = "All", account = "Every account", coverAt: Int?
    var look = Look.dark, followMac = false
    var on: [String: Bool] = ["updates": true, "autoAdd": true, "owned": true, "covers": true, "reports": true, "choose": true, "gptk4": false]
    var watching: Set<Int> = []
    var setUp = false, signedIn = false, hasKey = false
    var removedEngines: Set<String> = []
}

@MainActor @Observable final class AppModel {
    var s = Saved() { didSet { store?(s) } }
    var query = ""
    var sheet: Sheet?
    /// Which window shows it: a sheet belongs over the window that asked.
    var sheetInSettings = false
    var toast: (id: UUID, text: String, undo: (() -> Void)?)?
    var launch: Launch?
    var installs: [Int: Install] = [:]
    var steamWindow = false
    @ObservationIgnored let engine: any PlayEngine
    @ObservationIgnored var store: ((Saved) -> Void)?
    /// A line for the test-session record. Never includes what was typed.
    @ObservationIgnored var note: (String) -> Void = { _ in }
    @ObservationIgnored private var launching: Task<Void, Never>?
    @ObservationIgnored private var installing: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored var coverClick = Date.distantPast
    static let accounts = ["TestPlayer", "Sibling"]

    init(engine: any PlayEngine) { self.engine = engine }

    // MARK: Library

    var games: [Game] { s.games }
    var selected: Game? { s.selected.flatMap(game) ?? listed.first }
    func game(_ id: Int) -> Game? { s.games.first { $0.id == id } }
    func change(_ id: Int, _ edit: (inout Game) -> Void) {
        if let i = s.games.firstIndex(where: { $0.id == id }) { edit(&s.games[i]) }
    }
    /// The list: by section, then most recently or most played, then by name.
    var listed: [Game] {
        let base = s.on["owned"] == false ? s.games.filter(\.installed) : s.games
        if query.isEmpty {
            return base.sorted {
                let a = Game.sections.firstIndex(of: $0.section)!, b = Game.sections.firstIndex(of: $1.section)!
                if a != b { return a < b }
                if let x = $0.lastPlayed, let y = $1.lastPlayed, x != y { return x > y }
                return $0.steamMinutes != $1.steamMinutes ? $0.steamMinutes > $1.steamMinutes : $0.name < $1.name
            }
        }
        return base.map { (Self.match($0.name, query), $0) }.filter { $0.0 > 0 }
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
    func owner(_ g: Game) -> String? {
        g.owners.isEmpty ? nil : g.owners.count > 1 ? "Both accounts" : Self.accounts[g.owners[0]]
    }

    /// Something was typed and nothing in the library fits it.
    var noMatch: Bool { !query.isEmpty && listed.isEmpty }

    // MARK: Moving around

    func open(_ id: Int, from: String = "list") { s.selected = id; s.page = .game; note("Opened \(game(id)?.name ?? "a game") from the \(from)") }
    func go(_ p: Page) {
        s.page = p
        switch p { case .covers: note("Opened All games"); case .upkeep: note("Opened Help"); case .bottle(let b): note("Opened bottle \(b)"); case .game: break }
    }
    func sheet(inSettings here: Bool) -> Binding<Sheet?> { Binding { self.sheetInSettings == here ? self.sheet : nil } set: { self.sheet = $0 } }
    func show(_ x: Sheet, inSettings: Bool = false) { sheetInSettings = inSettings; sheet = x; note("Opened “\(String(describing: x).components(separatedBy: "(")[0])”") }
    func step(_ d: Int) {
        let l = listed
        guard !l.isEmpty else { return }
        let i = l.firstIndex { $0.id == selected?.id } ?? -1
        s.selected = l[max(0, min(l.count - 1, i + d))].id
        s.page = .game
    }
    func say(_ text: String, undo: (() -> Void)? = nil) {
        toast = (UUID(), text, undo)
        toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(for: .seconds(undo == nil ? 4 : 7)); if !Task.isCancelled { toast = nil } }
    }

    // MARK: Install

    func install(_ id: Int) {
        guard let g = game(id), !g.installed, installs[id]?.problem != nil || installs[id] == nil else { return }
        installs[id] = Install()
        note("Pressed Install on \(g.name)")
        installing[id] = Task {
            for await e in engine.install(g) {
                if Task.isCancelled { return }
                switch e {
                case .progress(let p): installs[id] = p
                case .failed(let why): installs[id]?.problem = why; note("Install of \(g.name) failed: \(why)")
                case .done:
                    installs[id] = nil
                    change(id) { $0.installed = true }
                    note("\(g.name) finished installing")
                    if s.selected != id || s.page != .game { say("\(g.name) is ready to play.") }
                }
            }
        }
    }
    func cancelInstall(_ id: Int) {
        installing[id]?.cancel(); installs[id] = nil
        note("Cancelled the install of \(game(id)?.name ?? "a game")")
    }
    func uninstall(_ id: Int) {
        guard let g = game(id) else { return }
        if launch?.game == id, launch?.live == true { say("Quit \(g.name) first."); return }
        if g.owners.isEmpty { s.games.removeAll { $0.id == id }; s.selected = nil }
        else { change(id) { $0.installed = false; $0.lastPlayed = nil; $0.crashed = false; $0.clue = nil; $0.played = nil } }
        note("Uninstalled \(g.name)")
        say("\(g.name) is uninstalled.")
    }
    /// A game added from a file. Only the file's name is used.
    func addFile(name: String) {
        let id = -(s.games.map { -$0.id }.max().map { max($0, 0) } ?? 0) - 1
        s.games.append(Game(id: id, name: name, runs: .unknown, why: "Fable hasn’t seen this one before.", owners: [], sizeGB: 0.6, hasArt: false))
        open(id, from: "installer"); install(id)
    }

    // MARK: Play

    func play(_ id: Int) {
        guard let g = game(id) else { return }
        if let l = launch, l.live {
            if l.game != id { say("\(game(l.game)?.name ?? "A game") is still open. Quit it first.") }
            return
        }
        guard g.installed else { return }
        s.selected = id; s.page = .game
        launch = Launch(game: id)
        note("Pressed Play on \(g.name)")
        launching = Task {
            for await e in engine.launch(g, signedIn: { self.s.signedIn }) {
                if Task.isCancelled { return }
                switch e {
                case .began: launch?.stepBegan = Date()
                case .needsSignIn: launch?.needsSignIn = true; steamWindow = true; note("Steam asked for a sign-in")
                case .finished:
                    guard var l = launch else { return }
                    l.needsSignIn = false
                    l.times.append(Int(Date().timeIntervalSince(l.stepBegan).rounded()))
                    launch = l
                case .open:
                    launch?.state = .open
                    let t = Int(Date().timeIntervalSince(launch!.began))
                    change(id) { $0.lastPlayed = Date(); $0.crashed = false; $0.clue = nil; $0.usualStart = max(1, t) }
                    note("\(g.name) opened after \(t) s")
                case .crashed(let clue):
                    launch?.state = .crashed
                    change(id) { $0.crashed = true; $0.clue = clue; $0.lastPlayed = $0.lastPlayed ?? Date() }
                    note("\(g.name) stopped by itself")
                }
            }
        }
    }
    func cancelLaunch() {
        // A second click of a double-click on Play lands on Cancel: ignore it.
        guard let l = launch, l.state == .starting, Date().timeIntervalSince(l.began) > 0.6 else { return }
        launching?.cancel(); launch?.state = .cancelled; launch?.needsSignIn = false
        note("Cancelled the launch after \(Int(Date().timeIntervalSince(l.began))) s")
    }
    func quitGame() {
        guard let l = launch, l.state == .open else { return }
        launching?.cancel()
        let m = max(1, Int(Date().timeIntervalSince(l.began) / 60))
        change(l.game) { $0.minutes += m }
        launch?.state = .quit(minutes: m)
        note("Quit \(game(l.game)?.name ?? "the game")")
    }
    func answer(_ id: Int, _ a: String) { change(id) { $0.played = a }; note("Said \(game(id)?.name ?? "a game") played: \(a)") }
    /// The main button, for Return.
    func main() {
        guard !noMatch, let g = selected else { return }
        if g.installed { play(g.id) } else { open(g.id, from: "search") }
    }
    func flag(_ k: String) -> Binding<Bool> {
        Binding { self.s.on[k] ?? false } set: { self.s.on[k] = $0; self.note("Turned \(k) \($0 ? "on" : "off")") }
    }
    func bind<V>(_ first: Game, _ path: WritableKeyPath<Game, V>, _ what: String) -> Binding<V> {
        let id = first.id
        return Binding { self.game(id)?[keyPath: path] ?? first[keyPath: path] } set: { v in self.change(id) { $0[keyPath: path] = v }; self.note("Changed \(what) for \(first.name)") }
    }
    func bindBottle<V>(_ name: String, _ path: WritableKeyPath<Bottle, V>, _ what: String) -> Binding<V> {
        let first = s.bottles.first { $0.name == name } ?? Bottle(name: name)
        return Binding { (self.s.bottles.first { $0.name == name } ?? first)[keyPath: path] } set: { v in
            if let i = self.s.bottles.firstIndex(where: { $0.name == name }) { self.s.bottles[i][keyPath: path] = v }
            self.note("Changed \(what) for \(name)")
        }
    }
}

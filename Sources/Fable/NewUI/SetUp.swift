import Foundation

/// How much Fable shows, from the player's own answer in the first setup.
/// It never changes how games run, only what's in sight.
enum Level: String, Codable, CaseIterable {
    case new, some, expert
    /// The answer, as the player would say it.
    var answer: String { switch self { case .new: "This is new to me"; case .some: "I’ve done this before"; case .expert: "I know Wine well" } }
    var gives: String {
        switch self {
        case .new: "Your games, and the few choices most people use. Fable handles the rest."
        case .some: "Adds technical settings to each game, closed until you open them."
        case .expert: "Adds your bottles to the sidebar, and keeps every setting open."
        }
    }
    /// What Settings calls it.
    var name: String { switch self { case .new: "The basics"; case .some: "More"; case .expert: "Everything" } }
}

/// What the first setup asks of the Mac. Tests hand in their own.
@MainActor struct SetUpWork {
    /// Free space in bytes, or nil when macOS won't say.
    var room: @MainActor () -> Int64?
    /// Room for what isn't here yet.
    var needs: @MainActor (_ steam: Bool) -> Int64 = { _ in SetUp.needs }
    var hasRosetta: @MainActor () -> Bool
    var installRosetta: @MainActor () async throws -> Void
    var engine: @MainActor () async throws -> Void
    /// Throws when a small Windows program doesn't run.
    var test: @MainActor () async throws -> Void
    /// Makes the place games live in, or finds the one that's there.
    var bottle: @MainActor (_ steam: Bool, _ report: @escaping @MainActor (BottleProvisioner.Step) -> Void) async throws -> Bottle.ID
}

/// Work that can't be stopped halfway, like the engine download. Whoever
/// waits can leave at once; whoever comes next joins what's still going.
@MainActor final class Shared {
    private let work: @MainActor () async throws -> Void
    private var now: Task<Void, Error>?
    init(_ work: @escaping @MainActor () async throws -> Void) { self.work = work }
    func run() async throws {
        let t = now ?? Task { defer { now = nil }; try await work() }
        now = t
        // A stream ends for a cancelled reader, where a task's value makes it wait.
        let (ended, end) = AsyncThrowingStream<Void, Error>.makeStream()
        Task { end.finish(with: await t.result) }
        for try await _ in ended {}
        try Task.checkCancellation()
    }
}
private extension AsyncThrowingStream.Continuation where Failure == Error {
    func finish(with r: Result<Void, Error>) { switch r { case .success: finish(); case .failure(let e): finish(throwing: e) } }
}

/// Runs the first setup, one real step after the other.
@MainActor @Observable final class SetUp {
    enum Step: String {
        case room = "Checking there’s enough room", rosetta = "Getting Rosetta from Apple", engine = "Adding Windows support"
        case test = "Trying it with a small Windows program", windows = "Making a place for your games", steam = "Installing Steam"
    }
    struct Problem: LocalizedError { let text: String; var errorDescription: String? { text } }
    /// The engine, Windows and Steam take about 4 GB; downloads need some too.
    static let needs: Int64 = 6_000_000_000

    private(set) var steps: [Step] = []
    private(set) var at = 0
    private(set) var problem: String?
    /// Apple's licence is the player's to accept, so this waits for a click.
    private(set) var asksRosetta = false
    /// Windows is being written right now: stopping would leave half of it.
    private(set) var locked = false
    private(set) var bottle: Bottle.ID?
    private(set) var steam = true
    /// At work, or waiting for an answer about Rosetta or a problem.
    private(set) var running = false
    /// Whether the question beside it still waits for an answer.
    var asks = false
    var done: Bool { bottle != nil }
    @ObservationIgnored private let work: SetUpWork
    @ObservationIgnored private(set) var task: Task<Void, Never>?

    init(work: SetUpWork) { self.work = work }

    func start(steam: Bool, rosettaAgreed: Bool = false) {
        let before = task
        before?.cancel()
        self.steam = steam
        steps = [.room] + (work.hasRosetta() ? [] : [.rosetta]) + [.engine, .test, .windows] + (steam ? [.steam] : [])
        at = 0; problem = nil; asksRosetta = false; locked = false; bottle = nil; running = true
        task = Task {
            // One at a time: an earlier try may still be cleaning up.
            await before?.value
            guard !Task.isCancelled else { return }
            do { try await run(rosettaAgreed: rosettaAgreed) }
            catch { if !Task.isCancelled { problem = error.localizedDescription } }
            if !Task.isCancelled { locked = false }
        }
    }
    func again(rosettaAgreed: Bool = false) { start(steam: steam, rosettaAgreed: rosettaAgreed) }
    /// Forgets a finished result too: backing out opens nothing.
    func stop() { task?.cancel(); running = false; bottle = nil }

    private func run(rosettaAgreed: Bool) async throws {
        let needs = work.needs(steam)
        if let free = work.room(), free < needs {
            throw Problem(text: "Fable needs about \(needs.formatted(.byteCount(style: .file))) free, and this Mac has \(free.formatted(.byteCount(style: .file))). Make some room, then try again.")
        }
        if steps.contains(.rosetta) {
            go(.rosetta)
            // An earlier try may have finished it by now.
            if !work.hasRosetta() {
                guard rosettaAgreed else { asksRosetta = true; return }
                try await work.installRosetta()
                try Task.checkCancellation()
            }
        }
        go(.engine); try await work.engine(); try Task.checkCancellation()
        go(.test); try await work.test(); try Task.checkCancellation()
        go(.windows)
        let id = try await work.bottle(steam) { [weak self] s in
            guard let self, !Task.isCancelled else { return }
            locked = s == .creatingPrefix
            if case .installing(let what) = s, what.localizedCaseInsensitiveContains("steam") { go(.steam) }
        }
        try Task.checkCancellation()
        at = steps.count; bottle = id
    }
    private func go(_ s: Step) { if let i = steps.firstIndex(of: s) { at = max(at, i) } }
}

/// The real thing, on Fable's own managers.
extension SetUpWork {
    init(app: AppModel, sikarugir: SikarugirManager, dxmt: DXMTManager, gptk: GPTKManager, winetricks: WinetricksManager) {
        let kit = app.kit
        room = { (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage }
        hasRosetta = { Rosetta.isInstalled() }
        let rosetta = Shared { try await Rosetta.install() }
        installRosetta = { try await rosetta.run() }
        // Its installer only brings Steam.exe; the rest comes when Steam first
        // opens, so looking for all of Steam would miss a bottle just made.
        let hasSteam: @MainActor (Bottle) -> Bool = { app.hasSteam($0) }
        let usable: @MainActor (Bool) -> Bottle? = { steam in kit.bottles.bottles.first { $0.status == .ready && (!steam || hasSteam($0)) } }
        needs = { steam in
            let engines = sikarugir.isInstalled && (try? kit.wine.wineBinary()) != nil
            // The engines are about 2.5 GB with their downloads beside them.
            return (engines ? 0 : 2_500_000_000) + (usable(steam) != nil ? 0 : 3_500_000_000)
        }
        let engines = Shared {
            sikarugir.refresh()
            try await sikarugir.ensureInstalled()
            try await kit.wine.ensureWineInstalled()
        }
        engine = { try await engines.run() }
        let tried = Shared {
            if case .checked = kit.launcher.engineTest(for: .sikarugir, pins: [:]) { return }
            // Only a clear no stops the setup; "couldn't tell" doesn't.
            guard await kit.launcher.runCanary(backend: .sikarugir, pins: [:]).hasFailure else { return }
            throw SetUp.Problem(text: "The small Windows program didn’t run on this Mac. Restarting the Mac and trying again sometimes helps.")
        }
        test = { try await tried.run() }
        bottle = { steam, report in
            if let b = usable(steam) { return b.id }
            let maker = BottleProvisioner(bottleManager: kit.bottles, wineManager: kit.wine, dxmtManager: dxmt, gptkManager: gptk, winetricksManager: winetricks, settings: kit.settings.settings)
            // What an earlier try left when Fable was closed in the middle of it.
            if let id = app.s.unfinished, let b = kit.bottles.bottle(with: id), b.status != .ready { await maker.discard(id) }
            let template = steam ? BottleTemplateCatalog.all.first { $0.id == "steam-ready" }! : .ownGames
            var name = template.name, n = 2
            while kit.bottles.bottles.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { name = "\(template.name) \(n)"; n += 1 }
            let b = try kit.bottles.createBottle(name: name, windowsVersion: kit.settings.settings.defaultWindowsVersion)
            app.s.unfinished = b.id
            defer { if app.s.unfinished == b.id { app.s.unfinished = nil } }
            do {
                _ = try await maker.provision(b, from: template, report: report)
                try Task.checkCancellation()
                if steam, !hasSteam(b) {
                    throw SetUp.Problem(text: "Steam didn’t install. That’s usually the internet connection. What’s already downloaded is kept, so trying again is quicker.")
                }
            } catch { await maker.discard(b.id); throw error }
            return b.id
        }
    }
}
extension BottleTemplate {
    /// For games that don't come from Steam: Fable's best graphics, no store.
    static let ownGames = BottleTemplate(id: "own-games", name: "My games", summary: "", graphicsBackend: .sikarugir, dependencyIDs: ["vcredist-x64", "vcredist-x86"], winetricksVerbs: [])
}

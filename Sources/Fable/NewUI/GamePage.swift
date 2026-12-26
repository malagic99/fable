import SwiftUI

struct GamePage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    let game: Item
    @State private var diet: MemoryDietLocator.Status?
    @State private var pads: ControllerStatus?
    @State private var padChanges = 0
    /// Stays true while the page is open, or turning the last of these
    /// settings off would take its own switch away.
    @State private var technical = false
    private var launch: Launch? { app.launch?.game == game.id ? app.launch : nil }
    private var install: SteamInstall? { game.installed ? nil : game.steamID.flatMap { app.installs[$0] } }
    private var asked: Bool { !game.installed && game.steamID.map(app.asked.contains) == true }
    /// The bottle whose Steam has it, in a library only Steam can start it from.
    private var elsewhere: Bottle.ID? { game.installed ? nil : game.steamID.flatMap { app.elsewhere[$0] } }
    private var banner: NSImage? { app.banners.image(game) }
    /// Started somewhere else, such as from Steam's own window.
    private var openElsewhere: Bool { game.running && launch?.live != true }
    var body: some View {
        let quiet = launch?.live == true || install != nil || asked
        GeometryReader { window in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let banner { picture(banner, height: min(440, max(220, min(window.size.height * 0.36, window.size.width / 3.1)))) }
                    VStack(alignment: .leading, spacing: 0) {
                        Title(text: game.name).padding(.bottom, 8)
                        if !game.installed, !quiet { (Text(verbatim: game.runs.rawValue + ". ").fontWeight(.semibold).foregroundStyle(game.runs == .no ? look.bad : look.ink) + Text(verbatim: game.why)).fixedSize(horizontal: false, vertical: true).padding(.bottom, 5) }
                        Text(verbatim: facts).foregroundStyle(look.dim)
                        if let c = game.crash, !quiet { Text(verbatim: "It stopped by itself last time." + (c.isEmpty ? "" : " \(c).")).foregroundStyle(look.bad).fixedSize(horizontal: false, vertical: true).padding(.top, 5) }
                        actions.padding(.top, 18)
                        if install != nil || asked { InstallRecord(install: install).padding(.top, 22) }
                        if let l = launch, l.state != .crashed { LaunchRecord(game: game, launch: l).padding(.top, 22) }
                        if !quiet, game.installed { if !game.isMac { settings }; contents }
                    }.padding(.horizontal, 48).padding(.top, banner != nil ? 8 : 56).padding(.bottom, 56).frame(maxWidth: columnWidth + 96, alignment: .leading)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: "\(game.steamID ?? 0) \(app.online)") { await app.banners.load(game, online: app.online) }
        // An Unreal game makes the file this reads when it first runs.
        .task(id: "\(game.place) \(game.running) \(launch?.live == true)") { readDiet() }
        .onReceive(HIDControllerScanner.changes) { padChanges += 1 }
        .onReceive(app.kit.activity.$commands) { _ in if pads?.waitsForBottle == true { padChanges += 1 } }
        .task(id: padsKey) {
            let status: ControllerStatus? = if let e = app.entry(game), !game.isMac { await app.kit.launcher.controllerStatus(for: e.game, in: e.bottle) } else { nil }
            // A slower, older answer must not replace a newer one.
            if !Task.isCancelled { pads = status }
        }
        .onChange(of: app.entry(game).map { Self.usesTechnical(game, $0) } ?? false, initial: true) { _, used in if used { technical = true } }
    }
    /// Read again when something it depends on changes, and after a run.
    private var padsKey: String {
        guard let e = app.entry(game) else { return game.id }
        return "\(padChanges) \(e.game.id) \(e.game.executablePath) \(e.game.controllerMode) \(e.game.graphicsBackend ?? e.bottle.graphicsBackend) \(e.bottle.playStationPadsAsXInput) \(game.running) \(launch.map { "\($0.state)" } ?? "")"
    }
    private func isSteam(_ g: Game) -> Bool { g.executablePath.lowercased().hasSuffix("steam.exe") }
    private func readDiet() {
        guard let e = app.entry(game) else { return }
        diet = MemoryDietLocator.status(driveC: app.kit.bottles.driveCDirectory(for: e.bottle), executablePath: e.game.executablePath)
    }
    /// The game's art, kept from the top down so heads stay in. The fade is the
    /// one gradient in the app: without it a hard edge cuts the picture.
    private func picture(_ image: NSImage, height: CGFloat) -> some View {
        Color.clear.frame(height: height).background(look.list)
            .overlay(alignment: .top) { Image(nsImage: image).resizable().scaledToFill() }.clipped()
            .overlay(alignment: .bottom) { LinearGradient(stops: [.init(color: look.page.opacity(0), location: 0), .init(color: look.page.opacity(0.6), location: 0.5), .init(color: look.page.opacity(0.93), location: 0.82), .init(color: look.page, location: 0.97)], startPoint: .top, endPoint: .bottom).frame(height: height * 0.55) }
            .contentShape(.rect).contextMenu { Button { app.sheet = .pictures(game.id) } label: { Text(verbatim: "Change its pictures…") } }.accessibilityHidden(true)
    }
    private var facts: String {
        if game.isStore { return "Opens in its own window." + (game.home.map { " This is the one in \($0)." } ?? "") }
        if let d = game.lastPlayed { return "Last played \(dayName(d))." + (game.seconds >= 60 ? " \(playTime(minutes: Int(game.seconds / 60)).capitalizedFirst) in all." : "") }
        if game.isMac { return "A Mac game. It opens by itself, without Windows." }
        if elsewhere != nil { return "Installed in another Steam folder, such as one on another drive. Start it from Steam’s own window." }
        if game.steamMinutes > 0 { return "You’ve played it for \(playTime(minutes: game.steamMinutes)) on Steam." }
        return game.installed ? "Installed, not played here yet." : "You own it and haven’t played it."
    }
    @ViewBuilder private var actions: some View {
        HStack(spacing: 22) {
            if let l = launch, l.live {
                if l.state == .open {
                    if l.window != nil { GoButton(title: "Go to the game") { app.showGame() } }
                    Link_("Quit the game") { app.quit(game.id) }
                } else { GoButton(title: "Starting", busy: true) {}; Link_("Cancel") { app.cancelLaunch() } }
            } else if openElsewhere {
                GoButton(title: "Running", busy: true) {}
                if !game.isMac { Link_("Quit the game") { app.quit(game.id) } }
            } else if let install, !install.steamOpen, let bottle = install.bottle {
                GoButton(title: "Open Steam") { app.openSteam(in: bottle) }
            } else if install != nil || asked {
                GoButton(title: install == nil ? "Waiting for Steam" : "Installing", busy: true) {}
                if install == nil { Link_("Stop waiting") { app.stopWaiting(game) } }
            } else if game.installed, game.crash != nil {
                GoButton(title: "See what happened") { app.sheet = .why(game.id) }; Link_("Play anyway") { app.play(game.id) }
            } else if game.installed { GoButton(title: game.isStore ? "Open" : "Play", key: "Return") { app.play(game.id) } }
            else if let elsewhere { GoButton(title: "Open Steam") { app.openSteam(in: elsewhere) } }
            else if game.runs == .no { Link_("Install it anyway") { app.install(game.id) } }
            else {
                GoButton(title: "Install") { app.install(game.id) }
                if let o = app.owner(game) { Text(verbatim: o == "Both accounts" ? "On both accounts." : "On \(o)’s account.").foregroundStyle(look.dim) }
            }
        }
    }
    /// Closed until asked for: a newcomer never has to choose anything here.
    @ViewBuilder private var settings: some View {
        if let e = app.entry(game) {
            let perf = e.bottle.performance, many = e.bottle.games.filter { ($0.executablePath as NSString).lastPathComponent.lowercased() != "steam.exe" }.count > 1
            let shared = many ? "For every game in \(e.bottle.name)" : nil
            let n = [e.game.controllerMode != .automatic, diet?.appliedPoolMB != nil, e.game.graphicsBackend != nil, e.game.triggerProfile != nil, !game.isStore && !e.game.arguments.isEmpty].filter { $0 }.count
            More("Change how it plays", note: n == 0 ? nil : "\(n) set \(game.isStore ? "here" : "for this game")", open: app.s.level == .expert) {
                Row("Frame rate", note: shared) { FrameRate(bottle: e.bottle) }
                if !isSteam(e.game) {
                    Row("Controller") { Choice(title: "Controller", options: Pads.names, value: Binding { Pads.name(e.game.controllerMode) } set: { v in app.edit(game) { $0.controllerMode = Pads.mode(v) } }) }
                    if let pads { PadsNote(status: pads) { app.edit(game) { $0.controllerMode = .xbox } } }
                }
                if let diet, diet.iniURL != nil {
                    Row("Use less memory", note: "If it stops by itself or stutters") { Switch(title: "Use less memory", on: Binding { diet.appliedPoolMB != nil } set: { setDiet($0, e) }) }
                }
                // Hidden from a newcomer, unless one of them is already in use.
                if app.s.level != .new || technical || Self.usesTechnical(game, e) { More("Technical settings", open: app.s.level == .expert) {
                    if game.copies.count > 1 { Row("Runs in") { Choice(title: "Runs in", options: game.copies.map(\.name), value: Binding { e.bottle.name } set: { v in if let c = game.copies.first(where: { $0.name == v }) { app.move(game, to: c.bottle) } }) } }
                    else { Row("Runs in") { Link_(e.bottle.name) { app.s.page = .bottle(e.bottle.id) } } }
                    Row("Graphics") { Choice(title: "Graphics", options: Graphics.names(for: e), value: Binding { app.graphicsAsked[e.game.id].map { Graphics.name($0.backend, in: e.bottle) } ?? Graphics.now(e) } set: { if $0 != Graphics.now(e) { app.setGraphics(game, Graphics.backend($0, in: e.bottle)) } }) }
                    if (e.game.graphicsBackend ?? e.bottle.graphicsBackend).usesD3DMetal {
                        Row("MetalFX upscaling", note: shared) { Switch(title: "MetalFX upscaling", on: Binding { perf.metalFXUpscaling } set: { v in app.performance(e.bottle.id) { $0.metalFXUpscaling = v } }) }
                    }
                    Row("Adaptive triggers") { Link_(e.game.effectiveTriggerProfile(bottleDefault: e.bottle.triggerProfile).isActive ? "Change…" : "Set up…") { app.sheet = .triggers(game.id) } }
                    Row("Launch options") { Link_(e.game.arguments.isEmpty ? "Add…" : "Change…") { app.sheet = .options(game.id) } }
                } }
            }.padding(.top, 14)
        }
    }
    /// Whether anything among the technical settings was changed from what
    /// Fable would choose itself.
    static func usesTechnical(_ g: Item, _ e: (bottle: Bottle, game: Game)) -> Bool {
        g.copies.count > 1 || e.game.graphicsBackend != nil || e.game.effectiveTriggerProfile(bottleDefault: e.bottle.triggerProfile).isActive
            || !g.isStore && !(e.game.arguments.isEmpty && e.game.environment.isEmpty)
            || e.bottle.graphicsBackend.usesD3DMetal && ![false, PerformanceOptions.recommended(for: e.bottle.graphicsBackend).metalFXUpscaling].contains(e.bottle.performance.metalFXUpscaling)
    }
    private func setDiet(_ on: Bool, _ e: (bottle: Bottle, game: Game)) {
        do {
            try app.kit.bottles.setMemoryDiet(on, forGameAt: e.game.executablePath, in: e.bottle, poolMB: MemoryDiet.recommendedPoolMB(forMemoryGB: HardwareProfile.current.memoryGB))
        } catch { app.problem(error) }
        readDiet()
    }
    private var contents: some View {
        Part(game.isStore ? "This program" : "This game") {
            if !game.isMac {
                if game.crash == nil { Row("Something wrong?") { Link_("Check it") { app.sheet = .why(game.id) } } }
                if !game.isStore, !game.why.isEmpty { Row("What Fable knows") { Text(verbatim: game.why).multilineTextAlignment(.trailing).frame(maxWidth: 380, alignment: .trailing).fixedSize(horizontal: false, vertical: true) } }
            }
            if let o = app.owner(game) { Row("Steam account", o) }
            if let a = app.s.answers[game.id] { Row("It played") { Choice(title: "It played", options: Item.answers, value: Binding { a } set: { app.answer(game.id, $0) }) } }
            Row("Pictures") { Link_("Change…") { app.sheet = .pictures(game.id) } }
            if !game.isMac { Row("Desktop shortcut") { Link_("Make one") { app.shortcut(game.id) } } }
            Row("Remove it") { Link_(game.fromSteam ? "Uninstall…" : "Take it off the list…", bad: true) { app.sheet = .uninstall(game.id) } }
        }
    }
}
/// The bottle's frame limit, in the words the choice uses.
struct FrameRate: View {
    @Environment(AppModel.self) private var app
    let bottle: Bottle
    static func name(_ cap: Int?) -> String { cap.map { "\($0) fps" } ?? "No limit" }
    var body: some View {
        let now = bottle.performance.frameRateCap, all: [Int?] = [nil, 120, 60, 30]
        Choice(title: "Frame rate", options: (all.contains(now) ? all : all + [now]).map(Self.name), value: Binding { Self.name(now) } set: { v in app.performance(bottle.id) { $0.frameRateCap = Int(v.prefix { $0.isNumber }) } })
    }
}
/// What Fable does about controllers for this game, and what's in the way.
struct PadsNote: View {
    @Environment(\.look) private var look
    let status: ControllerStatus, tryXbox: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "\(status.line) \(status.why)").foregroundStyle(look.dim)
            if let p = status.problem { Text(verbatim: p).foregroundStyle(look.ink) }
            if status.canTryXbox { Link_("Doesn’t react? Try it as Xbox", action: tryXbox) }
        }.font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
    }
}
enum Pads {
    static let names = ["Automatic", "As PlayStation", "As Xbox"]
    static func name(_ m: ControllerMode) -> String { switch m { case .automatic: names[0]; case .playStation: names[1]; case .xbox: names[2] } }
    static func mode(_ n: String) -> ControllerMode { n == names[1] ? .playStation : n == names[2] ? .xbox : .automatic }
}
@MainActor enum Graphics {
    static func name(_ b: GraphicsBackend?, in bottle: Bottle) -> String { b?.shortName ?? "Same as the bottle (\(bottle.unknownBackend.map(unknown) ?? bottle.graphicsBackend.shortName))" }
    /// One a newer Fable chose. It stays until the player picks another.
    static func unknown(_ b: String) -> String { L10n.string("backend.unknown", b) }
    static func now(_ e: (bottle: Bottle, game: Game)) -> String { e.game.unknownBackend.map(unknown) ?? name(e.game.graphicsBackend, in: e.bottle) }
    static func all(current: GraphicsBackend?) -> [GraphicsBackend] {
        let g = BackendChoices.groups(current: current, crossOverInstalled: false)
        return g.main + g.other
    }
    static func names(for e: (bottle: Bottle, game: Game)) -> [String] { (e.game.unknownBackend.map { [unknown($0)] } ?? []) + [name(nil, in: e.bottle)] + all(current: e.game.graphicsBackend).map(\.shortName) }
    static func backend(_ n: String, in bottle: Bottle) -> GraphicsBackend? { n == name(nil, in: bottle) ? nil : GraphicsBackend.allCases.first { $0.shortName == n } }
}
struct Bar: View {
    @Environment(\.look) private var look
    let f: Double
    var body: some View {
        GeometryReader { g in ZStack(alignment: .leading) { Rectangle().fill(look.ink.opacity(0.15)); Rectangle().fill(look.go).frame(width: g.size.width * min(1, max(0, f))) } }.frame(height: 3)
            .accessibilityElement().accessibilityLabel(Text(verbatim: "Progress")).accessibilityValue("\(Int(f * 100)) percent")
    }
}
struct InstallRecord: View {
    @Environment(\.look) private var look
    let install: SteamInstall?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let i = install, i.total > 0 {
                Bar(f: i.fraction)
                Row("Downloaded", "\(i.done.formatted(.byteCount(style: .file))) of \(i.total.formatted(.byteCount(style: .file)))").monospacedDigit()
            }
            if let i = install, !i.steamOpen {
                Text(verbatim: "The download isn’t finished, and Steam is closed. Open Steam to go on with it.").fixedSize(horizontal: false, vertical: true)
            } else if let i = install, i.total > 0 {
                Text(verbatim: "Pause or cancel it in Steam’s window. It joins your list here when it’s done.").foregroundStyle(look.dim)
            } else {
                Text(verbatim: "Steam asks where to put it, in its own window. If Steam wants you to sign in, do that first.").fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct LaunchRecord: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @EnvironmentObject private var metrics: RunningGameMetricsStore
    let game: Item; let launch: Launch
    private var usual: Int? { app.s.starts[game.id] }
    var body: some View {
        TimelineView(.periodic(from: launch.began, by: launch.state == .starting ? 0.5 : 60)) { t in
            let now = max(0, Int(t.date.timeIntervalSince(launch.began)))
            VStack(alignment: .leading, spacing: 4) {
                if launch.state == .starting, let usual { Bar(f: min(0.96, t.date.timeIntervalSince(launch.began) / Double(usual))) }
                Text(verbatim: head(now)).foregroundStyle(failed ? look.bad : look.ink).padding(.vertical, 4).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                if launch.live {
                    ForEach(launch.steps, id: \.self) { s in
                        let done = launch.times[s], cur = launch.step == s && launch.state == .starting
                        Row(s.rawValue, done.map { "\($0) s" } ?? (cur ? "\(max(0, Int(t.date.timeIntervalSince(launch.stepBegan)))) s" : launch.state == .starting && s > launch.step ? "next" : "–")).opacity(done != nil || cur ? 1 : 0.5).monospacedDigit()
                    }
                }
                if failed { Link_("Check it") { app.sheet = .why(game.id) } }
                if case .ended(let m) = launch.state, m >= 2, app.s.answers[game.id] == nil {
                    HStack(spacing: 18) { Text(verbatim: "Did it play properly?"); Link_("Yes") { app.answer(game.id, "Properly") }; Link_("Not quite") { app.answer(game.id, "Not quite"); app.sheet = .why(game.id) } }
                }
                if launch.state == .open, let id = app.entry(game)?.game.id, let m = metrics.metrics[id], m.residentBytes > 0 {
                    Row("Memory it uses", "\(m.residentBytes.formatted(.byteCount(style: .memory))) of \(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GB")
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var failed: Bool { if case .failed = launch.state { true } else { false } }
    private func head(_ now: Int) -> String {
        switch launch.state {
        case .starting: usual.map { now > $0 + 4 ? "\(now) s. Slower than usual, still working." : "\(now) s, usually about \($0) s" } ?? "\(now) s. The first start takes longest."
        case .open: launch.window == nil ? "The game is running." : "The game is open."
        case .ended(let m): "You played for \(playTime(minutes: m))."
        case .cancelled: "Cancelled."
        case .crashed: "It stopped by itself."
        case .failed(let why): Words.here(why)
        }
    }
}
extension LaunchStep: Comparable {
    static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

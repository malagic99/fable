import SwiftUI

struct CoversPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @State private var account = "Every account"
    static let filters = ["All", "On this Mac"] + Runs.allCases.map(\.rawValue)
    var body: some View {
        @Bindable var app = app
        let games = app.listed.filter { (app.s.filter == "All" || (app.s.filter == "On this Mac" ? $0.installed : !$0.installed && $0.section == app.s.filter)) && (account == "Every account" || $0.owners.contains(account)) }
        if app.games.isEmpty { EmptyLibrary() } else { ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Title(text: "All games")
                HStack(spacing: 20) {
                    ForEach(Self.filters, id: \.self) { f in
                        let on = app.s.filter == f
                        Button { app.s.filter = f } label: { Text(verbatim: f).padding(.vertical, 5).overlay(alignment: .bottom) { if on { Rectangle().fill(look.go).frame(height: 2) } }.contentShape(.rect) }.buttonStyle(Quiet(on: on)).accessibilityAddTraits(on ? .isSelected : [])
                    }
                    Spacer()
                    if app.accounts.count > 1 { Choice(title: "Steam account", options: ["Every account"] + app.accounts, value: $account) }
                }.padding(.top, 10).lineLimit(1)
                Text(verbatim: games.isEmpty ? "No games here." : games.count == 1 ? "1 game." : "\(games.count) games.").foregroundStyle(look.dim).padding(.top, 10).padding(.bottom, 14)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 138, maximum: 190), spacing: 18, alignment: .top)], alignment: .leading, spacing: 22) {
                    ForEach(games) { Tile(game: $0, owner: account == "Every account") }
                }
            }.padding(.horizontal, 48).padding(.top, 52).padding(.bottom, 56)
        } }
    }
}
struct Tile: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    let game: Item; let owner: Bool
    @State private var over = false
    var body: some View {
        let s = app.status(game), status = game.lastPlayed != nil && s.0 != "Running" && !s.1 ? "Played \(s.0.lowercased() == "today" || s.0.lowercased() == "yesterday" ? s.0.lowercased() : s.0)" : s.0
        Button { app.coverClick = Date(); app.open(game.id) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Cover(game: game, name: true).clipShape(.rect(cornerRadius: Corner.picture)).brightness(over ? 0.05 : 0).padding(.bottom, 7)
                // The cover already says the name; without art, its place does.
                Text(verbatim: status).font(.system(size: 13.5)).foregroundStyle(s.1 ? look.bad : look.ink).lineLimit(1)
                if let o = game.home ?? (owner ? app.owner(game) : nil) { Text(verbatim: o).font(.system(size: 12.5)).foregroundStyle(look.dim).lineLimit(1) }
            }.contentShape(.rect)
        }
        .buttonStyle(.plain).help(Text(verbatim: game.name)).accessibilityLabel("\(game.name), \(status)")
        .overlay(alignment: .top) {
            if over, game.installed, game.crash == nil, !game.running {
                Color.clear.aspectRatio(2 / 3, contentMode: .fit).allowsHitTesting(false)
                    .overlay(alignment: .bottom) { GoButton(title: game.isStore ? "Open" : "Play", wide: false) { app.play(game.id) }.padding(8) }
            }
        }
        .onHover { over = $0 }.contextMenu { GameMenu(game: game, page: true) }
    }
}
struct UpkeepPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @Environment(\.openWindow) private var open
    @EnvironmentObject private var disk: BottleDiskUsageStore
    /// Bottles with anything of Wine's in them, also what a crash left behind
    /// and Fable takes for no game. nil until it has looked.
    @State private var busy: Set<Bottle.ID>?
    var body: some View {
        let crashed = app.games.filter { $0.crash != nil }, stuck = app.bottles.filter { $0.status != .ready }, sizes = app.bottles.compactMap { disk.size(for: $0.id) }
        PageBody {
            Title(text: "Help")
            Text(verbatim: crashed.isEmpty && stuck.isEmpty && app.unreadable.isEmpty ? "Fable sees nothing that needs you." : "What needs you comes first.").foregroundStyle(look.dim).padding(.top, 8)
            Part("To look at") {
                ForEach(app.unreadable) { b in
                    Row(b.name, bad: true) { Link_("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([b.folder]) } }
                    Text(verbatim: b.why).font(.system(size: 13.5)).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
                }
                ForEach(stuck) { b in Row("\(b.name) isn’t finished setting up") { Link_("Repair it…") { open(id: "bottle", value: b.id) } } }
                ForEach(crashed) { g in Row("\(g.name) stopped by itself") { Link_("Open") { app.open(g.id) } } }
                Row("Space your games use", sizes.count < app.bottles.count ? "counting…" : sizes.reduce(0, +).formatted(.byteCount(style: .file)))
            }
            Part("If something is stuck") {
                Row("A game won’t start") { Link_("Check it") { if let g = crashed.first ?? app.games.first(where: { $0.installed && !$0.isMac && !$0.isStore }) { app.open(g.id); app.sheet = .why(g.id) } else { app.say("Install a game first.") } } }
                if app.bottles.count == 1, let b = app.bottles.first { Row("A game won’t close") { Link_("Force it to stop…") { app.sheet = .forceStop(b.id) } } }
                else if let busy, busy.isEmpty { Row("A game won’t close", "No Windows program is running") }
                else { ForEach(app.bottles.filter { busy?.contains($0.id) == true }) { b in Row("Something in \(b.name) won’t close") { Link_("Force it to stop…") { app.sheet = .forceStop(b.id) } } } }
                Row("Tell us about it") { Link_("Write to us…") { app.sheet = .feedback } }
            }
            if app.s.level == .new { Link_("Show me more settings") { app.setLevel(.some); app.say("Each game’s page now has technical settings, and Help has your bottles. Settings changes it back.") }.padding(.top, 28) }
            if app.s.level == .some { More("Behind the scenes", note: "You can leave this alone") {
                Text(verbatim: "Games run in a bottle: a small Windows of its own. Most people need only one.").foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
                ForEach(app.bottles) { b in Row(b.name, note: b.graphicsBackend.shortName) { Link_("Open") { app.s.page = .bottle(b.id) } } }
                HStack(spacing: 22) { Link_("New bottle…") { app.sheet = .newBottle }; Link_("Open classic Fable") { open(id: "classic") } }.padding(.top, 6)
            }.padding(.top, 28) }
        }.task(id: app.bottles.map(\.id)) { for b in app.bottles { disk.scan(b, manager: app.kit.bottles) } }
        .task(id: app.bottles.map(\.id)) {
            while !Task.isCancelled { busy = await app.busyBottles(); try? await Task.sleep(for: .seconds(2)) }
        }
    }
}
/// Every bottle, for someone who wants them close by.
struct BottlesPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @Environment(\.openWindow) private var open
    @EnvironmentObject private var disk: BottleDiskUsageStore
    var body: some View {
        PageBody {
            Title(text: "Bottles")
            Text(verbatim: app.bottles.isEmpty ? "None yet. A bottle is a small Windows of its own, and games live in one." : "Each is a small Windows of its own.").foregroundStyle(look.dim).padding(.top, 8)
            HStack(spacing: 22) { Link_("New bottle…") { app.sheet = .newBottle }; Link_("Open classic Fable") { open(id: "classic") } }.padding(.top, 14).padding(.bottom, 20)
            ForEach(app.bottles) { b in
                let n = app.games.filter { g in !g.isStore && g.copies.contains { $0.bottle == b.id } }.count
                Row(b.name, note: ["\(n) game\(n == 1 ? "" : "s")", b.graphicsBackend.shortName, disk.size(for: b.id)?.formatted(.byteCount(style: .file))].compactMap { $0 }.joined(separator: ", ")) { Link_("Open") { app.s.page = .bottle(b.id) } }
            }
        }.task(id: app.bottles.map(\.id)) { for b in app.bottles { disk.scan(b, manager: app.kit.bottles) } }
    }
}
struct BottlePage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @Environment(\.openWindow) private var open
    let bottle: Bottle
    private func perf(_ p: WritableKeyPath<PerformanceOptions, Bool>) -> Binding<Bool> { Binding { bottle.performance[keyPath: p] } set: { v in app.performance(bottle.id) { $0[keyPath: p] = v } } }
    var body: some View {
        let games = app.listed.filter { g in g.copies.contains { $0.bottle == bottle.id } }, point = app.restorePoint(bottle.id), n = games.filter { !$0.isStore }.count
        PageBody {
            if app.s.level == .expert { Link_("Bottles") { app.s.page = .bottles }.padding(.bottom, 10) } else { Link_("Help") { app.s.page = .upkeep }.padding(.bottom, 10) }
            Title(text: bottle.name)
            Text(verbatim: "A bottle is a small Windows of its own. This one draws with \(bottle.graphicsBackend.shortName) and has \(n) game\(n == 1 ? "" : "s") on your list.").foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            HStack(spacing: 22) {
                Link_("Add a game…") { app.sheet = .add }; Link_("Rename…") { app.sheet = .rename(bottle.id) }
                Link_("Duplicate") { app.duplicate(bottle) }; Link_("Delete…", bad: true) { app.sheet = .deleteBottle(bottle.id) }
            }.padding(.top, 14)
            Part("In it") {
                if games.isEmpty { Text(verbatim: "Nothing in it is on your list yet.").foregroundStyle(look.dim) }
                ForEach(games) { g in Row(g.name, note: g.lastPlayed.map { "Played \(dayName($0))" }) { Link_("Open") { app.open(g.id) } } }
            }
            Part("For every game in it") {
                Row("Frame rate") { FrameRate(bottle: bottle) }
                if bottle.graphicsBackend.usesD3DMetal { Row("MetalFX upscaling") { Switch(title: "MetalFX upscaling", on: perf(\.metalFXUpscaling)) } }
                Row("Adaptive triggers") { Link_(bottle.triggerProfile.isActive ? "Change…" : "Set up…") { app.sheet = .bottleTriggers(bottle.id) } }
                Row("Performance display") { Switch(title: "Performance display", on: perf(\.metalHUD)) }
            }
            if app.kit.bottles.steamRoot(for: bottle) != nil {
                Part("Steam") {
                    Row("Steam’s own window") { Link_("Open") { app.openSteam(in: bottle.id) } }
                    Row("Downloads that got stuck") { Link_("Finish them") { app.finishInstalls(bottle) } }
                }
            }
            Part("If it stops working") {
                if let point { Row("As it was on \(dayName(point.date))") { Link_("Go back…") { app.sheet = .goBack(bottle.id) } } }
                Row("Stop everything in it") { Link_("Force it to stop…", bad: true) { app.sheet = .forceStop(bottle.id) } }
                Row("Everything else", note: "Graphics, engine tests, Windows parts, export") { Link_("Open") { open(id: "bottle", value: bottle.id) } }
            }
        }
    }
}

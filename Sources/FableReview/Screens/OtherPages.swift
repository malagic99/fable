import SwiftUI

struct CoversPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    static let filters = ["All", "On this Mac", "Likely to run", "Has a Mac version", "Might run", "No answer yet"]
    var body: some View {
        @Bindable var app = app
        let who = AppModel.accounts.firstIndex(of: app.s.account)
        let games = app.listed.filter { (app.s.filter == "All" || (app.s.filter == "On this Mac" ? $0.installed : !$0.installed && $0.section == app.s.filter)) && (who == nil || $0.owners.contains(who!)) }
        if app.games.isEmpty { EmptyLibrary() } else { ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Title(text: "All games")
                HStack(spacing: 20) {
                    ForEach(Self.filters, id: \.self) { f in
                        let on = app.s.filter == f
                        Button { app.s.filter = f; app.note("Filtered covers: \(f)") } label: { Text(f).padding(.vertical, 5).overlay(alignment: .bottom) { if on { Rectangle().fill(look.go).frame(height: 2) } }.contentShape(.rect) }.buttonStyle(Quiet(on: on)).accessibilityAddTraits(on ? .isSelected : [])
                    }
                    Spacer()
                    Choice(title: "Steam account", options: ["Every account"] + AppModel.accounts, value: $app.s.account)
                }.padding(.top, 10).lineLimit(1)
                Text(games.isEmpty ? "No games here." : games.count == 1 ? "1 game." : "\(games.count) games.").foregroundStyle(look.dim).padding(.top, 10).padding(.bottom, 14)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 138, maximum: 190), spacing: 18, alignment: .top)], alignment: .leading, spacing: 22) {
                    ForEach(games) { Tile(game: $0, owner: who == nil).id($0.id) }
                }.scrollTargetLayout()
            }.padding(.horizontal, 48).padding(.top, 52).padding(.bottom, 56)
        }.scrollPosition(id: $app.s.coverAt, anchor: .top) }
    }
}
struct Tile: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    let game: Game; let owner: Bool
    @State private var over = false
    var body: some View {
        let status = game.crashed ? "Stopped by itself" : game.lastPlayed.map { "Played \(dayName($0))" } ?? game.section
        Button { app.coverClick = Date(); app.open(game.id, from: "covers") } label: {
            VStack(alignment: .leading, spacing: 1) {
                Cover(game: game, name: true).clipShape(.rect(cornerRadius: Corner.picture)).brightness(over ? 0.05 : 0).padding(.bottom, 7)
                // The cover already says the name; without art, its place does.
                Text(status).font(.system(size: 13.5)).foregroundStyle(game.crashed || (game.runs == .no && !game.installed) ? look.bad : look.ink).lineLimit(1)
                if owner, let o = app.owner(game) { Text(o).font(.system(size: 12.5)).foregroundStyle(look.dim).lineLimit(1) }
            }.contentShape(.rect)
        }
        .buttonStyle(.plain).help(game.name).accessibilityLabel("\(game.name), \(status)" + (app.owner(game).map { ", \($0)" } ?? ""))
        .overlay(alignment: .top) {
            if over, game.installed, !game.crashed {
                Color.clear.aspectRatio(2 / 3, contentMode: .fit).allowsHitTesting(false)
                    .overlay(alignment: .bottom) { GoButton(title: "Play", wide: false) { app.note("Used Play on a cover"); app.play(game.id) }.padding(8) }
            }
        }
        .onHover { over = $0 }.contextMenu { GameMenu(game: game, page: true) }
    }
}
struct UpkeepPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    var body: some View {
        let crashed = app.games.filter(\.crashed), used = app.games.filter(\.installed)
        PageBody {
            Title(text: "Help")
            Text(crashed.isEmpty ? "Everything is working." : "What needs you comes first. Everything else is working.").foregroundStyle(look.dim).padding(.top, 8)
            Part("To look at") {
                ForEach(crashed) { g in Row("\(g.name) stopped by itself") { Link_("Open") { app.open(g.id, from: "Help") } } }
                Row("Space on this Mac", used.isEmpty ? "no games installed" : "\(used.count) game\(used.count == 1 ? " uses" : "s use") \(sizeName(used.map(\.sizeGB).reduce(0, +)))")
            }
            Part("If something is stuck") {
                Row("A game won’t start") { Link_("Check it") { if let g = crashed.first ?? app.games.first(where: \.installed) { app.show(.why(g.id)) } else { app.say("Install a game first.") } } }
                if let b = app.s.bottles.first {
                    Row("A game won’t close") { Link_("Force it to stop…") { app.show(.forceStop(b.name)) } }
                    if b.undo != nil { Row("It worked before", note: "Undoes newer saves too") { Link_("Go back to \(b.undoDay)…") { app.show(.goBack(b.name)) } } }
                }
            }
            More("Behind the scenes", note: "You can leave this alone") {
                Text("Games run in a bottle: a small Windows of its own. Most people need only one.").foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
                ForEach(app.s.bottles) { b in Row(b.name, note: b.engine) { Link_("Open") { app.go(.bottle(b.name)) } } }
                Link_("New bottle…") { app.show(.newBottle) }
            }.padding(.top, 28)
        }
    }
}
struct BottlePage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    let name: String
    var body: some View {
        let b = app.s.bottles.first { $0.name == name } ?? Bottle(name: name), games = app.listed.filter { $0.installed && $0.bottle == name }
        PageBody {
            Link_("Help") { app.go(.upkeep) }.padding(.bottom, 10)
            Title(text: name)
            Text("A bottle is a small Windows of its own. This one runs on \(b.engine) and has \(games.count) game\(games.count == 1 ? "" : "s").").foregroundStyle(look.dim).padding(.top, 8)
            HStack(spacing: 22) {
                Link_("Add a game…") { app.show(.add) }; Link_("Rename…") { app.show(.rename(name)) }
                Link_("Duplicate") { var c = b; c.name = name + " copy"; c.undo = nil; if !app.s.bottles.contains(where: { $0.name == c.name }) { app.s.bottles.append(c) }; app.say("Duplicated as “\(c.name)”.") }
                Link_("Export…") { app.show(.exportBottle(name)) }; Link_("Delete…", bad: true) { app.show(.deleteBottle(name)) }
            }.padding(.top, 14)
            Part("Games") {
                if games.isEmpty { Text("Nothing in it yet.").foregroundStyle(look.dim) }
                ForEach(games) { g in Row(g.name, note: g.lastPlayed.map { "Played \(dayName($0))" } ?? "Not played yet") { Link_("Open") { app.open(g.id, from: "bottle") } } }
            }
            Part("For every game in it") {
                pick("Frame rate", \.cap, ["No limit", "120 fps", "60 fps, steady", "30 fps"]); pick("Graphics", \.graphics, ["D3DMetal", "DXMT", "DXVK"]); pick("PlayStation controllers", \.pads, ["Act as Xbox", "Leave as they are"])
                Row("Adaptive triggers") { Link_("Set up…") { app.show(.triggers) } }
                More("More settings") {
                    pick("Windows version", \.windows, ["Windows 11", "Windows 10", "Windows 7"]); flip("MetalFX upscaling", \.metalFX); flip("Retina resolution", \.retina); flip("Performance display", \.overlay)
                }
                Text("A game’s own settings win over these.").font(.system(size: 13)).foregroundStyle(look.dim).padding(.top, 6)
            }
            Part("Engine") {
                Row(b.engine, "passed all 6 checks"); flip("Move to a newer engine by itself", \.newest)
                if let u = b.undo { Row("Undo point from \(u)") { Link_("Go back to \(b.undoDay)…") { app.show(.goBack(name)) } } }
                Row("Test it again") { Link_("Test") { app.show(.testEngine(b.engine)) } }
            }
            Part("Steam") {
                Row("Steam’s own window") { Link_("Open") { app.steamWindow = true } }
                Row("Downloads that got stuck") { Link_("Finish them") { app.say("No stuck downloads to finish.") } }
            }
            More("Expert tools") {
                ForEach(["Wine configuration", "Registry editor", "Winetricks", "Windows parts"], id: \.self) { t in Row(t) { Link_("Open") { app.say("In Fable, this opens \(t).") } } }
                Row("Stop everything in this bottle") { Link_("Force it to stop…", bad: true) { app.show(.forceStop(name)) } }
            }.padding(.top, 22)
        }
    }
    private func pick(_ t: String, _ p: WritableKeyPath<Bottle, String>, _ o: [String]) -> some View { Row(t) { Choice(title: t, options: o, value: app.bindBottle(name, p, t.lowercased())) } }
    private func flip(_ t: String, _ p: WritableKeyPath<Bottle, Bool>) -> some View { Row(t) { Switch(title: t, on: app.bindBottle(name, p, t.lowercased())) } }
}

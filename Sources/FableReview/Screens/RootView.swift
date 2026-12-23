import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var system
    /// A small line at the foot of the sidebar, or none.
    var footnote: String?
    var body: some View {
        let look = app.s.look
        Group {
            if app.s.setUp {
                HStack(spacing: 0) {
                    Sidebar(footnote: footnote).frame(width: 272).background(look.list)
                    Rectangle().fill(look.rule).frame(width: 1)
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity).background(look.page)
                }
            } else { FirstSetup(footnote: footnote).background(look.page) }
        }
        .overlay(alignment: .bottom) { ToastView().animation(still ? nil : .easeOut(duration: 0.18), value: app.toast?.id) }
        .font(.system(size: 15)).foregroundStyle(look.ink).tint(look.go)
        .environment(\.look, look).preferredColorScheme(look.scheme)
        .ignoresSafeArea()
        .frame(minWidth: 900, minHeight: 600)
        .sheet(item: app.sheet(inSettings: false)) { SheetView(sheet: $0).environment(app).environment(\.look, look) }
    }
    @ViewBuilder private var detail: some View {
        switch app.s.page {
        case .game: if let g = app.selected { GamePage(game: g).id(g.id) } else { EmptyLibrary() }
        case .covers: CoversPage()
        case .upkeep: UpkeepPage()
        case .bottle(let b): BottlePage(name: b).id(b)
        }
    }
}
struct EmptyLibrary: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Title(text: app.query.isEmpty ? "No games yet" : "Not in your library")
            Text(app.query.isEmpty ? "Add an installer you have, or sign in to Steam to see the games you own." : "Check the spelling, or add the game from its installer.").foregroundStyle(look.dim)
            HStack(spacing: 22) {
                GoButton(title: "Add a game", wide: false) { app.show(.add) }
                if !app.s.signedIn { Link_("Sign in to Steam") { app.steamWindow = true } }
            }.padding(.top, 12)
        }.padding(48).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
struct ToastView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    var body: some View {
        if let t = app.toast {
            HStack(spacing: 16) { Text(t.text); if let undo = t.undo { Link_("Undo") { undo(); app.toast = nil } } }
                .padding(.horizontal, 18).padding(.vertical, 11).background(look.list, in: .rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).stroke(look.rule) }.shadow(color: .black.opacity(0.35), radius: 18, y: 8)
                .padding(.bottom, 22).transition(.opacity.combined(with: .offset(y: 8)))
                .onAppear { AccessibilityNotification.Announcement(t.text).post() }
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @Environment(\.openSettings) private var openSettings
    @FocusState private var searching: Bool
    var footnote: String?
    var body: some View {
        @Bindable var app = app
        let list = app.listed
        VStack(alignment: .leading, spacing: 0) {
            TextField("Find one of \(app.games.count) games", text: $app.query).textFieldStyle(.plain).focused($searching)
                .padding(.horizontal, 11).frame(height: 32).background(look.field, in: .rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(searching ? look.dim : look.rule) }
                .padding(.horizontal, 12).padding(.top, 42).padding(.bottom, 8)
                .onChange(of: app.query) { old, new in
                    if old.isEmpty, !new.isEmpty { app.note("Started a search") }
                    if let first = app.listed.first { app.s.selected = first.id; if app.s.page != .covers { app.s.page = .game } }
                }
            side("Upkeep", here: app.s.page != .game && app.s.page != .covers) { app.go(.upkeep) }
            side("Covers", here: app.s.page == .covers) { app.go(.covers) }
            side("Add a game", here: false) { app.show(.add) }
            ScrollViewReader { p in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(sections(list), id: \.0) { name, games in
                            HStack { Text(name); Spacer(); Text("\(games.count)") }.font(.system(size: 12.5, weight: .medium)).foregroundStyle(look.dim).padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 3).accessibilityAddTraits(.isHeader)
                            ForEach(games) { GameLine(game: $0, big: !app.query.isEmpty || $0.section == "Played").id($0.id) }
                        }
                        if list.isEmpty, !app.query.isEmpty { Text("No game called “\(app.query)” in your library.").foregroundStyle(look.dim).padding(8).padding(.top, 8) }
                    }.padding(.horizontal, 8).padding(.bottom, 12)
                }
                .onChange(of: app.s.selected) { _, id in if let id { p.scrollTo(id) } }
            }
            Rectangle().fill(look.rule).frame(height: 1)
            HStack {
                Button { openSettings() } label: { Text("Settings").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }.buttonStyle(.plain)
                Text(footnote ?? "⌘ ,").font(.system(size: 12)).foregroundStyle(look.dim)
            }.padding(.horizontal, 16).frame(height: 42)
        }
    }
    private func sections(_ l: [Game]) -> [(String, [Game])] {
        if !app.query.isEmpty { return l.isEmpty ? [] : [("Matches", l)] }
        let d = Dictionary(grouping: l, by: \.section)
        return Game.sections.compactMap { k in d[k].map { (k, $0) } }
    }
    private func side(_ t: String, here: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(t).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).frame(height: 32).background(here ? look.sel : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect) }
            .buttonStyle(.plain).padding(.horizontal, 8).accessibilityAddTraits(here ? .isSelected : [])
    }
}
struct GameLine: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    let game: Game; let big: Bool
    @State private var over = false
    private var here: Bool { app.s.page == .game && app.selected?.id == game.id }
    private var status: (String, Bool) {
        if let l = app.launch, l.live, l.game == game.id { return (l.state == .open ? "Running" : "Starting", false) }
        if let i = app.installs[game.id] { return i.problem == nil ? ("Installing, \(Int(i.fraction * 100))%", false) : ("Stopped installing", true) }
        if game.crashed { return ("Stopped by itself", true) }
        if let d = game.lastPlayed { return (dayName(d).prefix(1).uppercased() + dayName(d).dropFirst(), false) }
        return (game.section, game.runs == .no && !game.installed)
    }
    var body: some View {
        let s = status, tall = big || app.installs[game.id] != nil
        Button { app.open(game.id) } label: {
            HStack(spacing: 10) {
                Cover(game: game).frame(width: tall ? 31 : 17).clipShape(.rect(cornerRadius: tall ? 3 : 2))
                VStack(alignment: .leading, spacing: 1) {
                    Text(game.name).fontWeight(big ? .medium : .regular).lineLimit(1)
                    if tall { Text(s.0).font(.system(size: 13)).foregroundStyle(s.1 ? look.bad : look.dim).lineLimit(1).monospacedDigit() }
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 8).padding(.vertical, 4)
                .background(here ? look.sel : over ? look.ink.opacity(0.06) : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { over = $0 }.accessibilityLabel("\(game.name), \(s.0)").accessibilityAddTraits(here ? .isSelected : [])
        .contextMenu { GameMenu(game: game, page: false) }
    }
}
struct GameMenu: View {
    @Environment(AppModel.self) private var app
    let game: Game; let page: Bool
    var body: some View {
        if page { Button("Open its page") { app.open(game.id, from: "menu") } }
        if game.installed {
            Button("Play") { app.play(game.id) }
            Button("Is something wrong?") { app.show(.why(game.id)) }
            Divider()
            Button("Put a shortcut on the Desktop") { app.say("In Fable, a shortcut to \(game.name) appears on the Desktop.") }
            Button("Share this setup…") { app.show(.share(game.id)) }
            Divider()
            Button("Uninstall…") { app.show(.uninstall(game.id)) }
        } else { Button("Install") { app.open(game.id, from: "menu"); app.install(game.id) } }
    }
}

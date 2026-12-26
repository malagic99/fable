import SwiftUI

/// Gives a window the one model every window shares, made from the managers
/// around it.
struct WithModel<C: View>: View {
    @EnvironmentObject private var bottles: BottleManager
    @EnvironmentObject private var launcher: GameLauncher
    @EnvironmentObject private var activity: ActivityMonitor
    @EnvironmentObject private var stats: GameStatsStore
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var mac: NativeGamesStore
    @EnvironmentObject private var owned: SteamOwnedStore
    @EnvironmentObject private var quirks: QuirkService
    @EnvironmentObject private var recipes: UserRecipeStore
    @EnvironmentObject private var art: ArtworkStore
    @EnvironmentObject private var toasts: ToastCenter
    @EnvironmentObject private var wine: WineManager
    @EnvironmentObject private var disk: BottleDiskUsageStore
    @EnvironmentObject private var metrics: RunningGameMetricsStore
    @EnvironmentObject private var tricks: WinetricksManager
    @ViewBuilder let content: C
    var body: some View {
        content.environment(AppModel.shared(Kit(
            bottles: bottles, launcher: launcher, activity: activity, stats: stats, settings: settings, mac: mac, owned: owned,
            quirks: quirks, recipes: recipes, art: art, toasts: toasts, wine: wine, disk: disk, metrics: metrics, tricks: tricks)))
    }
}
extension AppModel {
    private(set) static var current: AppModel?
    static func shared(_ kit: @autoclosure () -> Kit) -> AppModel {
        if let current { return current }
        let m = AppModel(kit: kit()); current = m
        return m
    }
}

/// The main window: the first setup until it's done, then the library.
struct NewWindow: View {
    @EnvironmentObject private var onboarding: OnboardingState
    var body: some View {
        WithModel { Shown(first: onboarding.isShowingWizard) }
    }
    private struct Shown: View {
        @Environment(AppModel.self) private var app
        let first: Bool
        var body: some View { Group { if first || app.setup { FirstSetupWindow() } else { RootView() } }.modifier(Keys()) }
    }
}
struct RootView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        let look = app.s.look
        HStack(spacing: 0) {
            Sidebar().frame(width: 272).background(look.list)
            Rectangle().fill(look.rule).frame(width: 1)
            detail.frame(maxWidth: .infinity, maxHeight: .infinity).background(look.page)
        }
        .overlay(alignment: .bottom) { MessageView() }
        .font(.system(size: 15)).foregroundStyle(look.ink).tint(look.go)
        .environment(\.look, look).preferredColorScheme(look.scheme)
        .ignoresSafeArea()
        .frame(minWidth: 900, minHeight: 600)
        .sheet(item: $app.sheet) { SheetView(sheet: $0).environment(app).environment(\.look, look) }
        .onAppear { app.start() }
        .dropDestination(for: URL.self) { u, _ in guard let u = u.first else { return false }; app.add(u); return true }
    }
    @ViewBuilder private var detail: some View {
        switch app.s.page {
        case .game: if !app.noMatch, let g = app.selected { GamePage(game: g).id(g.id) } else { EmptyLibrary() }
        case .covers: CoversPage()
        case .upkeep: UpkeepPage()
        case .bottles: BottlesPage()
        case .bottle(let b): if let b = app.bottle(b) { BottlePage(bottle: b).id(b.id) } else { UpkeepPage() }
        }
    }
}
struct EmptyLibrary: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @EnvironmentObject private var owned: SteamOwnedStore
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if app.query.isEmpty, !app.unreadable.isEmpty { hidden } else {
            Title(text: app.query.isEmpty ? "No games yet" : "Not in your library")
            Text(verbatim: app.query.isEmpty ? "Add an installer you have, or show the games you own on Steam." : "Check the spelling, or add the game from its installer.").foregroundStyle(look.dim)
            HStack(spacing: 22) {
                GoButton(title: "Add a game", wide: false) { app.sheet = .add }
                if !app.settings.steamOwnedEnabled || owned.lastFetched == nil { Link_("Show my Steam games") { app.sheet = .steamAccount } }
            }.padding(.top, 12)
            }
        }.padding(48).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
    /// Saying "No games yet" would send someone off to install them all again.
    @ViewBuilder private var hidden: some View {
        Title(text: "Fable can’t read your games")
        Text(verbatim: "They’re still on this Mac. Help says where, and what’s in the way.").foregroundStyle(look.dim)
        GoButton(title: "Open Help", wide: false) { app.s.page = .upkeep }.padding(.top, 12)
    }
}
/// Fable's messages, in this interface's clothes.
struct MessageView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var still
    @EnvironmentObject private var toasts: ToastCenter
    var body: some View {
        Group {
            // While a game starts, its page already says what's going on.
            if let t = toasts.current, !(toasts.isShowingProgress && app.launch?.state == .starting) {
                let message = Words.here(t.message)
                Text(verbatim: message).foregroundStyle(t.style == .error ? look.bad : look.ink).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18).padding(.vertical, 11).background(look.list, in: .rect(cornerRadius: Corner.control))
                    .overlay { RoundedRectangle(cornerRadius: Corner.control).stroke(look.dim.opacity(0.6)) }
                    .frame(maxWidth: 620).padding(.bottom, 22).transition(.opacity)
                    .onAppear { AccessibilityNotification.Announcement(message).post() }
            }
        }.animation(still ? nil : .easeOut(duration: 0.18), value: toasts.current?.id)
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @Environment(\.openSettings) private var openSettings
    @FocusState private var searching: Bool
    var body: some View {
        @Bindable var app = app
        let list = app.listed
        VStack(alignment: .leading, spacing: 0) {
            TextField(text: $app.query, prompt: Text(verbatim: "Search").foregroundStyle(look.dim)) { Text(verbatim: "Search") }.textFieldStyle(.plain).focused($searching)
                .padding(.horizontal, 11).frame(height: 32).background(look.field, in: .rect(cornerRadius: Corner.control))
                .overlay { RoundedRectangle(cornerRadius: Corner.control).stroke(searching ? look.dim : look.rule) }
                .padding(.horizontal, 12).padding(.top, 42).padding(.bottom, 8)
                .onChange(of: app.query) { if !app.query.isEmpty, let first = app.listed.first { app.s.selected = first.id; if app.s.page != .covers { app.s.page = .game } } }
            side("Help", here: app.s.level == .expert ? app.s.page == .upkeep : app.s.page != .game && app.s.page != .covers) { app.s.page = .upkeep }
            side("All games", here: app.s.page == .covers) { app.s.page = .covers }
            if app.s.level == .expert { side("Bottles", here: app.s.page != .game && app.s.page != .covers && app.s.page != .upkeep) { app.s.page = .bottles } }
            side("Add a game", here: false) { app.sheet = .add }
            ScrollViewReader { p in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(sections(list), id: \.0) { name, games in
                            HStack { Text(verbatim: name); Spacer(); Text(verbatim: "\(games.count)") }.font(.system(size: 12.5, weight: .medium)).foregroundStyle(look.dim).padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 3).accessibilityAddTraits(.isHeader)
                            ForEach(games) { GameLine(game: $0, big: !app.query.isEmpty || $0.section == "Played").id($0.id) }
                        }
                        if app.noMatch, app.s.page != .game { Text(verbatim: "No game called “\(app.query)” in your library.").foregroundStyle(look.dim).padding(8).padding(.top, 8) }
                    }.padding(.horizontal, 8).padding(.bottom, 12)
                }
                .onChange(of: app.s.selected) { _, id in if let id { p.scrollTo(id) } }
            }
            Rectangle().fill(look.rule).frame(height: 1)
            HStack {
                SideRow(title: "Settings", here: false) { openSettings() }
                Text(verbatim: "Beta").font(.system(size: 12)).foregroundStyle(look.dim)
            }.padding(.leading, 8).padding(.trailing, 16).frame(height: 42)
        }
    }
    private func sections(_ l: [Item]) -> [(String, [Item])] {
        if !app.query.isEmpty { return l.isEmpty ? [] : [("Matches", l)] }
        let d = Dictionary(grouping: l, by: \.section)
        return Item.sections.compactMap { k in d[k].map { (k, $0) } }
    }
    private func side(_ t: String, here: Bool, _ action: @escaping () -> Void) -> some View {
        SideRow(title: t, here: here, action: action).padding(.horizontal, 8)
    }
}
extension AppModel {
    /// One line on how a game is doing, and whether it's bad news.
    func status(_ g: Item) -> (String, Bool) {
        if let l = launch, l.state == .starting, l.game == g.id { return ("Starting", false) }
        if g.running || (launch?.game == g.id && launch?.state == .open) { return ("Running", false) }
        if !g.installed, let id = g.steamID {
            if let i = installs[id], !i.steamOpen { return ("Download not finished", false) }
            if let i = installs[id] { return (i.total > 0 ? "Installing, \(Int(i.fraction * 100))%" : "Installing", false) }
            if asked.contains(id) { return ("Waiting for Steam", false) }
            if elsewhere[id] != nil { return ("Installed in Steam", false) }
        }
        if g.crash != nil { return ("Stopped by itself", true) }
        if let d = g.lastPlayed { return (dayName(d).capitalizedFirst, false) }
        return (g.isMac ? "On this Mac" : g.section, g.runs == .no && !g.installed)
    }
}
struct GameLine: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    let game: Item; let big: Bool
    @State private var over = false
    private var here: Bool { app.s.page == .game && app.selected?.id == game.id }
    var body: some View {
        let s = app.status(game), tall = big || game.home != nil || s.0.hasPrefix("Installing") || s.0.hasPrefix("Download") || s.0 == "Running" || s.1 && game.installed
        // Two bottles each have a Steam: which one matters more than when.
        let line = game.home.map { s.1 || s.0 == "Running" || s.0 == "Starting" ? "\(s.0), \($0)" : "In \($0)" } ?? s.0
        Button { app.open(game.id) } label: {
            HStack(spacing: 10) {
                Cover(game: game).frame(width: tall ? 31 : 17).clipShape(.rect(cornerRadius: Corner.picture))
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: game.name).fontWeight(big ? .medium : .regular).lineLimit(1)
                    if tall { Text(verbatim: line).font(.system(size: 13)).foregroundStyle(s.1 ? look.bad : look.dim).lineLimit(1).monospacedDigit() }
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 8).padding(.vertical, 4)
                .background(here ? look.sel : over ? look.ink.opacity(0.06) : .clear, in: .rect(cornerRadius: Corner.control)).contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { over = $0 }.accessibilityLabel("\(game.name), \(line)").accessibilityAddTraits(here ? .isSelected : [])
        .contextMenu { GameMenu(game: game, page: false) }
    }
}
struct GameMenu: View {
    @Environment(AppModel.self) private var app
    let game: Item; let page: Bool
    private func item(_ t: String, _ a: @escaping () -> Void) -> some View { Button(action: a) { Text(verbatim: t) } }
    var body: some View {
        if page { item("Open its page") { app.open(game.id) } }
        if game.installed {
            if game.running, !game.isMac { item("Quit the game") { app.quit(game.id) } } else { item(game.isStore ? "Open" : "Play") { app.play(game.id) } }
            if !game.isMac {
                item("Is something wrong?") { app.sheet = .why(game.id) }
                Divider()
                item("Put a shortcut on the Desktop") { app.shortcut(game.id) }
            }
            item("Change its pictures…") { app.sheet = .pictures(game.id) }
            Divider()
            item(game.fromSteam ? "Uninstall…" : "Take it off the list…") { app.sheet = .uninstall(game.id) }
        } else { item(game.steamID.flatMap { app.elsewhere[$0] } == nil ? "Install" : "Open Steam") { app.install(game.id) } }
    }
}

/// Typing goes to the search, arrows move in the list, Return plays.
struct Keys: ViewModifier {
    @Environment(AppModel.self) private var app
    @State private var monitor: Any?
    func body(content: Content) -> some View {
        content.onAppear {
            guard monitor == nil else { return }
            let app = app
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { e in
                nonisolated(unsafe) let e = e
                return MainActor.assumeIsolated { Self.handle(e, app) } ? e : nil
            }
        }
    }
    /// False when the event was used here.
    @MainActor static func handle(_ e: NSEvent, _ app: AppModel) -> Bool {
        guard !app.setup, let w = e.window, w.identifier?.rawValue.hasPrefix("main") == true, w.attachedSheet == nil else { return true }
        if e.type == .leftMouseDown {
            if e.clickCount == 2, Date().timeIntervalSince(app.coverClick) < 0.6, let g = app.selected, g.installed { app.coverClick = .distantPast; app.play(g.id); return false }
            return true
        }
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return true }
        let typing = w.firstResponder is NSTextView
        switch e.keyCode {
        case 125: app.step(1); return false
        case 126: app.step(-1); return false
        case 36, 76: if typing || w.firstResponder === w { app.main(); return false }; return true
        case 53:
            if app.launch?.state == .starting { app.cancelLaunch() } else if !app.query.isEmpty { app.query = "" } else { return true }
            return false
        case 48, 49, 123, 124: return true
        default:
            guard !typing, let c = e.characters, let u = c.unicodeScalars.first, CharacterSet.alphanumerics.contains(u) else { return true }
            app.query += c
            // The field selects its text when focused; put the cursor at the end.
            if let f = w.contentView?.firstTextField { w.makeFirstResponder(f); f.currentEditor()?.selectedRange = NSRange(location: 99, length: 0); DispatchQueue.main.async { f.currentEditor()?.selectedRange = NSRange(location: f.stringValue.utf16.count, length: 0) } }
            return false
        }
    }
}
extension NSView { var firstTextField: NSTextField? { if let t = self as? NSTextField, t.isEditable { return t }; for v in subviews { if let t = v.firstTextField { return t } }; return nil } }

struct NewCommands: Commands {
    @Environment(\.openWindow) private var open
    var body: some Commands {
        CommandGroup(replacing: .newItem) { Button { if AppModel.current?.setup != true { AppModel.current?.sheet = .add } } label: { Text(verbatim: "Add a Game…") }.keyboardShortcut("n") }
        CommandGroup(before: .windowList) { Button { open(id: "classic") } label: { Text(verbatim: "Classic Fable") }.keyboardShortcut("0", modifiers: [.command, .shift]); Divider() }
    }
}

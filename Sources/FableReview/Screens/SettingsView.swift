import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var page = "General"
    @State private var find = ""
    @State private var language = "Same as the Mac"
    let version: String
    static let pages = ["General", "Look", "Library", "Engines", "Storage", "Privacy", "About"]
    init(version: String, page: String = "General") { self.version = version; _page = State(initialValue: page) }

    struct Item: Identifiable { let page, group, title, detail: String; let control: AnyView; var id: String { page + title } }
    private func item(_ p: String, _ g: String, _ t: String, _ d: String, @ViewBuilder _ c: () -> some View) -> Item { Item(page: p, group: g, title: t, detail: d, control: AnyView(c())) }
    private func sw(_ k: String, _ t: String) -> Switch { Switch(title: t, on: app.flag(k)) }
    private func soon(_ t: String, _ what: String) -> Link_ { Link_(t) { app.say("In Fable, this \(what).") } }
    private var intro: [String: String] {["General": "How Fable behaves.", "Look": "Pick by eye. It changes straight away.", "Library": "Where your games and their pictures come from.", "Engines": "An engine runs Windows games on the Mac. Fable tests each one here before trusting it.", "Storage": "What Fable keeps on this Mac.", "Privacy": "Fable has no account and collects nothing. These are the only times it goes online.", "About": version]}
    private var items: [Item] {
        let used = { (e: String) in app.s.bottles.filter { $0.engine == e }.map(\.name).joined(separator: ", ") }
        var l = [
            item("General", "", "Language", "Changes the next time Fable opens.") { Choice(title: "Language", options: ["Same as the Mac", "English", "Español", "Português"], value: $language) },
            item("General", "", "Check for updates", "Asks GitHub for the newest version and tells you. Nothing installs without you.") { sw("updates", "Check for updates") },
            item("General", "", "Add new Steam games by itself", "When Steam finishes an install, the game appears in your list.") { sw("autoAdd", "Add new Steam games by itself") },
            item("General", "", "First setup", "Your bottles and games stay as they are.") { Link_("Run it again") { app.s.setUp = false; app.note("Ran setup again") } },
            item("Library", "Steam", "Games you own", app.s.hasKey ? "\(app.games.filter { !$0.owners.isEmpty }.count) games. Your key stays in your Keychain." : "Sign in to Steam to see them.") { Link_("Manage…") { app.show(.steam, inSettings: true) } },
            item("Library", "Steam", "Show games that aren’t installed", "Off shows only what’s on this Mac.") { sw("owned", "Show games that aren’t installed") },
            item("Library", "Pictures", "Get covers online", "From Steam, once per game.") { sw("covers", "Get covers online") },
            item("Library", "Will it run?", "Look up other players’ reports", "Asks ProtonDB about a game by its Steam number.") { sw("reports", "Look up other players’ reports") },
            item("Library", "Will it run?", "Let Fable choose settings", "It reads each game and picks what has worked. Your own choices always win.") { sw("choose", "Let Fable choose settings") },
            item("Library", "Will it run?", "Shared recipes", "A recipe is a tested set of settings for one game.") { soon("Import…", "opens a recipe file") },
        ]
        for (e, d) in [("Wine 10", "The safe choice. Passed all 6 checks."), ("Wine 11", "Newer. Passed all 6 checks."), ("Installer engine", "Runs setup files. Passed all 5 checks.")] {
            l.append(item("Engines", "Ready", e, d) { Text(e == "Installer engine" ? "Used for setup files" : used(e).isEmpty ? "Not used yet" : "Used by \(used(e))") })
        }
        if !app.s.removedEngines.contains("Game Porting Toolkit 3") { l.append(item("Engines", "Not used", "Game Porting Toolkit 3", "Failed its test. No bottle uses it.") { Link_("Remove…", bad: true) { app.show(.removeEngine("Game Porting Toolkit 3"), inSettings: true) } }) }
        l += [
            item("Engines", "Choices", "Check for newer engines", "Engines take about 7 GB in all.") { Link_("Check now") { app.say("Everything is up to date.") } },
            item("Engines", "Choices", "Use Game Porting Toolkit 4’s graphics", "Experimental. Turn it off if games misbehave.") { sw("gptk4", "Use Game Porting Toolkit 4’s graphics") },
            item("Storage", "", "Engines", "About 7 GB") { soon("Show in Finder", "opens the folder") },
            item("Storage", "", "Logs", "96 MB") { soon("Show in Finder", "opens the folder") },
            item("Storage", "", "Saved shaders", "76 MB. They make later starts faster and survive a restart.") { soon("Move to another disk…", "asks for a disk") },
            item("Storage", "", "Bottles", "Your games live in here. Uninstall from a game’s page.") { soon("Show in Finder", "opens the folder") },
            item("Privacy", "You choose", "GitHub", "To see if there’s a newer Fable. Sends nothing about you.") { sw("updates", "Check GitHub for updates") },
            item("Privacy", "You choose", "Steam’s picture server", "To get covers. Sends a game’s Steam number.") { sw("covers", "Get covers from Steam") },
            item("Privacy", "You choose", "ProtonDB", "To see how a game runs for others. Sends a game’s Steam number.") { sw("reports", "Ask ProtonDB") },
            item("Privacy", "Only when you ask", "Steam", "To list the games you own. Sends your key and account number to Steam, nobody else.") { if app.s.hasKey { Link_("Forget my key…", bad: true) { app.show(.forgetKey, inSettings: true) } } else { Text("No key saved") } },
            item("Privacy", "Only when you ask", "Engine downloads", "When a bottle needs an engine you don’t have.") { Text("From their makers") },
            item("About", "", "Updates", "Fable tells you when there’s a new version.") { Link_("Check now") { app.say("You have the newest version.") } },
            item("About", "", "Something wrong, or an idea?", "You see it and post it yourself.") { Link_("Write to us…") { app.show(.feedback, inSettings: true) } },
            item("About", "", "Built on", "With thanks to the people who make them.") { Text("Wine, Sikarugir, DXMT, innoextract") },
        ]
        return l
    }
    var body: some View {
        let look = app.s.look
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                TextField("Find a setting", text: $find).textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 30).background(look.field, in: .rect(cornerRadius: 8)).overlay { RoundedRectangle(cornerRadius: 8).stroke(look.rule) }.padding(.top, 42).padding(.bottom, 8)
                ForEach(Self.pages, id: \.self) { p in
                    let here = find.isEmpty && p == page
                    Button { page = p; find = ""; app.note("Settings: \(p)") } label: { Text(p).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).frame(height: 32).background(here ? look.sel : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect) }.buttonStyle(.plain).accessibilityAddTraits(here ? .isSelected : [])
                }
                Spacer()
            }.padding(.horizontal, 10).frame(width: 206).background(look.list)
            Rectangle().fill(look.rule).frame(width: 1)
            ScrollView { VStack(alignment: .leading, spacing: 0) { content(look) }.padding(.horizontal, 32).padding(.top, 38).padding(.bottom, 32).frame(maxWidth: .infinity, alignment: .leading) }.background(look.page)
        }
        .frame(width: 860, height: 600).ignoresSafeArea().font(.system(size: 15)).foregroundStyle(look.ink).tint(look.go).environment(\.look, look).preferredColorScheme(look.scheme)
        .overlay(alignment: .bottom) { ToastView().environment(\.look, look) }
        .sheet(item: app.sheet(inSettings: true)) { SheetView(sheet: $0).environment(app).environment(\.look, look) }
        .onChange(of: app.s.on["covers"]) { _, v in ArtStore.shared.allowed = v ?? true }
        .onAppear { app.note("Opened Settings") }
    }
    @ViewBuilder private func content(_ look: Look) -> some View {
        if find.isEmpty {
            Title(text: page, size: 26); Text(intro[page] ?? "").foregroundStyle(look.dim).padding(.top, 5).padding(.bottom, 8).fixedSize(horizontal: false, vertical: true)
            if page == "Look" { LookPicker().padding(.top, 10) }
            list(items.filter { $0.page == page }, by: \.group, look)
        } else {
            let words = AppModel.plain(find).split(separator: " "), hits = items.filter { i in let t = AppModel.plain("\(i.page) \(i.title) \(i.detail)"); return words.allSatisfy { t.contains($0) } }
            Title(text: "Found", size: 26)
            if "look theme dark midnight deep blue light appearance colour color".contains(AppModel.plain(find)) { LookPicker().padding(.top, 14) }
            else if hits.isEmpty { Text("No setting matches “\(find)”. Settings for one game are on that game’s page.").foregroundStyle(look.dim).padding(.top, 10) }
            list(hits, by: \.page, look)
        }
    }
    private func list(_ l: [Item], by key: KeyPath<Item, String>, _ look: Look) -> some View {
        ForEach(Array(l.enumerated()), id: \.element.id) { n, i in
            if !i[keyPath: key].isEmpty, n == 0 || l[n - 1][keyPath: key] != i[keyPath: key] { Text(i[keyPath: key]).font(.system(size: 13.5, weight: .medium)).foregroundStyle(look.dim).padding(.top, 22).accessibilityAddTraits(.isHeader) }
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 2) { Text(i.title); Text(i.detail).font(.system(size: 13)).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true) }
                Spacer(minLength: 0); i.control.multilineTextAlignment(.trailing).frame(maxWidth: 230, alignment: .trailing)
            }.padding(.vertical, 11)
            Rectangle().fill(look.rule).frame(height: 1)
        }
    }
}

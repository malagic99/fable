import SwiftUI

struct LookPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(maximum: 200), spacing: 18), GridItem(.flexible(maximum: 200))], alignment: .leading, spacing: 16) {
            ForEach(Look.allCases, id: \.self) { l in
                Button { withAnimation(.easeInOut(duration: 0.3)) { app.s.look = l } } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 0) {
                            l.list.frame(width: 62)
                            ZStack(alignment: .bottomLeading) {
                                l.page
                                VStack(alignment: .leading, spacing: 7) { Rectangle().fill(l.ink).frame(width: 56, height: 5); RoundedRectangle(cornerRadius: Corner.picture).fill(l.go).frame(width: 58, height: 11) }.padding(14)
                            }
                        }.frame(height: 92).clipShape(.rect(cornerRadius: Corner.picture))
                            .overlay { RoundedRectangle(cornerRadius: Corner.picture).strokeBorder(app.s.look == l ? look.go : look.rule, lineWidth: app.s.look == l ? 2 : 1) }
                        Text(verbatim: l.rawValue)
                    }.contentShape(.rect)
                }.buttonStyle(.plain).accessibilityAddTraits(app.s.look == l ? .isSelected : [])
            }
        }
    }
}

struct NewSettingsView: View {
    var page = "General"
    var body: some View { WithModel { Pages(page: page) } }

    static func ownedGames(_ n: Int, shown: Bool, key: Bool, list: Bool) -> String {
        guard key || list else { return "Fable needs your own Steam key to see them." }
        return (!list ? "No list yet." : shown ? "\(n) game\(n == 1 ? "" : "s")." : "Not shown.") + (key ? " Your key stays in your Keychain." : " No key saved, so the list isn’t updated.")
    }
    /// Who hears something from Fable by the player's choice, and what.
    static func services(_ s: AppSettings) -> [(title: String, detail: String)] {
        var all = [("Steam", "To list the games you own. Sends your key and account number to Steam, nobody else. It does this when you ask, and when a new or different Steam account signs in on this Mac.")]
        if s.onlineArtwork, !s.steamGridDBKey.trimmingCharacters(in: .whitespaces).isEmpty { all.append(("SteamGridDB", "For covers Steam doesn’t have. Sends the game’s name and your SteamGridDB key.")) }
        if s.onlineCompatibilityLookups { all.append(("ProtonDB", "Tells how well others could play a game. Sends the game’s Steam number when you open its bottle in classic Fable, or Everything else on a bottle’s page.")) }
        return all
    }

    private struct Item: Identifiable { let page, group, title, detail: String; let control: AnyView; var id: String { page + title } }
    struct Pages: View {
        @Environment(AppModel.self) private var app
        @Environment(\.openWindow) private var open
        @EnvironmentObject private var settings: SettingsManager
        @EnvironmentObject private var owned: SteamOwnedStore
        @State var page: String
        @State private var find = ""
        @State private var sheet: Sheet?
        static let pages = ["General", "Look", "Library", "Privacy", "About"]
        private func item(_ p: String, _ g: String, _ t: String, _ d: String, @ViewBuilder _ c: () -> some View) -> Item { Item(page: p, group: g, title: t, detail: d, control: AnyView(c())) }
        private func sw(_ k: WritableKeyPath<AppSettings, Bool>, _ t: String) -> Switch { Switch(title: t, on: $settings.settings[dynamicMember: k]) }
        private var intro: [String: String] { ["General": "How Fable behaves. Fable and Fable Beta share these.", "Look": "Pick by eye. It changes straight away.", "Library": "Where your games and their pictures come from.", "Privacy": "Fable has no account and collects nothing. These are the times it goes online.", "About": "Fable Beta \(AppUpdateChecker.currentVersion): the new interface on Fable’s own engine."] }
        private var items: [Item] {
            let n = app.games.filter { !$0.owners.isEmpty }.count
            return [
                item("General", "", "Add new Steam games by itself", "When Steam finishes an install, the game appears in your list.") { sw(\.autoAddSteamGames, "Add new Steam games by itself") },
                item("General", "", "How much Fable shows", app.s.level.gives) { Choice(title: "How much Fable shows", options: Level.allCases.map(\.name), value: Binding { app.s.level.name } set: { v in if let l = Level.allCases.first(where: { $0.name == v }) { app.setLevel(l) } }) },
                item("General", "", "First setup", "Checks everything is in place. Your games and settings stay as they are.") { Link_("Run it again") { app.sheet = nil; app.setup = true; open(id: "main") } },
                item("General", "", "Everything else", "Engines, language, defaults for new bottles and storage, in classic Fable.") { Link_("Open") { open(id: "classic") } },
                item("Library", "Steam", "Games you own", NewSettingsView.ownedGames(n, shown: settings.settings.steamOwnedEnabled, key: owned.hasKey, list: owned.lastFetched != nil)) { Link_("Manage…") { sheet = .steamAccount } },
                item("Library", "Steam", "Show games that aren’t installed", "Off shows only what’s on this Mac.") { sw(\.steamOwnedEnabled, "Show games that aren’t installed").disabled(owned.lastFetched == nil && !settings.settings.steamOwnedEnabled) },
                item("Library", "Pictures", "Get covers online", "From Steam, once per game. You can use your own on a game’s page.") { sw(\.onlineArtwork, "Get covers online") },
                item("Privacy", "You choose", "Steam’s picture server", "To get covers. Sends a game’s Steam number, or its name if it has none.") { sw(\.onlineArtwork, "Get covers from Steam") },
            ] + NewSettingsView.services(settings.settings).map { s in
                item("Privacy", "You choose", s.title, s.detail) { Text(verbatim: s.title != "Steam" ? "On" : owned.hasKey ? "Key in your Keychain" : "No key saved") }
            } + [
                item("Privacy", "Only when you ask", "What runs your games", "Fetched when a game needs something you don’t have.") { Text(verbatim: "From their makers") },
                item("Privacy", "Not in this beta", "Update check", "Fable Beta doesn’t look for updates.") { Text(verbatim: "Off") },
                item("About", "", "Something wrong, or an idea?", "You see it and post it yourself, on GitHub.") { Link_("Write to us…") { sheet = .feedback } },
                item("About", "", "Built on", "Wine, Sikarugir, DXMT, innoextract and cabextract, with thanks to the people who make them.") {
                    if let licences = Bundle.main.url(forResource: "Licences", withExtension: nil) { Link_("Show licences") { NSWorkspace.shared.open(licences) } }
                },
            ]
        }
        var body: some View {
            let look = app.s.look
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    TextField(text: $find, prompt: Text(verbatim: "Search").foregroundStyle(look.dim)) { Text(verbatim: "Search") }.textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 30).background(look.field, in: .rect(cornerRadius: Corner.control)).overlay { RoundedRectangle(cornerRadius: Corner.control).stroke(look.rule) }.padding(.top, 42).padding(.bottom, 8)
                    ForEach(Self.pages, id: \.self) { p in SideRow(title: p, here: find.isEmpty && p == page) { page = p; find = "" } }
                    Spacer()
                }.padding(.horizontal, 10).frame(width: 206).background(look.list)
                Rectangle().fill(look.rule).frame(width: 1)
                ScrollView { VStack(alignment: .leading, spacing: 0) { content(look) }.padding(.horizontal, 32).padding(.top, 38).padding(.bottom, 32).frame(maxWidth: .infinity, alignment: .leading) }.background(look.page)
            }
            .frame(width: 860, height: 600).ignoresSafeArea().font(.system(size: 15)).foregroundStyle(look.ink).tint(look.go).environment(\.look, look).preferredColorScheme(look.scheme)
            .sheet(item: $sheet) { SheetView(sheet: $0).environment(app).environment(\.look, look) }
        }
        @ViewBuilder private func content(_ look: Look) -> some View {
            if find.isEmpty {
                Title(text: page, size: 26); Text(verbatim: intro[page] ?? "").foregroundStyle(look.dim).padding(.top, 5).padding(.bottom, 8).fixedSize(horizontal: false, vertical: true)
                if page == "Look" { LookPicker().padding(.top, 10) }
                list(items.filter { $0.page == page }, by: \.group, look)
            } else {
                let words = AppModel.plain(find).split(separator: " "), hits = items.filter { i in let t = AppModel.plain("\(i.page) \(i.title) \(i.detail)"); return words.allSatisfy { t.contains($0) } }
                Title(text: "Found", size: 26)
                if "look theme dark midnight deep blue light appearance colour color".contains(AppModel.plain(find)) { LookPicker().padding(.top, 14) }
                else if hits.isEmpty { Text(verbatim: "No setting matches “\(find)”. Settings for one game are on that game’s page.").foregroundStyle(look.dim).padding(.top, 10) }
                list(hits, by: \.page, look)
            }
        }
        private func list(_ l: [Item], by key: KeyPath<Item, String>, _ look: Look) -> some View {
            ForEach(Array(l.enumerated()), id: \.element.id) { n, i in
                if !i[keyPath: key].isEmpty, n == 0 || l[n - 1][keyPath: key] != i[keyPath: key] { Text(verbatim: i[keyPath: key]).font(.system(size: 13.5, weight: .medium)).foregroundStyle(look.dim).padding(.top, 22).accessibilityAddTraits(.isHeader) }
                HStack(spacing: 24) {
                    VStack(alignment: .leading, spacing: 2) { Text(verbatim: i.title); Text(verbatim: i.detail).font(.system(size: 13)).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true) }
                    Spacer(minLength: 0); i.control.multilineTextAlignment(.trailing).frame(maxWidth: 230, alignment: .trailing)
                }.padding(.vertical, 11)
                Rectangle().fill(look.rule).frame(height: 1)
            }
        }
    }
}

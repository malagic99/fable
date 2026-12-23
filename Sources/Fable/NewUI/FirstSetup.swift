import SwiftUI

/// Makes the setup from the managers around it.
struct FirstSetupWindow: View {
    @Environment(AppModel.self) private var app
    @EnvironmentObject private var sikarugir: SikarugirManager
    @EnvironmentObject private var dxmt: DXMTManager
    @EnvironmentObject private var gptk: GPTKManager
    @EnvironmentObject private var winetricks: WinetricksManager
    @EnvironmentObject private var onboarding: OnboardingState
    @State private var shown = false
    var body: some View {
        ZStack {
            if shown, let setUp = app.setUp { FirstSetup(setUp: setUp, finish: finish, page: !setUp.running ? .welcome : setUp.asks ? .level : .ready) } else { app.s.look.page.ignoresSafeArea() }
        }.onAppear {
            app.setup = true; app.start()
            if app.setUp == nil { app.setUp = SetUp(work: SetUpWork(app: app, sikarugir: sikarugir, dxmt: dxmt, gptk: gptk, winetricks: winetricks)) }
            shown = true
        }
    }
    private func finish() {
        let steam = app.setUp?.steam == true, made = app.setUp?.bottle
        if made != nil { onboarding.source = steam ? .steam : .manual }
        app.setUp?.stop() // Its result has been used: the next setup starts afresh.
        onboarding.hasCompleted = true
        app.s.page = .game; app.setup = false; app.rebuild()
        if steam, let made { app.openSteam(in: made) }
    }
}

/// The first window: games first, one question, then Fable gets ready while
/// the games stay in sight.
struct FirstSetup: View {
    enum Page { case welcome, level, ready }
    @Environment(AppModel.self) private var app
    @EnvironmentObject private var components: ComponentManager
    let setUp: SetUp, finish: () -> Void
    @State var page = Page.welcome
    @State var query = ""
    @State private var picked: Item?
    @FocusState private var typing: Bool
    private var look: Look { app.s.look }

    /// Well-known games, for someone with no library yet. Only names: what
    /// Fable says about them comes from its own tests and the anti-cheat list.
    static let known: [Item] = [
        (2379780, "Balatro"), (1091500, "Cyberpunk 2077"), (1252330, "DEATHLOOP"), (292030, "The Witcher 3: Wild Hunt"), (1245620, "ELDEN RING"), (1145360, "Hades"),
        (1174180, "Red Dead Redemption 2"), (1643320, "S.T.A.L.K.E.R. 2"), (620, "Portal 2"), (1086940, "Baldur's Gate 3"), (502500, "ACE COMBAT 7: SKIES UNKNOWN"), (1172470, "Apex Legends"),
        (1144200, "Ready or Not"), (870780, "Control Ultimate Edition"), (367520, "Hollow Knight"), (1593500, "God of War"), (782330, "DOOM Eternal"), (413150, "Stardew Valley"),
        (489830, "The Elder Scrolls V: Skyrim Special Edition"), (271590, "Grand Theft Auto V"), (632470, "Disco Elysium"), (814380, "Sekiro: Shadows Die Twice"), (268910, "Cuphead"), (990080, "Hogwarts Legacy"),
        (504230, "Celeste"), (377160, "Fallout 4"), (1085660, "Destiny 2"), (8870, "BioShock Infinite"), (1151640, "Horizon Zero Dawn"), (105600, "Terraria"), (264710, "Subnautica"), (646570, "Slay the Spire"),
    ].map { Item(id: "known:\($0.0)", name: $0.1, place: .steam, steamID: $0.0) }

    private var matches: [Item] { Self.known.map { (AppModel.match($0.name, query), $0) }.filter { $0.0 > 0 }.sorted { $0.0 > $1.0 }.map(\.1) }
    private var shown: Item? { query.isEmpty ? picked : matches.first }

    var body: some View {
        GeometryReader { window in
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    switch page {
                    case .welcome: welcome
                    case .level: level
                    case .ready: if setUp.done { ready } else { working }
                    }
                }
                .padding(.horizontal, 48).padding(.top, max(56, window.size.height * 0.12)).padding(.bottom, 48)
                .frame(width: min(500, window.size.width * 0.46), height: window.size.height, alignment: .topLeading)
                wall
            }
        }
        .font(.system(size: 15)).foregroundStyle(look.ink).tint(look.go).background(look.page)
        .environment(\.look, look).preferredColorScheme(look.scheme).ignoresSafeArea().frame(minWidth: 900, minHeight: 600)
    }
    private func dim(_ t: String) -> some View { Text(verbatim: t).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true) }

    // MARK: The three pages

    @ViewBuilder private var welcome: some View {
        Title(text: "Play your Windows games on this Mac", size: 36)
        TextField(text: $query, prompt: Text(verbatim: "Find a game").foregroundStyle(look.dim)) { Text(verbatim: "Find a game") }
            .textFieldStyle(.plain).font(.system(size: 17)).focused($typing)
            .padding(.horizontal, 14).frame(height: 44).background(look.field, in: .rect(cornerRadius: Corner.control))
            .overlay { RoundedRectangle(cornerRadius: Corner.control).stroke(typing ? look.dim : look.rule) }
            .padding(.top, 26).onAppear { typing = true }
        answer.padding(.top, 18)
        Spacer(minLength: 16)
        GoButton(title: "Set up Fable with Steam") { begin(steam: true) }
        dim("Takes a few minutes, once.").padding(.top, 10)
        // Beside each other, or below when the window is small.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 22) { others }
            VStack(alignment: .leading, spacing: 10) { others }
        }.padding(.top, 14)
    }
    @ViewBuilder private var others: some View {
        Link_("My games aren’t on Steam") { begin(steam: false) }.fixedSize()
        // Always a way out: without a bottle there are still Mac games, and
        // the setup waits in Settings.
        Link_(app.games.isEmpty && app.bottles.isEmpty ? "Skip for now" : "Back to your games") { finish() }.fixedSize()
    }
    /// The work has already begun behind this page, so answering costs no time.
    @ViewBuilder private var level: some View {
        Title(text: "Have you played Windows games on a Mac before?", size: 30)
        dim("Your answer decides how much Fable shows. It changes nothing about how games run, and you can change it later in Settings.").padding(.top, 10).padding(.bottom, 14)
        ForEach(Level.allCases, id: \.self) { l in Pick(l.answer, l.gives) { app.setLevel(l); setUp.asks = false; page = .ready } }
        if !setUp.locked { Link_("Back") { back() }.padding(.top, 24) }
    }
    @ViewBuilder private var working: some View {
        Title(text: setUp.problem != nil ? "That didn’t work" : setUp.asksRosetta ? "One thing from Apple" : "Getting ready", size: 36)
        Group {
            if let p = setUp.problem { Text(verbatim: p).foregroundStyle(look.bad).textSelection(.enabled) }
            else if setUp.asksRosetta { Text(verbatim: "Windows games are built for Intel processors. Rosetta is the part of macOS that lets this Mac run them, and it isn’t installed yet. Installing it accepts Apple’s Rosetta licence.") }
            else { Text(verbatim: "Click a cover meanwhile to see whether it runs.").foregroundStyle(look.dim) }
        }.fixedSize(horizontal: false, vertical: true).padding(.top, 8).padding(.bottom, 16)
        ForEach(Array(setUp.steps.enumerated()), id: \.element) { i, s in line(i, s.rawValue) }
        if let d = download, let f = d.fraction { Bar(f: f).padding(.top, 8) }
        HStack(spacing: 22) {
            if setUp.problem != nil { GoButton(title: "Try again", wide: false) { setUp.again() } }
            else if setUp.asksRosetta { GoButton(title: "Install Rosetta", wide: false) { setUp.again(rosettaAgreed: true) } }
            if !setUp.locked { Link_("Back") { back() } }
            // Nobody gets stuck here: the rest of Fable opens without it.
            if setUp.problem != nil || setUp.asksRosetta { Link_("Skip for now") { setUp.stop(); finish() } }
        }.frame(minHeight: 34).padding(.top, 20)
        if shown != nil, setUp.problem == nil, !setUp.asksRosetta { answer.padding(.top, 24) }
    }
    @ViewBuilder private var ready: some View {
        Title(text: "Ready", size: 36)
        dim(setUp.steam ? "Next, Steam updates itself and asks you to sign in, in its own window. Fable never sees your password." : "After this, drop an installer on Fable’s window whenever you like.").padding(.top, 8)
        Text(verbatim: "Pick a look now, or later in Settings.").padding(.top, 20).padding(.bottom, 12)
        LookPicker()
        GoButton(title: setUp.steam ? "Open Steam" : "Start") { finish() }.padding(.top, 28)
    }
    private func begin(steam: Bool) { picked = shown; query = ""; setUp.start(steam: steam); setUp.asks = true; page = .level }
    private func back() { setUp.stop(); page = .welcome }

    // MARK: Parts

    private var download: DownloadProgress? {
        guard setUp.problem == nil, !setUp.asksRosetta, setUp.steps.indices.contains(setUp.at), setUp.steps[setUp.at] == .engine else { return nil }
        for id in [SikarugirManager.componentID, SikarugirManager.templateComponentID, WineManager.componentID] { if case .downloading(let p) = components.state(of: id) { return p } }
        return nil
    }
    private func line(_ i: Int, _ t: String) -> some View {
        let now = i == setUp.at, waits = setUp.asksRosetta
        return HStack(spacing: 10) {
            Group {
                if i < setUp.at { Image(systemName: "checkmark") }
                else if now, setUp.problem != nil { Image(systemName: "xmark").foregroundStyle(look.bad) }
                else if now, !waits { ProgressView().controlSize(.small) }
                else { Color.clear }
            }.font(.system(size: 12, weight: .semibold)).frame(width: 18, height: 18)
            Text(verbatim: t).foregroundStyle(i <= setUp.at ? look.ink : look.dim)
            if now, let d = download { Spacer(); Text(verbatim: d.bytesReceived.formatted(.byteCount(style: .file)) + (d.totalBytes.map { " of \($0.formatted(.byteCount(style: .file)))" } ?? "")).foregroundStyle(look.dim).monospacedDigit() }
        }.frame(height: 32).accessibilityElement(children: .combine).accessibilityValue(Text(verbatim: i < setUp.at ? "done" : now ? "working" : "waiting"))
    }
    @ViewBuilder private var answer: some View {
        // A name that isn't on the wall can still be on the anti-cheat list.
        let typed = query.isEmpty || !matches.isEmpty ? nil : app.answer(forGameNamed: query)
        if let g = shown { verdict(g.name, app.answer(forGameNamed: g.name)) }
        else if let typed, typed.0 != .unknown { verdict(query, typed) }
        else { dim(query.isEmpty ? "Type a name or click a cover to see whether it runs." : "Fable has no answer for that one yet. You can still try it once Fable is set up.") }
    }
    private func verdict(_ name: String, _ a: (Runs, String)) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: name).font(.system(size: 19, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            (Text(verbatim: a.0.rawValue + ". ").fontWeight(.semibold).foregroundStyle(a.0 == .no ? look.bad : look.ink) + Text(verbatim: a.1).foregroundStyle(look.dim)).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }
    /// Edge to edge. Typing brings what fits to the front and dims the rest.
    private var wall: some View {
        let found = query.isEmpty ? [] : matches, ids = Set(found.map(\.id)), games = found + Self.known.filter { !ids.contains($0.id) }
        return ScrollViewReader { p in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: 4)], spacing: 4) {
                    ForEach(games) { g in
                        Button { query = ""; picked = g } label: {
                            Cover(game: g, name: true).opacity(query.isEmpty || ids.contains(g.id) ? 1 : 0.2)
                                .overlay { if shown?.id == g.id { Rectangle().strokeBorder(look.go, lineWidth: 4) } }.contentShape(.rect)
                        }.buttonStyle(Press()).id(g.id).accessibilityLabel(Text(verbatim: g.name)).accessibilityAddTraits(shown?.id == g.id ? .isSelected : [])
                    }
                }
            }.scrollIndicators(.never).background(look.list).onChange(of: query) { if let first = games.first { p.scrollTo(first.id, anchor: .top) } }
        }
    }
}

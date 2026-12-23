import SwiftUI

struct GamePage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @Environment(\.openWindow) private var openWindow
    let game: Game
    private var launch: Launch? { app.launch?.game == game.id ? app.launch : nil }
    private var install: Install? { app.installs[game.id] }
    var body: some View {
        let quiet = launch?.live == true || install != nil
        GeometryReader { window in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if game.hasArt { banner(height: min(440, max(220, min(window.size.height * 0.36, window.size.width / 3.1)))) }
                    VStack(alignment: .leading, spacing: 0) {
                        Title(text: game.name).padding(.bottom, 8)
                        if !game.installed, !quiet { (Text(game.runs.rawValue + ". ").fontWeight(.semibold).foregroundStyle(game.runs == .no ? look.bad : look.ink) + Text(game.why)).padding(.bottom, 5) }
                        Text(facts).foregroundStyle(look.dim)
                        if game.crashed, !quiet { Text(launch?.state == .crashed ? "It stopped by itself soon after starting." : "It stopped by itself last time.").foregroundStyle(look.bad).padding(.top, 5) }
                        actions.padding(.top, 18)
                        if let i = install { InstallRecord(game: game, install: i).padding(.top, 22) }
                        if let l = launch, l.state != .crashed { LaunchRecord(game: game, launch: l).padding(.top, 22) }
                        if !quiet, game.installed { settings; contents }
                    }.padding(.horizontal, 48).padding(.top, game.hasArt ? 8 : 56).padding(.bottom, 56).frame(maxWidth: columnWidth + 96, alignment: .leading)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task { if game.hasArt { await ArtStore.shared.load(game.id, .hero) } }
    }
    /// The game's art, kept from the top down so heads stay in. The fade is the
    /// one gradient in the app: without it a hard edge cuts the picture.
    private func banner(height: CGFloat) -> some View {
        Color.clear.frame(height: height).background(look.list)
            .overlay(alignment: .top) { if let i = ArtStore.shared.image(game.id, .hero) { Image(nsImage: i).resizable().scaledToFill() } }.clipped()
            .overlay(alignment: .bottom) { LinearGradient(stops: [.init(color: look.page.opacity(0), location: 0), .init(color: look.page.opacity(0.6), location: 0.5), .init(color: look.page.opacity(0.93), location: 0.82), .init(color: look.page, location: 0.97)], startPoint: .top, endPoint: .bottom).frame(height: height * 0.55) }
            .accessibilityHidden(true)
    }
    private var facts: String {
        var f: [String] = []
        if let d = game.lastPlayed { f.append("Last played \(dayName(d)). \(playTime(game.minutes).prefix(1).uppercased() + playTime(game.minutes).dropFirst()) in all.") }
        else if game.steamMinutes > 0 { f.append("You’ve played it for \(playTime(game.steamMinutes)) on Steam.") }
        else { f.append(game.installed ? "Installed, not played here yet." : game.owners.isEmpty ? "Added from a file." : "You own it and haven’t played it.") }
        return f.joined(separator: " ")
    }
    @ViewBuilder private var actions: some View {
        HStack(spacing: 22) {
            if let l = launch, l.live {
                if l.state == .open { GoButton(title: "Go to the game") { openWindow(id: "game") }; Link_("Quit the game") { app.quitGame() } }
                else { GoButton(title: "Starting", busy: true) {}; Link_("Cancel") { app.cancelLaunch() } }
            } else if let i = install {
                if i.problem != nil { GoButton(title: "Try again") { app.install(game.id) } } else { GoButton(title: "Installing", busy: true) {} }
                Link_("Cancel") { app.cancelInstall(game.id) }
            } else if game.installed, game.crashed {
                GoButton(title: "See what happened") { app.show(.why(game.id)) }; Link_("Play anyway") { app.play(game.id) }
            } else if game.installed { GoButton(title: "Play", key: "Return") { app.play(game.id) } }
            else if game.runs == .no { Link_("Install it anyway") { app.install(game.id) } }
            else if game.runs == .mac {
                GoButton(title: "Get the Mac version") { app.note("Chose the Mac version of \(game.name)"); app.say("In Fable, this opens the game in Steam for Mac.") }
                Link_("Install the Windows one") { app.install(game.id) }
            } else {
                GoButton(title: "Install") { app.install(game.id) }
                Text("\(sizeName(game.sizeGB)). " + (app.owner(game).map { $0 == "Both accounts" ? "On both accounts." : "On \($0)’s account." } ?? "")).foregroundStyle(look.dim)
            }
        }
    }
    /// Closed until asked for: a newcomer never has to choose anything here.
    private var settings: some View {
        let n = [game.cap != "60 fps, steady", game.pad != "Automatic", game.lowMemory, game.graphics != "Chosen by Fable", game.metalFX != "Same as the bottle", !game.options.isEmpty].filter { $0 }.count
        return More("Change how it plays", note: n == 0 ? "Fable has chosen for you" : "\(n) changed by you") {
            changed("Frame rate", \.cap, "60 fps, steady", ["No limit", "120 fps", "60 fps, steady", "30 fps"])
            changed("Controller", \.pad, "Automatic", ["Automatic", "Act as PlayStation", "Act as Xbox"])
            Row("Use less memory", note: "If it stops by itself or stutters") { Switch(title: "Use less memory", on: app.bind(game, \.lowMemory, "memory")) }
            More("Technical settings") {
                if app.s.bottles.count > 1 { Row("Runs in") { Choice(title: "Runs in", options: app.s.bottles.map(\.name), value: app.bind(game, \.bottle, "the bottle")) } }
                changed("Graphics", \.graphics, "Chosen by Fable", ["Chosen by Fable", "D3DMetal", "DXMT", "DXVK"])
                changed("MetalFX upscaling", \.metalFX, "Same as the bottle", ["Same as the bottle", "On", "Off"])
                Row("Adaptive triggers") { Link_("Set up…") { app.show(.triggers) } }
                Row("Launch options") { Link_(game.options.isEmpty ? "Add…" : game.options) { app.show(.options(game.id)) } }
                Row("These settings") { Link_("Share them…") { app.show(.share(game.id)) } }
            }
        }.padding(.top, 14)
    }
    private func changed(_ title: String, _ path: WritableKeyPath<Game, String>, _ normal: String, _ options: [String]) -> some View {
        HStack(spacing: 10) {
            Row(title, note: game[keyPath: path] == normal ? nil : "Changed by you") { Choice(title: title, options: options, value: app.bind(game, path, title.lowercased())) }
            if game[keyPath: path] != normal { Link_("Undo") { app.change(game.id) { $0[keyPath: path] = normal }; app.note("Undid \(title.lowercased())") } }
        }
    }
    private var contents: some View {
        Part("This game") {
            if !game.crashed { Row("Something wrong?") { Link_("Check it") { app.show(.why(game.id)) } } }
            if let o = app.owner(game) { Row("Steam account", o) }
            if game.played != nil { Row("It played") { Choice(title: "It played", options: Game.answers, value: Binding { game.played ?? "" } set: { app.answer(game.id, $0) }) } }
            Row("Size on disk", sizeName(game.sizeGB))
            Row("Desktop shortcut") { Link_("Make one") { app.say("In Fable, a shortcut to \(game.name) appears on the Desktop.") } }
            Row("Remove it") { Link_("Uninstall…", bad: true) { app.show(.uninstall(game.id)) } }
        }
    }
}
struct Bar: View {
    @Environment(\.look) private var look
    let f: Double
    var body: some View {
        GeometryReader { g in ZStack(alignment: .leading) { Rectangle().fill(look.ink.opacity(0.15)); Rectangle().fill(look.go).frame(width: g.size.width * min(1, max(0, f))) } }.frame(height: 3)
            .accessibilityElement().accessibilityLabel("Progress").accessibilityValue("\(Int(f * 100)) percent")
    }
}
struct InstallRecord: View {
    @Environment(\.look) private var look
    let game: Game; let install: Install
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Bar(f: install.fraction)
            if let p = install.problem { Text(p).foregroundStyle(look.bad).fixedSize(horizontal: false, vertical: true) }
            else {
                Text("\(install.phase), \(Int(install.fraction * 100))%. " + (install.secondsLeft > 0 ? "About \(install.secondsLeft) s left." : "")).monospacedDigit()
                if install.phase == "Downloading" { Row("Downloaded", "\(sizeName(game.sizeGB * install.fraction / 0.85)) of \(sizeName(game.sizeGB))") }
                Text("You can keep browsing, or play something else.").foregroundStyle(look.dim)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct LaunchRecord: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    let game: Game; let launch: Launch
    var body: some View {
        TimelineView(.periodic(from: launch.began, by: launch.state == .starting ? 0.25 : 60)) { t in
            let now = max(0, Int(t.date.timeIntervalSince(launch.began))), usual = game.usualStart ?? 10
            VStack(alignment: .leading, spacing: 4) {
                if launch.state == .starting { Bar(f: min(0.96, t.date.timeIntervalSince(launch.began) / Double(usual))) }
                Text(head(now)).padding(.vertical, 4).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                if launch.needsSignIn { Link_("Show Steam’s window") { app.steamWindow = true } }
                ForEach(Array(LaunchStep.allCases.enumerated()), id: \.offset) { i, s in
                    let done = i < launch.times.count, cur = i == launch.times.count && launch.state == .starting
                    if done && launch.live || launch.state == .starting {
                        Row(s.rawValue, done ? "\(launch.times[i]) s" : cur ? "\(max(0, Int(t.date.timeIntervalSince(launch.stepBegan)))) s" : "next").opacity(done || cur ? 1 : 0.5).monospacedDigit()
                    }
                }
                if case .quit = launch.state, game.played == nil {
                    HStack(spacing: 18) { Text("Did it play properly?"); Link_("Yes") { app.answer(game.id, "Properly") }; Link_("Not quite") { app.answer(game.id, "Not quite"); app.show(.why(game.id)) } }
                }
                if launch.state == .open { Row("Memory it uses", "3.1 of \(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GB"); Row("This Mac", "cool, running at full speed") }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func head(_ now: Int) -> String {
        switch launch.state {
        case .starting: launch.needsSignIn ? "Steam wants you to sign in. The game starts by itself after that."
            : game.usualStart.map { now > $0 + 4 ? "\(now) s. Slower than usual, still working." : "\(now) s, usually about \($0) s" } ?? "\(now) s. The first start takes longest."
        case .open: "The game is open."
        case .quit(let m): "You played for \(playTime(m))."
        case .cancelled: "Cancelled. Nothing was changed."
        case .crashed: "It stopped by itself."
        }
    }
}

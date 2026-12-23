import SwiftUI
import UniformTypeIdentifiers

/// One window, one job. Every sheet closes with Escape.
struct SheetView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    let sheet: Sheet
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(28).frame(width: 540, alignment: .leading).background(look.page).font(.system(size: 15)).foregroundStyle(look.ink).tint(look.go).preferredColorScheme(look.scheme)
            .onExitCommand { app.sheet = nil }
    }
    /// With a single bottle, there’s no need to name it.
    private var only: Bool { app.s.bottles.count < 2 }
    @ViewBuilder private var content: some View {
        switch sheet {
        case .add: AddSheet()
        case .confirmAdd(let n): ConfirmAdd(file: n)
        case .steam:
            top("Your Steam games", "Your key lets Fable ask Steam what you own. It stays in this Mac’s Keychain.")
            Row("Key", app.s.hasKey ? "saved in your Keychain" : "not added")
            ForEach(Array(AppModel.accounts.enumerated()), id: \.offset) { i, a in Row(a, "\(app.games.filter { $0.owners.contains(i) }.count) games") }
            Row("Newest list") { Link_("Fetch again") { app.say("Fetched. Nothing new.") } }
            end("Done", cancel: nil) {}
        case .forgetKey: ask("Forget your Steam key?", ["Fable removes the key and the list of games you own. Installed games stay.", "To bring the list back, you add the key again."], "Forget it") {
            let old = app.s; app.s.games.removeAll { !$0.installed }; app.s.hasKey = false; app.say("Your key and list are gone from this Mac.") { app.s = old } }
        case .uninstall(let id):
            let g = app.game(id)
            ask("Uninstall \(g?.name ?? "it")?", ["This frees \(sizeName(g?.sizeGB ?? 0)). You can install it again from the list.", "Saves kept inside the game’s folder go with it. Steam keeps its own copy only for games with Steam Cloud."], "Uninstall") { app.uninstall(id) }
        case .deleteBottle(let b):
            let n = app.games.filter { $0.installed && $0.bottle == b }.count
            ask("Delete \(b)?", [n == 0 ? "It has no games in it." : "Its \(n) game\(n == 1 ? " goes" : "s go") too, with any saves kept inside.", "This can’t be undone. An export first keeps a copy."], "Delete it") {
                for g in app.games where g.bottle == b { app.change(g.id) { $0.installed = false; $0.lastPlayed = nil } }
                app.s.bottles.removeAll { $0.name == b }; app.go(.upkeep); app.say("\(b) is deleted.") }
        case .forceStop(let b): ask(only ? "Close everything?" : "Close everything in \(b)?", ["Games and Steam close at once, and anything unsaved is lost. Use this only when something won’t close."], "Force it to stop") { app.quitGame(); app.say("Everything has stopped.") }
        case .goBack(let b): ask("Go back to \(app.s.bottles.first { $0.name == b }?.undoDay ?? "before")?", ["\(only ? "Your setup" : b) returns to how it was on \(app.s.bottles.first { $0.name == b }?.undo ?? "that day"), settings and files.", "Everything since then is undone, including game updates and saves kept with your games. Fable saves today’s state first, so you can come back."], "Go back") { app.say("Everything is back as it was.") { app.say("Back to today.") } }
        case .removeEngine(let e): ask("Remove \(e)?", ["No bottle uses it. You can download it again later."], "Remove it") { app.s.removedEngines.insert(e); app.say("\(e) is removed.") { app.s.removedEngines.remove(e) } }
        case .rename(let b): Rename(old: b)
        case .exportBottle(let b):
            top("Export \(b)", "What is it for?")
            Pick("A backup for me", "Everything: games, saves and your Steam sign-in. Don’t share this one.") { app.sheet = nil; app.say("In Fable, this saves a full backup.") }
            Pick("A clean bottle for a friend", "The setup only. No games, no sign-in, nothing personal.") { app.sheet = nil; app.say("In Fable, this saves a clean copy.") }
            end(nil) {}
        case .newBottle: NewBottle()
        case .feedback:
            top("Write to us", "In Fable, this opens a public page with your text filled in. You read it and post it yourself.")
            end("OK", cancel: nil) {}
        case .triggers: Triggers()
        case .report(let id): if let g = app.game(id) { Report(game: g) }
        case .why(let id): if let g = app.game(id) {
            let d = app.engine.diagnose(g)
            Checks(title: g.crashed ? "What happened" : "Is something wrong?", sub: g.name, checks: d.checks, answer: d.answer,
                   fix: d.fix.map { f in ("Try that", { app.change(id) { $0.graphics = f; $0.crashed = false }; app.sheet = nil; app.note("Took the suggested fix"); app.play(id) }) }
                       ?? (g.crashed ? ("Try again", { app.sheet = nil; app.play(id) }) : nil),
                   report: id) }
        case .testEngine(let e): Checks(title: "Testing \(e)", sub: "Fable runs six small Windows programs and checks what they draw.", checks: ["Windows programs start", "DirectX loads", "DirectX 12 starts", "It finds the graphics chip", "DirectX 11 starts", "A picture appears"].map { Check(title: $0, detail: "") }, answer: "All six passed. This engine is ready for games.", fix: nil, report: nil)
        case .options(let id): Options(id: id)
        case .share:
            top("Share this setup", "Settings and your Mac’s model go in. Your name, files and saves don’t.")
            Pick("Save it as a file", "Anyone with Fable can open it.") { app.sheet = nil; app.say("In Fable, this saves a recipe file.") }
            Pick("Suggest it for everyone", "Opens a page on GitHub. You read it and post it yourself.") { app.sheet = nil; app.say("In Fable, this opens GitHub.") }
            end(nil) {}
        }
    }
    private func top(_ t: String, _ d: String) -> some View { SheetTop(title: t, detail: d) }
    private func end(_ yes: String?, cancel: String? = "Cancel", _ action: @escaping () -> Void) -> some View { SheetEnd(yes: yes, cancel: cancel, action: action) }
    @ViewBuilder private func ask(_ t: String, _ lines: [String], _ yes: String, _ action: @escaping () -> Void) -> some View {
        Title(text: t, size: 23)
        ForEach(lines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true).padding(.top, 10) }
        SheetEnd(yes: yes, cancel: "Keep it", danger: true, action: action)
    }
}
struct SheetTop: View {
    @Environment(\.look) private var look
    let title: String; var detail = ""
    var body: some View { VStack(alignment: .leading, spacing: 6) { Title(text: title, size: 23); if !detail.isEmpty { Text(detail).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true) } }.padding(.bottom, 14) }
}
struct SheetEnd: View {
    @Environment(AppModel.self) private var app
    var yes: String?; var cancel: String? = "Cancel"; var danger = false; var ok = true; let action: () -> Void
    var body: some View {
        HStack(spacing: 22) {
            Spacer()
            if danger, let yes { Link_(yes, bad: true) { app.sheet = nil; action() } }
            if let cancel {
                if danger { GoButton(title: cancel, wide: false) { app.sheet = nil; app.note("Backed out") }.keyboardShortcut(.defaultAction) } else { Link_(yes == nil ? "Close" : cancel) { app.sheet = nil } }
            }
            if !danger, let yes { GoButton(title: yes, wide: false) { app.sheet = nil; action() }.keyboardShortcut(.defaultAction).disabled(!ok).opacity(ok ? 1 : 0.45) }
        }.padding(.top, 24)
    }
}
struct Field: View {
    @Environment(\.look) private var look
    let title: String; var hint = ""; @Binding var text: String
    var body: some View { HStack(spacing: 18) { Text(title); Spacer(); TextField(hint, text: $text).textFieldStyle(.plain).padding(.horizontal, 10).frame(width: 290, height: 32).background(look.field, in: .rect(cornerRadius: Corner.control)).overlay { RoundedRectangle(cornerRadius: Corner.control).stroke(look.rule) }.accessibilityLabel(title) }.padding(.vertical, 5) }
}
private struct AddSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @State private var picking = false
    @State private var over = false
    var body: some View {
        SheetTop(title: "Add a game")
        Button { picking = true } label: {
            VStack(spacing: 4) { Text("Drop it here, or choose a file").font(.system(size: 16, weight: .medium)); Text("An installer, a game’s folder, or a Mac app").foregroundStyle(look.dim) }
                .frame(maxWidth: .infinity).padding(.vertical, 30).background(over ? look.ink.opacity(0.06) : .clear, in: .rect(cornerRadius: Corner.control)).overlay { RoundedRectangle(cornerRadius: Corner.control).stroke(over ? look.ink : look.dim.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }.contentShape(.rect)
        }.buttonStyle(Press())
            .dropDestination(for: URL.self) { u, _ in take(u.first) } isTargeted: { over = $0 }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.item, .folder]) { _ = take(try? $0.get()) }
        Pick("Use a sample installer", "Only in this review copy, if you have no file at hand.") { app.sheet = .confirmAdd("setup_the_lost_lighthouse_1.2.exe"); app.note("Used the sample installer") }
        Pick("From Steam", "Games you own are already in your list. Pick one there and press Install.") { app.sheet = nil; if !app.s.signedIn { app.steamWindow = true } }
        Pick("From Epic or GOG", "Bring over games you installed with Heroic, another game app.") { app.sheet = nil; app.say("In Fable, this lists your Heroic games.") }
        Pick("From a friend", "Open a setup someone shared with you.") { app.sheet = nil; app.say("In Fable, this opens an exported bottle.") }
        SheetEnd { }
    }
    /// Reads the name only. The file itself is never opened.
    private func take(_ u: URL?) -> Bool { guard let u else { return false }; app.note("Chose a file to add"); app.sheet = .confirmAdd(u.lastPathComponent); return true }
}
private struct ConfirmAdd: View {
    @Environment(AppModel.self) private var app
    let file: String
    @State private var name = ""
    @State private var bottle = "Steam Ready"
    var body: some View {
        SheetTop(title: "Install this game?", detail: file)
        Field(title: "Name", text: $name)
        if app.s.bottles.count > 1 { Row("Goes in") { Choice(title: "Goes in", options: app.s.bottles.map(\.name), value: $bottle) } }
        SheetEnd(yes: "Install", ok: !name.trimmingCharacters(in: .whitespaces).isEmpty) { app.addFile(name: name) }
            .onAppear {
                name = (file as NSString).deletingPathExtension.replacingOccurrences(of: #"(?i)^(setup|install(er)?)[_\- ]+|[_\- ]+v?\d+(\.\d+)+.*$"#, with: "", options: .regularExpression).replacingOccurrences(of: "_", with: " ").capitalized
                bottle = app.s.bottles.first?.name ?? "Steam Ready"
            }
    }
}
private struct Rename: View {
    @Environment(AppModel.self) private var app
    let old: String
    @State private var name = ""
    var body: some View {
        SheetTop(title: "Rename this bottle"); Field(title: "Name", text: $name).onAppear { name = old }
        SheetEnd(yes: "Rename", ok: !name.isEmpty && (name == old || !app.s.bottles.contains { $0.name == name })) {
            if let i = app.s.bottles.firstIndex(where: { $0.name == old }) { app.s.bottles[i].name = name }
            for g in app.games where g.bottle == old { app.change(g.id) { $0.bottle = name } }
            app.s.page = .bottle(name)
        }
    }
}
private struct NewBottle: View {
    @Environment(AppModel.self) private var app
    @State private var name = "My bottle"
    @State private var kind = "Steam"
    @State private var b = Bottle(name: "")
    var body: some View {
        SheetTop(title: "New bottle", detail: "Most people need only one. Make another to try things safely.")
        Field(title: "Name", text: $name)
        Row("Made for") { Choice(title: "Made for", options: ["Steam", "Epic or GOG", "Installers of my own", "Older games"], value: $kind) }
        More("More choices") {
            Row("Engine") { Choice(title: "Engine", options: ["Wine 10", "Wine 11"], value: $b.engine) }
            Row("Windows version") { Choice(title: "Windows version", options: ["Windows 11", "Windows 10", "Windows 7"], value: $b.windows) }
        }
        SheetEnd(yes: "Create", ok: !name.isEmpty && !app.s.bottles.contains { $0.name == name }) { b.name = name; app.s.bottles.append(b); app.go(.bottle(name)); app.say("\(name) is ready.") }
    }
}
private struct Triggers: View {
    @Environment(AppModel.self) private var app
    @State private var l = "Off"
    @State private var r = "Off"
    var body: some View {
        SheetTop(title: "Adaptive triggers", detail: "How a DualSense’s triggers feel. Needs a cable.")
        let o = ["Off", "Steady resistance", "Like a gun’s trigger", "Vibrates"]
        Row("Left trigger") { Choice(title: "Left trigger", options: o, value: $l) }; Row("Right trigger") { Choice(title: "Right trigger", options: o, value: $r) }
        SheetEnd(yes: "Save") { app.say("Saved.") }
    }
}
private struct Options: View {
    @Environment(AppModel.self) private var app
    let id: Int
    @State private var o = ""
    @State private var e = ""
    var body: some View {
        SheetTop(title: "Launch options", detail: app.game(id)?.name ?? "")
        Field(title: "Options", hint: "-windowed -skipintro", text: $o).onAppear { o = app.game(id)?.options ?? ""; e = app.game(id)?.environment ?? "" }
        More("Environment") { Field(title: "Variables", hint: "KEY=VALUE", text: $e) }
        SheetEnd(yes: "Save") { app.change(id) { $0.options = o; $0.environment = e }; app.say("Saved. Used from the next start.") }
    }
}
private struct Checks: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    let title: String, sub: String, checks: [Check], answer: String
    let fix: (String, () -> Void)?
    let report: Int?
    @State private var shown = 0
    var body: some View {
        SheetTop(title: title, detail: sub)
        ForEach(Array(checks.enumerated()), id: \.offset) { i, c in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: c.ok ? "checkmark" : "xmark").font(.system(size: 11, weight: .bold)).opacity(i < shown ? 1 : 0).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) { Text(c.title).fontWeight(.medium); if !c.detail.isEmpty { Text(c.detail).font(.system(size: 13.5)).foregroundStyle(look.dim).opacity(i < shown ? 1 : 0) } }
            }.foregroundStyle(i < shown && !c.ok ? look.bad : look.ink).opacity(i < shown ? 1 : 0.45).padding(.vertical, 5).accessibilityElement(children: .combine)
        }
        VStack(alignment: .leading, spacing: 14) { Text(answer).fixedSize(horizontal: false, vertical: true); HStack(spacing: 22) { if let fix { GoButton(title: fix.0, wide: false, action: fix.1) }; if let report { Link_("Report it…") { app.show(.report(report)) } } } }.padding(.top, 14).opacity(shown >= checks.count ? 1 : 0)
        SheetEnd { }.task { for i in 1...checks.count { await app.engine.pause(0.4); if Task.isCancelled { return }; shown = i } }
    }
}
/// Everything a report holds, shown before it goes anywhere. Fable sends nothing.
private struct Report: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    let game: Game
    @State private var saw = ""
    var body: some View {
        SheetTop(title: "Report a problem", detail: "Fable sends nothing by itself. This is everything in the report.")
        Row("Game", game.name)
        Row("What happened", game.crashed ? (game.clue ?? "It stopped by itself") : game.played == "Not quite" ? "It didn’t play properly" : "Nothing Fable noticed")
        Row("This Mac", "its chip, memory and macOS")
        Row("Fable", "its version and this game’s settings")
        Row("Last lines of the game’s log", "names and folders taken out")
        Text("What did you see?").padding(.top, 14)
        TextField("Black screen, no sound, it closed…", text: $saw, axis: .vertical).textFieldStyle(.plain).lineLimit(3, reservesSpace: true).padding(10)
            .background(look.field, in: .rect(cornerRadius: Corner.control)).overlay { RoundedRectangle(cornerRadius: Corner.control).stroke(look.rule) }.padding(.top, 6)
        HStack(spacing: 22) {
            GoButton(title: "Save the report…", wide: false) { app.sheet = nil; app.note("Saved a report"); app.say("In Fable, this saves a file you can send to us.") }
            Link_("Post it on GitHub…") { app.sheet = nil; app.note("Chose GitHub for a report"); app.say("In Fable, this opens a public page. You read it and post it yourself.") }
            Spacer()
            Link_("Cancel") { app.sheet = nil }
        }.padding(.top, 22)
    }
}

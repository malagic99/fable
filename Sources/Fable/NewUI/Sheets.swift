import SwiftUI

/// One window, one job. Every sheet closes with Escape.
struct SheetView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    let sheet: Sheet
    var body: some View {
        if let old = classic { old.font(nil).foregroundStyle(Color.primary).tint(nil) }
        else {
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(28).frame(width: 540, alignment: .leading).background(look.page).font(.system(size: 15)).foregroundStyle(look.ink).tint(look.go).preferredColorScheme(look.scheme)
                .onExitCommand { app.sheet = nil }
        }
    }
    /// Fable's own dialogs, for the jobs this interface doesn't draw yet.
    private var classic: AnyView? {
        switch sheet {
        case .installer(let u, let b): app.bottle(b).map { AnyView(GameInstallerView(bottle: $0, installerExe: u)) }
        case .gog(let u, let b): app.bottle(b).map { AnyView(GOGInstallView(bottle: $0, installer: u) { app.sheet = .installer($0, b) }) }
        case .copyIn(let u, let b): app.bottle(b).map { AnyView(ImportGameView(bottle: $0, executable: u)) }
        case .heroic: AnyView(HeroicImportView())
        case .macSteam: AnyView(NativeSteamImportView())
        case .steamAccount: AnyView(SteamOwnedSetupView())
        case .newBottle: AnyView(CreateBottleView())
        case .feedback: AnyView(FeedbackSheet())
        case .report(let id): app.game(id).flatMap(app.entry).map { e in
            AnyView(ProblemReportSheet(game: e.game, bottle: e.bottle, extra: app.kit.stats.crossBackendCrash(e.game.id).map { c in
                [GameDoctor.crossBackendFinding(signature: c.signature, backends: c.backends.map { GraphicsBackend(rawValue: $0)?.shortName ?? $0 })] } ?? []))
        }
        default: nil
        }
    }
    @ViewBuilder private var content: some View {
        switch sheet {
        case .add: AddSheet()
        case .addFile(let u): ConfirmAdd(file: u)
        case .uninstall(let id):
            if let g = app.game(id) {
                if g.fromSteam {
                    ask("Uninstall \(g.name)?", Words.uninstall, "Uninstall") { app.uninstall(id) }
                    Link_("Only take it off the list") { app.sheet = nil; app.takeOffList(id) }
                } else { ask("Take \(g.name) off the list?", ["Its files stay on this Mac. You can add it again later."], "Take it off") { app.uninstall(id) } }
            }
        case .deleteBottle(let id):
            if let b = app.bottle(id) {
                ask("Delete \(b.name)?", Words.delete(b), "Delete it") {
                    guard app.kit.launcher.isBottleIdle(b) else { app.say("Close Steam and any game in \(b.name) first."); return }
                    do { try app.kit.bottles.deleteBottle(id); app.s.page = .upkeep; app.say("\(b.name) is deleted.") } catch { app.problem(error) }
                }
            }
        case .forceStop(let id):
            if let b = app.bottle(id) { ask("Close everything in \(b.name)?", ["Games and Steam in it close at once, and anything unsaved is lost. Use this only when something won’t close."], "Force it to stop") { app.forceStop(b) } }
        case .goBack(let id):
            if let b = app.bottle(id), let p = app.restorePoint(id) {
                let lost = RestorePoints.gamesLost(current: b, restoring: p).map(\.name)
                ask("Go back to \(dayName(p.date))?", ["\(b.name) returns to how it was on \(p.date.formatted(date: .long, time: .shortened)), settings and files.", "Everything in it since then is undone, including game updates and saves." + (lost.isEmpty ? "" : " These games go: \(lost.joined(separator: ", ")).") + " Fable saves today’s state first, so you can come back."], "Go back") { app.goBack(b) }
            }
        case .replaceKept(let id):
            if let b = app.bottle(id), let p = app.restorePoint(id) {
                let lost = RestorePoints.gamesLost(current: p.bottle, restoring: RestorePoint(date: p.date, reason: p.reason, bottle: b)).map(\.name)
                ask("Give up what Go back kept?", ["When you went back on \(dayName(p.date)), Fable kept \(b.name) as it was before. This change can’t be undone without a new saved state, and there is room for one.", lost.isEmpty ? "The kept state is deleted for good." : "The kept state is deleted for good, and these games are only in it: \(lost.joined(separator: ", "))."], "Delete it and go on") { app.goOn?(); app.goOn = nil }
            }
        case .rename(let id): if let b = app.bottle(id) { Rename(bottle: b) }
        case .why(let id): if let g = app.game(id) { Checks(game: g) }
        case .triggers(let id):
            if let g = app.game(id), let e = app.entry(g) {
                Triggers(name: g.name, own: e.game.triggerProfile, bottle: e.bottle.triggerProfile) { p in app.edit(g) { $0.triggerProfile = p }; app.kit.launcher.refreshTriggers() }
            }
        case .bottleTriggers(let id):
            if let b = app.bottle(id) { Triggers(name: "Every game in \(b.name) without its own choice", own: b.triggerProfile, bottle: nil) { app.setTriggers($0 ?? .off, for: id) } }
        case .pictures(let id): if let g = app.game(id) { Pictures(game: g) }
        case .options(let id): if let g = app.game(id), let e = app.entry(g) { Options(item: g, game: e.game) }
        default: EmptyView()
        }
    }
    @ViewBuilder private func ask(_ t: String, _ lines: [String], _ yes: String, _ action: @escaping () -> Void) -> some View {
        Title(text: t, size: 23)
        ForEach(lines, id: \.self) { Text(verbatim: $0).fixedSize(horizontal: false, vertical: true).padding(.top, 10) }
        SheetEnd(yes: yes, cancel: "Keep it", danger: true, action: action)
    }
}
struct SheetTop: View {
    @Environment(\.look) private var look
    let title: String; var detail = ""
    var body: some View { VStack(alignment: .leading, spacing: 6) { Title(text: title, size: 23); if !detail.isEmpty { Text(verbatim: detail).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true) } }.padding(.bottom, 14) }
}
struct SheetEnd: View {
    @Environment(AppModel.self) private var app
    var yes: String?; var cancel: String? = "Cancel"; var danger = false; var ok = true; var closes = true; let action: () -> Void
    private func run() { if closes { app.sheet = nil }; action() }
    var body: some View {
        HStack(spacing: 22) {
            Spacer()
            if danger, let yes { Link_(yes, bad: true) { run() } }
            if let cancel {
                if danger { GoButton(title: cancel, wide: false) { app.sheet = nil }.keyboardShortcut(.defaultAction) } else { Link_(yes == nil ? "Close" : cancel) { app.sheet = nil } }
            }
            if !danger, let yes { GoButton(title: yes, wide: false) { run() }.keyboardShortcut(.defaultAction).disabled(!ok).opacity(ok ? 1 : 0.45) }
        }.padding(.top, 24)
    }
}
struct Field: View {
    @Environment(\.look) private var look
    let title: String; var hint = ""; @Binding var text: String
    var body: some View { HStack(spacing: 18) { Text(verbatim: title); Spacer(); TextField(text: $text, prompt: Text(verbatim: hint).foregroundStyle(look.dim)) { Text(verbatim: title) }.labelsHidden().textFieldStyle(.plain).padding(.horizontal, 10).frame(width: 290, height: 32).background(look.field, in: .rect(cornerRadius: Corner.control)).overlay { RoundedRectangle(cornerRadius: Corner.control).stroke(look.rule) } }.padding(.vertical, 5) }
}
struct Pick: View {
    @Environment(\.look) private var look
    let title: String, detail: String, action: () -> Void
    @State private var over = false
    init(_ t: String, _ d: String, action: @escaping () -> Void) { title = t; detail = d; self.action = action }
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) { Text(verbatim: title).fontWeight(.medium).underline(over); Text(verbatim: detail).font(.system(size: 13.5)).foregroundStyle(look.dim) }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12).overlay(alignment: .bottom) { Rectangle().fill(look.rule).frame(height: 1) }.contentShape(.rect)
        }.buttonStyle(Press()).onHover { over = $0 }
    }
}
private struct AddSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @Environment(\.openWindow) private var open
    @EnvironmentObject private var owned: SteamOwnedStore
    @State private var picking = false
    @State private var over = false
    var body: some View {
        SheetTop(title: "Add a game")
        Button { picking = true } label: {
            VStack(spacing: 4) { Text(verbatim: "Drop it here, or choose a file").font(.system(size: 16, weight: .medium)); Text(verbatim: "An installer, a game’s .exe, or a Mac app").foregroundStyle(look.dim) }
                .frame(maxWidth: .infinity).padding(.vertical, 30).background(over ? look.ink.opacity(0.06) : .clear, in: .rect(cornerRadius: Corner.control)).overlay { RoundedRectangle(cornerRadius: Corner.control).stroke(over ? look.ink : look.dim.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }.contentShape(.rect)
        }.buttonStyle(Press())
            .dropDestination(for: URL.self) { u, _ in guard let u = u.first else { return false }; app.add(u); return true } isTargeted: { over = $0 }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.item, .applicationBundle]) { if let u = try? $0.get() { app.add(u) } }
        if app.settings.steamOwnedEnabled, owned.lastFetched != nil { Pick("From Steam", "Games you own are already in your list. Pick one there and press Install.") { app.sheet = nil; app.s.page = .covers; app.s.filter = "All" } }
        else { Pick("From Steam", "Show the games you own, ready to install.") { app.sheet = .steamAccount } }
        Pick("From Epic or GOG", "Bring over games you installed with Heroic, another game app.") { app.sheet = .heroic }
        Pick("From Steam for Mac", "Games you already have there open from here too.") { app.sheet = .macSteam }
        if app.s.level != .new { Pick("New bottle", "A fresh Windows, with Steam or another store in it.") { app.sheet = .newBottle } }
        Pick("From a friend", "Import a bottle someone shared, in classic Fable.") { app.sheet = nil; open(id: "classic") }
        SheetEnd { }
    }
}
struct ConfirmAdd: View {
    @Environment(AppModel.self) private var app
    let file: URL
    static let kinds = ["An installer", "The game itself"]
    @State private var kind: String
    @State private var bottle: UUID?
    init(file: URL) { self.file = file; _kind = State(initialValue: Self.kind(of: file)) }
    static func kind(of file: URL) -> String {
        let name = file.lastPathComponent.lowercased()
        return file.pathExtension.lowercased() != "exe" || name.contains("setup") || name.contains("install") ? kinds[0] : kinds[1]
    }
    var body: some View {
        let ready = app.bottles.filter { $0.status == .ready }, chosen = ready.first { $0.id == bottle } ?? ready.first
        SheetTop(title: "Add this file?", detail: file.lastPathComponent)
        if file.pathExtension.lowercased() == "exe" { Row("It is") { Choice(title: "It is", options: Self.kinds, value: $kind) } }
        if ready.count > 1, let chosen { Row("Goes in") { Choice(title: "Goes in", options: ready.map(\.name), value: Binding { chosen.name } set: { v in bottle = ready.first { $0.name == v }?.id }) } }
        if ready.isEmpty { Text(verbatim: "It needs a bottle to go in: a small Windows of its own. Make one first."); SheetEnd(yes: "New bottle…", closes: false) { app.sheet = .newBottle } }
        else { SheetEnd(yes: "Continue", closes: false) { if let chosen { app.add(file, isInstaller: kind == Self.kinds[0], to: chosen.id) } } }
    }
}
private struct Rename: View {
    @Environment(AppModel.self) private var app
    let bottle: Bottle
    @State private var name = ""
    var body: some View {
        SheetTop(title: "Rename this bottle"); Field(title: "Name", text: $name).onAppear { name = bottle.name }
        SheetEnd(yes: "Rename", ok: !name.trimmingCharacters(in: .whitespaces).isEmpty) { do { try app.kit.bottles.renameBottle(bottle.id, to: name) } catch { app.problem(error) } }
    }
}
private struct Options: View {
    @Environment(AppModel.self) private var app
    let item: Item, game: Game
    @State private var o = ""
    @State private var e = ""
    var body: some View {
        SheetTop(title: "Launch options", detail: item.name)
        Field(title: "Options", hint: "-windowed -skipintro", text: $o)
            .onAppear { o = game.arguments; e = game.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n") }
        More("Environment", note: game.environment.isEmpty ? nil : "\(game.environment.count) set") {
            TextEditor(text: $e).font(.system(size: 13, design: .monospaced)).frame(height: 90)
            Text(verbatim: "One NAME=value on each line.").font(.system(size: 13)).opacity(0.7)
        }
        SheetEnd(yes: "Save") { app.edit(item) { $0.arguments = o; $0.environment = ArgumentTokenizer.environment(fromLines: e) }; app.say("Saved. Used from the next start.") }
    }
}
/// The two pictures of a game, each where you can drop or choose another.
private struct Pictures: View {
    @Environment(AppModel.self) private var app
    let game: Item
    var body: some View {
        SheetTop(title: "Pictures", detail: game.name)
        HStack(alignment: .top, spacing: 20) { ForEach(Picture.allCases, id: \.self) { One(game: game, kind: $0) } }
        SheetEnd { }
    }
    private struct One: View {
        @Environment(AppModel.self) private var app
        @Environment(\.look) private var look
        @EnvironmentObject private var art: ArtworkStore
        let game: Item, kind: Picture
        @State private var over = false
        @State private var busy = false
        private var image: NSImage? { kind == .wide ? app.banners.image(game) : art.image(named: game.name) }
        private func work(_ f: @escaping @MainActor () async -> Void) { busy = true; Task { await f(); busy = false } }
        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: kind.rawValue).fontWeight(.medium)
                look.list.blend(look.ink, by: 0.08).frame(width: kind == .wide ? 344 : 120, height: 180)
                    .overlay { if let image { Image(nsImage: image).resizable().scaledToFill() } else { Text(verbatim: "Drop a picture here").font(.system(size: 13)).foregroundStyle(look.dim).multilineTextAlignment(.center).padding(10) } }
                    .clipShape(.rect(cornerRadius: Corner.picture))
                    .overlay { RoundedRectangle(cornerRadius: Corner.picture).stroke(over ? look.go : look.rule, lineWidth: over ? 2 : 1) }
                    .contentShape(.rect)
                    .dropDestination(for: URL.self) { u, _ in guard let u = u.first else { return false }; work { await app.setPicture(kind, of: game, from: u) }; return true } isTargeted: { over = $0 }
                    .accessibilityElement().accessibilityLabel(Text(verbatim: "\(kind.rawValue): \(image == nil ? "no picture" : "has a picture")"))
                Link_("Choose…") { if let u = FilePicker.chooseImage() { work { await app.setPicture(kind, of: game, from: u) } } }.accessibilityLabel(Text(verbatim: "Choose a picture: \(kind.rawValue)"))
                if !game.isStore { Link_(kind == .wide ? "Use Steam’s" : "Look it up again") { work { await app.lookUpPicture(kind, of: game) } } }
            }.disabled(busy).task(id: app.online) { if kind == .wide { await app.banners.load(game, online: app.online) } else { await app.loadCover(game) } }
        }
    }
}
private struct Checks: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @EnvironmentObject private var launcher: GameLauncher
    let game: Item
    @State private var d: Diagnosis?
    var body: some View {
        SheetTop(title: game.crash != nil ? "What happened" : "Is something wrong?", detail: game.name)
        if let d {
            ForEach(d.checks) { c in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: c.ok ? "checkmark" : "xmark").font(.system(size: 11, weight: .bold)).frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) { Text(verbatim: c.title).fontWeight(.medium); Text(verbatim: c.detail).font(.system(size: 13.5)).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true) }
                }.foregroundStyle(c.ok ? look.ink : look.bad).padding(.vertical, 5).accessibilityElement(children: .combine)
            }
            Text(verbatim: d.answer).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.top, 14)
            HStack(spacing: 22) {
                if let fix = d.fix { GoButton(title: "Use \(fix.shortName) and play", wide: false) { app.sheet = nil; app.setGraphics(game, fix) { app.play(game.id) } } }
                else if game.crash != nil { GoButton(title: "Try again", wide: false) { app.sheet = nil; app.play(game.id) } }
                Link_("Tell us…") { app.sheet = .feedback }
                if app.lastRun(game) != nil { Link_("Save a report…") { app.sheet = .report(game.id) } }
            }.padding(.top, 14)
        } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 120) }
        SheetEnd { }.task { d = await app.diagnose(game) }
    }
}

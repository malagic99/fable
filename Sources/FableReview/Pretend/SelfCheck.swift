import SwiftUI

/// `Fable Review --check [folder]`: walks the main paths at high speed and draws
/// each screen to a picture, without showing a window or saving any state.
@MainActor enum SelfCheck {
    static var failed = 0
    static func expect(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failed += 1 } }
    static func until(_ s: Double = 6, _ ok: () -> Bool) async -> Bool { for _ in 0..<Int(s * 50) { if ok() { return true }; try? await Task.sleep(for: .milliseconds(20)) }; return ok() }
    static func run(shots: String?) async {
        // Far off any screen, and never in front.
        let hide = { for w in NSApp.windows where w.frame.origin.x > -8000 { w.setFrameOrigin(.init(x: -9000, y: -9000)) } }
        hide()
        func shown(_ id: String) -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix(id) == true } }
        func key(_ c: String, _ code: UInt16) async { if let w = shown("main"), let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false); try? await Task.sleep(for: .milliseconds(120)) } }
        let kit = ReviewKit.shared, app = kit.app, e = kit.engine
        e.speed = 60
        // New person
        app.s = Saved()
        expect(!app.s.setUp && app.games.isEmpty, "a new person starts with setup and no games")
        var n = 0; for await x in e.setUp(steps: 6, download: 3) { if case .finished = x { n += 1 } }
        expect(n == 6, "setup finishes its six steps")
        e.nextSetup = .offline; var why = ""; for await x in e.setUp(steps: 6, download: 3) { if case .failed(_, let w) = x { why = w } }
        expect(why.contains("internet"), "setup reports a lost connection"); e.nextSetup = .fine
        app.s.setUp = true; app.s.bottles = [Bottle(name: "Steam Ready")]
        kit.session.start(); kit.signIn()
        expect(app.games.count == SampleLibrary.all.count && Set(app.games.map(\.id)).count == app.games.count, "signing in brings \(app.games.count) games, none twice")
        app.query = "p2"; expect(app.listed.first?.name == "Portal 2", "“p2” finds Portal 2")
        app.query = "wtcher"; expect(app.listed.isEmpty, "nonsense finds nothing"); app.query = ""
        try? await Task.sleep(for: .milliseconds(300))
        app.steamWindow = false; for (c, k) in [("h", UInt16(4)), ("a", 0), ("d", 2)] { await key(c, k) }
        expect(app.query == "had" && app.selected?.name == "Hades", "typing anywhere searches (“\(app.query)”)")
        await key("\u{1b}", 53); expect(app.query.isEmpty, "Escape clears the search")
        let was = app.selected?.id; await key("", 125); expect(app.selected?.id != was, "the down arrow moves in the list")
        // Install
        e.nextInstall = .offline; app.install(620); _ = await until { app.installs[620]?.problem != nil }
        expect(app.installs[620]?.problem != nil, "a failed install says why"); e.nextInstall = .fine
        app.install(620); _ = await until { app.game(620)!.installed }
        expect(app.game(620)!.installed && app.installs.isEmpty, "trying again installs it")
        app.install(400); app.cancelInstall(400); try? await Task.sleep(for: .milliseconds(900)); expect(!app.game(400)!.installed && app.installs.isEmpty, "a cancelled install stays cancelled")
        // Play
        app.s.signedIn = false; app.play(620); _ = await until { app.launch?.needsSignIn == true }
        expect(app.steamWindow && app.launch?.state == .starting, "Steam asks for a sign-in and the launch waits")
        hide(); expect(await until(3) { shown("steam") != nil }, "Steam’s stand-in window opens"); hide()
        kit.signIn(); _ = await until { app.launch?.state == .open }; expect(app.launch?.state == .open && app.game(620)?.section == "Played", "the game opens after signing in")
        hide(); expect(await until(3) { shown("game") != nil && shown("steam") == nil }, "the game’s window opens and Steam’s closes"); hide()
        app.play(400); expect(app.launch?.game == 620, "a second game doesn’t start over the first"); app.quitGame()
        if case .quit = app.launch?.state { expect(true, "quitting is recorded") } else { expect(false, "quitting is recorded") }
        expect(await until(3) { shown("game") == nil }, "quitting closes the game’s window")
        e.speed = 1; app.play(620); app.cancelLaunch(); expect(app.launch?.state == .starting, "a double-click on Play doesn’t cancel"); try? await Task.sleep(for: .milliseconds(700)); app.cancelLaunch(); expect(app.launch?.state == .cancelled, "Cancel works after that")
        e.speed = 60; e.nextLaunch = .crash; app.play(620); _ = await until { app.launch?.state == .crashed }; expect(app.game(620)!.crashed && e.checks(for: app.game(620)!).contains { !$0.ok }, "a crash is shown and explained"); e.nextLaunch = .fine
        app.addFile(name: "The Lost Lighthouse"); app.addFile(name: "Another"); _ = await until { app.games.filter { $0.id < 0 && $0.installed }.count == 2 }
        expect(app.games.filter { $0.id < 0 && $0.installed }.count == 2, "two games added from files get their own entries")
        app.uninstall(620); expect(app.game(620)?.installed == false, "uninstalling puts it back in the owned list")
        expect(kit.session.entries.count > 10 && !kit.session.report.contains("wtcher"), "the session is noted, without what was typed")
        let d = try? JSONEncoder().encode(app.s); expect(d.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }?.games == app.games, "state survives saving")
        if let shots { await draw(to: URL(filePath: shots)) }
        print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
    }
    static func draw(to dir: URL) async {
        let kit = ReviewKit.shared, app = kit.app
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        await withTaskGroup(of: Void.self) { g in for x in SampleLibrary.all { g.addTask { await ArtStore.shared.load(x.id, .cover) } }; for id in [620, 1091500, 292030] { g.addTask { await ArtStore.shared.load(id, .hero) } } }
        func shot(_ name: String, _ w: CGFloat, _ h: CGFloat, wait: Double = 0.5, _ v: some View) async {
            let win = NSWindow(contentRect: .init(x: -9000, y: -9000, width: w, height: h), styleMask: .borderless, backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: v.environment(app)); host.frame = .init(x: 0, y: 0, width: w, height: h); win.contentView = host; win.orderBack(nil)
            try? await Task.sleep(for: .seconds(wait)); host.layoutSubtreeIfNeeded()
            if let r = host.bitmapImageRepForCachingDisplay(in: host.bounds) { host.cacheDisplay(in: host.bounds, to: r); try? r.representation(using: .jpeg, properties: [.compressionFactor: 0.8])?.write(to: dir.appending(path: name + ".jpg")) }
            win.close()
        }
        let root = RootView(footnote: "Review copy")
        kit.engine.speed = 1; app.launch = nil; app.toast = nil; app.steamWindow = false
        app.s = Saved(); await shot("1-setup", 1240, 820, root)
        app.s = SampleLibrary.lived(); await shot("2-game-dark", 1240, 820, root)
        app.s.look = .midnight; app.open(1245620); await shot("3-install-page", 1240, 820, root)
        app.s.look = .deep; app.play(1091500); await shot("4-launch-deep", 1240, 820, wait: 2.5, root); app.cancelLaunch(); app.launch = nil
        app.s.look = .dark; app.s.page = .covers; await shot("5-covers", 1240, 820, wait: 1, root)
        app.s.look = .light; app.s.page = .upkeep; await shot("6-upkeep-light", 1240, 820, root)
        app.s.look = .dark; app.s.page = .bottle("Steam Ready"); await shot("7-bottle", 1240, 820, root)
        for p in ["General", "Look", "Privacy"] { await shot("8-settings-\(p)", 860, 600, SettingsView(version: "Review", page: p)) }
        for (n, s) in [("add", Sheet.add), ("uninstall", .uninstall(620)), ("why", .why(620)), ("newbottle", .newBottle)] { await shot("9-\(n)", 540, 460, wait: 1, SheetView(sheet: s).environment(\.look, .dark)) }
        await shot("session", 560, 720, TestSessionView(session: kit.session))
    }
}

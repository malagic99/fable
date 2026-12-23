import SwiftUI
import Vision

/// `Fable Review --check [folder]`: walks the main paths at high speed and draws
/// each screen to a picture, without showing a window or saving any state.
@MainActor enum SelfCheck {
    static var failed = 0
    static func expect(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failed += 1 } }
    static func until(_ s: Double = 6, _ ok: () -> Bool) async -> Bool { for _ in 0..<Int(s * 50) { if ok() { return true }; try? await Task.sleep(for: .milliseconds(20)) }; return ok() }
    static func run(shots: String?) async {
        // No window is on screen, so macOS may put the app to sleep mid-check.
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Checking the screens")
        defer { ProcessInfo.processInfo.endActivity(awake) }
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
        app.s.selected = 1091500; app.s.setUp = true; app.s.bottles = [Bottle(name: "Steam Ready")]
        kit.session.start(); kit.signIn()
        expect(app.selected?.name == "Cyberpunk 2077", "the game picked before setup is the first one shown after it")
        expect(app.games.count == SampleLibrary.all.count && Set(app.games.map(\.id)).count == app.games.count, "signing in brings \(app.games.count) games, none twice")
        app.query = "p2"; expect(app.listed.first?.name == "Portal 2", "“p2” finds Portal 2")
        app.query = "wtcher"; expect(app.listed.isEmpty, "nonsense finds nothing")
        app.change(620) { $0.installed = true }; app.s.selected = 620; app.main(); expect(app.launch == nil, "Return with no match doesn’t start the last game"); app.change(620) { $0.installed = false }; app.query = ""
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
        e.speed = 60; e.nextLaunch = .crash; app.play(620); _ = await until { app.launch?.state == .crashed }; expect(app.game(620)!.crashed && e.diagnose(app.game(620)!).fix != nil, "a crash Fable knows gets a suggestion")
        e.nextLaunch = .mystery; app.play(620); _ = await until { app.launch?.state == .crashed }; expect(app.game(620)!.crashed && e.diagnose(app.game(620)!).fix == nil, "a crash Fable doesn’t know gets no made-up fix"); e.nextLaunch = .fine
        app.play(620); _ = await until { app.launch?.state == .open }; app.quitGame(); app.answer(620, "Properly"); expect(!app.game(620)!.crashed && app.game(620)!.played == "Properly", "the player’s answer is kept")
        app.addFile(name: "The Lost Lighthouse"); app.addFile(name: "Another"); _ = await until { app.games.filter { $0.id < 0 && $0.installed }.count == 2 }
        expect(app.games.filter { $0.id < 0 && $0.installed }.count == 2, "two games added from files get their own entries")
        app.uninstall(620); expect(app.game(620)?.installed == false, "uninstalling puts it back in the owned list")
        expect(kit.session.entries.count > 10 && !kit.session.report.contains("wtcher"), "the session is noted, without what was typed")
        let d = try? JSONEncoder().encode(app.s); expect(d.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }?.games == app.games, "state survives saving")
        for x in [12.0, 100, 188] { expect(await menuOpens(at: x), "a dropdown opens when clicked \(Int(x)) points in") }
        await newcomer(to: shots.map { URL(filePath: $0) })
        if let shots { await draw(to: URL(filePath: shots)) }
        expect(!NSApp.isActive, "the check never takes the keyboard from the person at the Mac")
        print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
    }
    /// Clicks a dropdown for real, off-screen, and closes its menu at once.
    static func menuOpens(at x: CGFloat) async -> Bool {
        let size = NSSize(width: 200, height: 30)
        let w = NSWindow(contentRect: .init(origin: .init(x: -9000, y: -9000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: Choice(title: "Test", options: ["A wide enough value to click", "B"], value: .constant("A wide enough value to click")).font(.system(size: 14)).frame(width: 200, height: 30))
        w.orderBack(nil); try? await Task.sleep(for: .milliseconds(200))
        nonisolated(unsafe) var opened = false
        let seen = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
            opened = true
            nonisolated(unsafe) let m = n.object as? NSMenu
            // Once it's really up: cancelling as it opens leaves it half open.
            let t = Timer(timeInterval: 0.1, repeats: false) { _ in MainActor.assumeIsolated { m?.cancelTrackingWithoutAnimation() } }
            RunLoop.main.add(t, forMode: .eventTracking)
        }
        defer { NotificationCenter.default.removeObserver(seen); w.close() }
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: t, location: .init(x: x, y: 15), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
        }
        let ok = await until(1.5) { opened }
        try? await Task.sleep(for: .milliseconds(400))
        return ok
    }
    /// Draws a view off-screen.
    static func picture(_ name: String, _ w: CGFloat, _ h: CGFloat, wait: Double = 0.5, to dir: URL?, _ v: some View) async -> CGImage? {
        let win = NSWindow(contentRect: .init(x: -9000, y: -9000, width: w, height: h), styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        defer { win.close() }
        let host = NSHostingView(rootView: v.environment(ReviewKit.shared.app)); host.frame = .init(x: 0, y: 0, width: w, height: h); win.contentView = host; win.orderBack(nil)
        try? await Task.sleep(for: .seconds(wait)); host.layoutSubtreeIfNeeded()
        guard let r = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: r)
        if let dir { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); try? r.representation(using: .jpeg, properties: [.compressionFactor: 0.8])?.write(to: dir.appending(path: name + ".jpg")) }
        return r.cgImage
    }
    /// Reads the screens someone new goes through, and fails on any word they'd
    /// have to look up. Those belong behind a closed line.
    static func newcomer(to dir: URL?) async {
        let jargon = /\b(wine|bottles?|engines?|proton\w*|rosetta|d3dmetal|dxmt|dxvk|directx|metalfx|shaders?|registry|heroic|prefix|environment|anti-cheat)\b/.ignoresCase()
        let kit = ReviewKit.shared, app = kit.app, root = RootView(footnote: "Review copy", setupNote: ReviewKit.setupNote)
        kit.engine.speed = 1; app.launch = nil; app.toast = nil; app.steamWindow = false; app.sheet = nil
        func read(_ name: String, has: String, tall h: CGFloat = 1000, wait: Double = 0.4, _ v: some View) async {
            let i = await picture("n-" + name, name.hasPrefix("sheet") ? 540 : 1240, h, wait: wait, to: dir, v)
            var text = "", trouble = i == nil ? "no picture" : ""
            // macOS's text reader sometimes fails on a good picture. The same
            // picture is read again, never a new one, so a wrong screen still fails.
            for _ in 0..<3 where i != nil && text.isEmpty {
                let r = VNRecognizeTextRequest(); r.usesLanguageCorrection = false
                do { try VNImageRequestHandler(cgImage: i!).perform([r]) } catch { trouble = "\(error)"; print("note  the text reader failed on \(name): \(trouble)"); try? await Task.sleep(for: .milliseconds(300)) }
                text = (r.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            }
            let bad = text.matches(of: jargon).map { String($0.0) }
            expect(text.localizedCaseInsensitiveContains(has) && bad.isEmpty, "\(name) uses plain words" + (bad.isEmpty ? "" : ": \(Set(bad).sorted())") + (text.localizedCaseInsensitiveContains(has) ? "" : " (no “\(has)” in: \(text.prefix(300)) \(trouble))"))
        }
        func setup(_ step: Int) -> some View { FirstSetup(step: step).font(.system(size: 15)).foregroundStyle(Look.dark.ink).background(Look.dark.page).environment(\.colorScheme, .dark) }
        app.s = Saved(); app.s.look = .dark
        await read("setup-1", has: "Windows games", root); await read("setup-1-note", has: "made up here", root)
        ArtStore.shared.empty = true; await read("setup-1-offline", has: "Red Dead", root); ArtStore.shared.empty = false
        await read("setup-2", has: "ready", wait: 3, setup(1)); await read("setup-3", has: "Pick a look", setup(2))
        app.s.setUp = true; app.s.bottles = [Bottle(name: "Steam Ready", undo: "16 December")]; await read("empty", has: "No games yet", root)
        kit.signIn(); app.toast = nil
        for (n, id) in [("likely", 1174180), ("mac", 413150), ("might", 1245620), ("unknown", 440), ("wont-run", 1172470)] { app.open(id); await read(n, has: "played", wait: 0.3, root) }
        app.change(620) { $0.installed = true; $0.lastPlayed = Date(); $0.minutes = 90 }; app.open(620); await read("game", has: "Change how it plays", root)
        app.launch = Launch(game: 620, times: [4, 3, 3], state: .quit(minutes: 24)); await read("after", has: "play properly", root); app.launch = nil
        app.change(620) { $0.crashed = true }; await read("crash", has: "See what happened", root); await read("sheet-unknown", has: "doesn", tall: 540, wait: 2.6, SheetView(sheet: .why(620)).environment(\.look, .dark))
        app.change(620) { $0.clue = "It couldn’t start its graphics." }; await read("sheet-report", has: "sends nothing", tall: 560, SheetView(sheet: .report(620)).environment(\.look, .dark))
        app.go(.covers); await read("covers", has: "On this Mac", root); app.go(.upkeep); await read("upkeep", has: "stuck", root)
        for (n, s, t) in [("why", Sheet.why(620), "Try that"), ("uninstall", .uninstall(620), "Keep it"), ("stop", .forceStop("Steam Ready"), "Keep it"), ("back", .goBack("Steam Ready"), "Keep it"), ("confirm", .confirmAdd("setup_game.exe"), "Install")] { await read("sheet-" + n, has: t, tall: 500, wait: n == "why" ? 2.6 : 0.3, SheetView(sheet: s).environment(\.look, .dark)) }
        if let dir {
            app.change(620) { $0.crashed = false; $0.clue = nil; $0.played = "Properly"; $0.cap = "No limit" }; app.open(620)
            _ = await picture("x-game-opened", 1240, 1250, to: dir, root.environment(\.opened, true)); app.go(.upkeep)
            _ = await picture("x-upkeep-opened", 1240, 820, to: dir, root.environment(\.opened, true))
            _ = await picture("x-technical", 860, 600, to: dir, SettingsView(version: "Review", page: "Technical"))
        }
    }
    static func draw(to dir: URL) async {
        let kit = ReviewKit.shared, app = kit.app
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        await withTaskGroup(of: Void.self) { g in for x in SampleLibrary.all { g.addTask { await ArtStore.shared.load(x.id, .cover) } }; for id in [620, 1091500, 292030] { g.addTask { await ArtStore.shared.load(id, .hero) } } }
        func shot(_ name: String, _ w: CGFloat, _ h: CGFloat, wait: Double = 0.5, _ v: some View) async { _ = await picture(name, w, h, wait: wait, to: dir, v) }
        let root = RootView(footnote: "Review copy", setupNote: ReviewKit.setupNote)
        kit.engine.speed = 1; app.launch = nil; app.toast = nil; app.steamWindow = false
        app.s = Saved(); await shot("1-setup", 1240, 820, wait: 1, root)
        for (n, w, h, l) in [("small", 900.0, 600.0, Look.deep), ("wide", 1728, 1080, .deep), ("light", 1240, 820, .light)] { app.s.look = l; await shot("1-setup-\(n)", w, h, wait: 1, root) }
        app.s.look = .deep; app.s.selected = 1245620; await shot("1-setup-picked", 1240, 820, root); await shot("1-setup-picked-small", 900, 600, root)
        func at(_ step: Int, _ w: CGFloat, _ h: CGFloat, typed: String = "") async { await shot("1-setup-step\(step)-\(Int(w))\(typed)", w, h, wait: 2.5, FirstSetup(footnote: ReviewKit.setupNote, step: step, query: typed).font(.system(size: 15)).foregroundStyle(Look.deep.ink).background(Look.deep.page).environment(\.look, .deep).environment(\.colorScheme, .dark)) }
        for i in [1, 2] { await at(i, 1240, 820); await at(i, 900, 600) }
        for t in ["doom", "apex", "zelda"] { await at(0, 1240, 820, typed: t) }
        app.s = SampleLibrary.lived(); await shot("2-game-dark", 1240, 820, root)
        app.s.look = .midnight; app.open(1245620); await shot("3-install-page", 1240, 820, root)
        app.s.look = .deep; app.play(1091500); await shot("4-launch-deep", 1240, 820, wait: 2.5, root); app.cancelLaunch(); app.launch = nil
        app.s.look = .dark; app.s.page = .covers; await shot("5-covers", 1240, 820, wait: 1, root)
        app.s.look = .light; app.s.page = .upkeep; await shot("6-upkeep-light", 1240, 820, root)
        app.s.look = .dark; app.s.page = .bottle("Steam Ready"); await shot("7-bottle", 1240, 820, root)
        for p in ["General", "Look", "Privacy"] { await shot("8-settings-\(p)", 860, 600, SettingsView(version: "Review", page: p)) }
        for (n, s) in [("add", Sheet.add), ("uninstall", .uninstall(620)), ("why", .why(620)), ("newbottle", .newBottle)] { await shot("9-\(n)", 540, 460, wait: 1, SheetView(sheet: s).environment(\.look, .dark)) }
        for id in [1174180, 413150, 1172470] { await ArtStore.shared.load(id, .hero) }
        app.s = SampleLibrary.lived(); app.open(1174180); app.install(1174180); await shot("a-installing", 1240, 820, wait: 3, root); app.cancelInstall(1174180)
        app.launch = Launch(game: 1091500, times: [4, 3], state: .crashed); app.change(1091500) { $0.crashed = true }; app.open(1091500); await shot("b-crash", 1240, 820, root)
        app.launch = Launch(game: 292030, times: [4, 3, 3], state: .open); app.s.look = .light; app.open(292030); await shot("c-running", 1240, 820, root); app.launch = nil
        app.open(1172470); await shot("d-wontrun", 1240, 820, root); app.s.look = .dark
        app.query = "zelda"; await shot("e-nomatch", 1240, 820, root); app.query = ""
        app.say("Red Dead Redemption 2 is ready to play."); app.open(620); await shot("f-message-small", 900, 600, root); app.toast = nil
        var fresh = Saved(); fresh.setUp = true; fresh.bottles = [Bottle(name: "Steam Ready")]; app.s = fresh; await shot("g-empty", 1240, 820, root)
        app.s = SampleLibrary.lived(); app.open(1091500); await shot("h-wide", 1728, 1080, root)
        await shot("i-steam", 460, 230, PretendSteam().background(Color(white: 0.16)).environment(\.colorScheme, .dark))
        await shot("session", 560, 720, TestSessionView(session: kit.session))
    }
}

import SwiftUI

@main struct ReviewApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @State private var kit = ReviewKit.shared
    var body: some Scene {
        Window("Fable", id: "main") {
            RootView(footnote: "Review copy", setupNote: ReviewKit.setupNote).modifier(Windows()).environment(kit.app)
        }
        .windowStyle(.hiddenTitleBar).defaultSize(width: 1240, height: 820).windowResizability(.contentMinSize)
        .commands { ReviewCommands(kit: kit) }
        Window("Steam (pretend)", id: "steam") { PretendSteam().environment(kit.app) }.windowResizability(.contentSize).defaultPosition(.center).commandsRemoved()
        Window("Pretend game", id: "game") { PretendGame().environment(kit.app) }.defaultSize(width: 960, height: 600).commandsRemoved()
        Window("Test session", id: "session") { TestSessionView(session: kit.session) }.defaultPosition(.topTrailing).commandsRemoved()
        Settings { SettingsView(version: "Fable review copy \(ReviewKit.version).").environment(kit.app) }.windowStyle(.hiddenTitleBar)
    }
}
@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ n: Notification) { NSWindow.allowsAutomaticWindowTabbing = false }
    func applicationDidFinishLaunching(_ n: Notification) { ReviewKit.shared.listenForKeys(); let checking = CommandLine.arguments.contains("--check"); NSApp.setActivationPolicy(checking ? .accessory : .regular); if let i = CommandLine.arguments.firstIndex(of: "--check") { Task { await SelfCheck.run(shots: CommandLine.arguments.dropFirst(i + 1).first) } } else { NSApp.activate() } }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { !CommandLine.arguments.contains("--check") }
}
@MainActor @Observable final class ReviewKit {
    static let shared = ReviewKit()
    static let setupNote = "Review copy. Whether a game runs is made up here."
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    let engine = PretendEngine(), session = TestSession()
    let app: AppModel
    @ObservationIgnored private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Fable Review/state.json")
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var monitor: Any?
    private init() {
        app = AppModel(engine: engine)
        let checking = CommandLine.arguments.contains("--check")
        if !checking, let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: d) { app.s = s }
        app.note = { [weak self] in self?.session.log($0) }
        ArtStore.shared.allowed = app.s.on["covers"] ?? true
        if !checking { app.store = { [weak self] s in self?.save(s) } }
    }
    private func save(_ s: Saved) {
        saving?.cancel()
        saving = Task { [file] in
            try? await Task.sleep(for: .milliseconds(400))
            if Task.isCancelled { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(s).write(to: file, options: .atomic)
        }
    }
    func reset(to s: Saved, _ what: String) {
        app.cancelLaunch(); app.quitGame(); for id in app.installs.keys { app.cancelInstall(id) }
        app.sheet = nil; app.query = ""; app.launch = nil; app.steamWindow = false
        let look = app.s.look; app.s = s; app.s.look = look
        ArtStore.shared.allowed = true
        session.log("Reset: \(what)")
    }
    func signIn() {
        app.s.signedIn = true; app.s.hasKey = true; app.steamWindow = false
        let have = Set(app.games.map(\.id)); app.s.games += SampleLibrary.all.filter { !have.contains($0.id) }
        app.note("Signed in to pretend Steam")
    }
    /// Typing goes to the search, arrows move in the list, Return plays.
    func listenForKeys() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] e in
            nonisolated(unsafe) let e = e
            return MainActor.assumeIsolated { self?.handle(e) ?? true } ? e : nil
        }
    }
    /// False when the event was used here.
    private func handle(_ e: NSEvent) -> Bool {
        // The check posts its own keys, stamped 0. Real ones aren't meant for it.
        if CommandLine.arguments.contains("--check"), e.type == .keyDown, e.timestamp != 0 { return false }
        guard let w = e.window, w.identifier?.rawValue.hasPrefix("main") == true, w.attachedSheet == nil, app.s.setUp else { return true }
        if e.type == .leftMouseDown {
            if e.clickCount == 2, Date().timeIntervalSince(app.coverClick) < 0.6, let g = app.selected, g.installed { app.coverClick = .distantPast; app.note("Double-clicked a cover"); app.play(g.id); return false }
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

/// Opens and closes the stand-in windows.
private struct Windows: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var open
    @Environment(\.dismissWindow) private var dismiss
    func body(content: Content) -> some View {
        content.onChange(of: app.steamWindow) { _, on in on ? open(id: "steam") : dismiss(id: "steam") }
            .onChange(of: app.launch?.state) { _, s in s == .open ? open(id: "game") : dismiss(id: "game") }
    }
}
private struct ReviewCommands: Commands {
    @Bindable var kit: ReviewKit
    @Environment(\.openWindow) private var open
    var body: some Commands {
        CommandGroup(replacing: .newItem) { Button("Add a Game…") { kit.app.show(.add) }.keyboardShortcut("n").disabled(!kit.app.s.setUp) }
        CommandMenu("Review") {
            Button("Test Session…") { open(id: "session") }.keyboardShortcut("t", modifiers: [.command, .shift])
            Divider()
            Button("Start Over as a New Person") { kit.reset(to: Saved(), "new person") }.keyboardShortcut("n", modifiers: [.command, .option])
            Button("Skip Ahead to a Full Library") { kit.reset(to: SampleLibrary.lived(), "full library") }.keyboardShortcut("l", modifiers: [.command, .option])
            Divider()
            Picker("First Setup", selection: Bindable(kit.engine).nextSetup) { ForEach(PretendEngine.NextInstall.allCases, id: \.self) { Text($0.rawValue) } }
            Picker("Installing", selection: Bindable(kit.engine).nextInstall) { ForEach(PretendEngine.NextInstall.allCases, id: \.self) { Text($0.rawValue) } }
            Picker("Playing", selection: Bindable(kit.engine).nextLaunch) { ForEach(PretendEngine.NextLaunch.allCases, id: \.self) { Text($0.rawValue) } }
            Picker("Speed", selection: Bindable(kit.engine).speed) { Text("Like the real thing").tag(1.0); Text("Quick").tag(5.0) }
            Button("Sign Out of Steam") { kit.app.s.signedIn = false; kit.app.say("Steam will ask for a sign-in at the next start.") }
        }
    }
}
/// Stands in for Steam's window. Has no fields, so nobody types a real password.
struct PretendSteam: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(app.s.signedIn ? "Signed in as TestPlayer" : "Steam would ask you to sign in here").font(.system(size: 22, weight: .medium))
            Text(app.s.signedIn ? "This stands in for Steam’s own window." : "This is a stand-in, so there’s no password to type. Continue as a made-up player with \(SampleLibrary.all.count) games.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer()
                if app.s.signedIn { Button("Close") { app.steamWindow = false }.keyboardShortcut(.defaultAction) }
                else { Button("Not now") { app.steamWindow = false }; Button("Sign in as TestPlayer") { ReviewKit.shared.signIn() }.keyboardShortcut(.defaultAction) }
            }.controlSize(.large).padding(.top, 10)
        }.padding(28).frame(width: 460).onDisappear { app.steamWindow = false }.preferredColorScheme(.dark)
    }
}
struct PretendGame: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        let g = app.launch.flatMap { app.game($0.game) }
        ZStack {
            Color.black
            if let g, let i = ArtStore.shared.image(g.id, .hero) { Image(nsImage: i).resizable().scaledToFill().opacity(0.45) }
            VStack(spacing: 12) {
                Text(g?.name ?? "No game").font(.system(size: 34, weight: .medium)).fontWidth(Font.Width(0.12))
                Text("The game would be running here.").foregroundStyle(.white.opacity(0.8))
                Button("Quit the game") { app.quitGame() }.controlSize(.large).padding(.top, 10)
            }.padding()
        }.foregroundStyle(.white).clipped().preferredColorScheme(.dark).frame(minWidth: 600, minHeight: 380).onDisappear { app.quitGame() }
    }
}

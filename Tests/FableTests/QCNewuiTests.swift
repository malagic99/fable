import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Fable

/// Defects found in the new interface by the quality check of 2026-12-23.
extension NewUITests {
    private var common: String { "Program Files (x86)/Steam/steamapps/common/" }
    /// A bottle whose Steam finished installing, and that Steam's own folder.
    private func steamBottle(_ f: Fixture, _ name: String, on backend: GraphicsBackend = .sikarugir) throws -> (bottle: Bottle, root: URL) {
        let b = try f.kit.bottles.createBottle(name: name), driveC = f.kit.bottles.driveCDirectory(for: b), root = SteamPaths.clientRoot(inDriveC: driveC)
        try FileManager.default.createDirectory(at: root.appending(path: "steamapps/common"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: "config"), withIntermediateDirectories: true)
        try Data().write(to: SteamPaths.uiMarker(inDriveC: driveC))
        try f.kit.bottles.setGraphics(backend: backend, for: b.id)
        try f.kit.bottles.setStatus(.ready, for: b.id)
        return (try #require(f.kit.bottles.bottle(with: b.id)), root)
    }
    private func record(_ id: Int, _ name: String, folder: String? = nil, flags: Int = 4, in library: URL) throws {
        let apps = library.appending(path: "steamapps")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        try "\"AppState\"\n{\n\"appid\" \"\(id)\"\n\"name\" \"\(name)\"\n\"StateFlags\" \"\(flags)\"\n\"installdir\" \"\(folder ?? name)\"\n\"BytesToDownload\" \"200\"\n\"BytesDownloaded\" \"50\"\n}\n"
            .write(to: apps.appending(path: "appmanifest_\(id).acf"), atomically: true, encoding: .utf8)
    }
    /// A data folder where one Steam account owns these games.
    private func owning(_ games: [(String, Int)], account: String = "76561190000000001") throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "NewUI-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "SteamOwned"), withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let list = SteamOwnedStore.AccountList(fetchedAt: .now, games: games.map { SteamOwnedGame(appID: $0.1, name: $0.0, playtimeMinutes: 0, lastPlayed: nil) })
        try encoder.encode(SteamOwnedStore.Snapshot(keySaved: true, lists: [account: list])).write(to: folder.appending(path: "SteamOwned/owned.json"))
        return folder
    }
    private func wait(_ done: () -> Bool) async throws { for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(50)) } }

    // MARK: Steam

    /// A7
    @Test func twoSteamAppsInOneFolderAreNotMistakenForEachOther() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let (b, root) = try steamBottle(f, "A")
        try record(70, "Half-Life", in: root); try record(50, "Opposing Force", folder: "Half-Life", in: root); try record(400, "Portal", in: root)
        for (name, exe) in [("Half-Life", "Half-Life/hl.exe"), ("My shooter", "Half-Life/other.exe"), ("Portal, my way", "Portal/portal.exe")] {
            try f.kit.bottles.addGame(Game(name: name, executablePath: common + exe), to: b.id)
        }
        let m = AppModel(kit: f.kit, defaults: f.defaults)
        f.kit.settings.settings.autoAddSteamGames = false
        await m.readSteam { [] }
        func number(_ n: String) -> Int?? { m.games.first { $0.name == n }.map(\.steamID) }
        #expect(number("Portal, my way") == .some(400))
        #expect(number("Half-Life") == .some(nil) && number("My shooter") == .some(nil))
        // Uninstalling looks closer: by name, then by the program Steam starts.
        func apps(_ name: String, _ exe: String, _ known: Int? = nil) -> Set<Int> { SteamRecords.apps(for: Game(name: name, executablePath: common + exe), known: known, steamRoot: root) }
        #expect(apps("Half-Life", "Half-Life/hl.exe") == [70])
        #expect(apps("My shooter", "Half-Life/other.exe") == [50, 70])
        try FileManager.default.createDirectory(at: root.appending(path: "appcache"), withIntermediateDirectories: true)
        try SteamLibrarySyncTests.appCache([
            (70, SteamLibrarySyncTests.app(name: "Half-Life", folder: "Half-Life", launch: "hl.exe")),
            (50, SteamLibrarySyncTests.app(name: "Opposing Force", folder: "Half-Life", launch: "other.exe")),
        ]).write(to: root.appending(path: "appcache/appinfo.vdf"))
        #expect(apps("My shooter", "Half-Life/other.exe") == [50])
        // Neither tells: nothing is sent to Steam, and the game stays.
        try f.kit.bottles.addGame(Game(name: "A mod", executablePath: common + "Half-Life/mod.exe"), to: b.id); m.rebuild()
        m.uninstall(try #require(m.games.first { $0.name == "A mod" }).id)
        try await wait { f.kit.toasts.current != nil }
        #expect(f.kit.toasts.current?.message.contains("shares its folder") == true)
        #expect(m.games.contains { $0.name == "A mod" })
    }

    /// A8
    @Test func installGoesToTheOwnersBottleEvenIfItsSteamWindowIsBlack() throws {
        let owner = "76561190000000001", f = try fixture(try owning([("Hades", 1145360)], account: owner)); defer { try? FileManager.default.removeItem(at: f.folder) }
        f.kit.settings.settings.steamOwnedEnabled = true
        func signIn(_ id: String, _ root: URL) throws { try "\"users\"\n{\n\"\(id)\"\n{\n\"AccountName\" \"a\"\n\"PersonaName\" \"A\"\n}\n}\n".write(to: root.appending(path: "config/loginusers.vdf"), atomically: true, encoding: .utf8) }
        try signIn("76561190000000002", steamBottle(f, "Other").root)
        try signIn(owner, steamBottle(f, "Owner, black", on: .sikarugir11).root)
        let m = AppModel(kit: f.kit, defaults: f.defaults), g = try #require(m.games.first { $0.steamID == 1145360 })
        #expect(m.steamBottles(for: g).map(\.name) == ["Owner, black", "Other"])
        // Among bottles that know the owner, one with a window to see.
        try signIn(owner, steamBottle(f, "Owner").root)
        #expect(m.steamBottles(for: g).map(\.name) == ["Owner", "Owner, black", "Other"])
    }

    /// A10
    @Test func aGameInAnotherSteamLibraryIsNotOneToInstallOrWaitFor() async throws {
        let f = try fixture(try owning([("Hades", 1145360), ("Portal", 400)])); defer { try? FileManager.default.removeItem(at: f.folder) }
        f.kit.settings.settings.steamOwnedEnabled = true
        let (b, root) = try steamBottle(f, "A"), drive = f.folder.appending(path: "Drive"), library = drive.appending(path: "SteamLibrary")
        let devices = f.kit.bottles.prefixDirectory(for: b).appending(path: "dosdevices")
        try FileManager.default.createDirectory(at: devices, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: devices.appending(path: "e:"), withDestinationURL: drive)
        try #""libraryfolders" { "0" { "path" "C:\\Program Files (x86)\\Steam" } "1" { "path" "E:\\SteamLibrary" } }"#
            .write(to: root.appending(path: "steamapps/libraryfolders.vdf"), atomically: true, encoding: .utf8)
        try record(1145360, "Hades", in: library); try record(400, "Portal", flags: 1026, in: library)
        let m = AppModel(kit: f.kit, defaults: f.defaults)
        m.s.wanted = [1145360, 400]
        await m.readSteam { ["/x/\(b.id.uuidString.lowercased())/steam.exe"] }
        let hades = try #require(m.games.first { $0.steamID == 1145360 })
        #expect(m.elsewhere == [1145360: b.id] && m.s.wanted == [400])
        #expect(!hades.installed && m.status(hades).0 == "Installed in Steam")
        // One still on its way there shows how far it is.
        #expect(m.installs == [400: SteamInstall(done: 50, total: 200, bottle: b.id, steamOpen: true)])
    }

    /// A11
    @Test func whatSteamHasNoRecordOfIsNotCalledUninstalled() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let (b, root) = try steamBottle(f, "A")
        var g = Game(name: "Portal", executablePath: common + "Portal/portal.exe"); g.storeAppID = 400
        try f.kit.bottles.addGame(g, to: b.id)
        #expect(SteamRecords.apps(for: g, known: 400, steamRoot: root).isEmpty)
        let m = AppModel(kit: f.kit, defaults: f.defaults)
        m.uninstall(m.games[0].id)
        try await wait { f.kit.toasts.current != nil }
        #expect(f.kit.toasts.current?.message.contains("has no record") == true)
        await m.readSteam { [] }; m.rebuild()
        #expect(m.games.map(\.name) == ["Portal"])
        try record(400, "Portal", in: root)
        #expect(SteamRecords.apps(for: g, known: 400, steamRoot: root) == [400])
    }

    /// A13
    @Test func aDownloadWithoutSteamOpenIsNotCalledInstalling() async throws {
        let f = try fixture(try owning([("Hades", 1145360)])); defer { try? FileManager.default.removeItem(at: f.folder) }
        f.kit.settings.settings.steamOwnedEnabled = true
        let (b, root) = try steamBottle(f, "A")
        try record(1145360, "Hades", flags: 1026, in: root)
        let m = AppModel(kit: f.kit, defaults: f.defaults), g = try #require(m.games.first { $0.steamID == 1145360 })
        await m.readSteam { [] }
        #expect(m.status(g).0 == "Download not finished" && m.installs[1145360]?.bottle == b.id)
        await m.readSteam { ["/x/\(b.id.uuidString.lowercased())/drive_c/steam.exe"] }
        #expect(m.status(g).0 == "Installing, 25%")
        // Steam that restarted itself doesn't say which bottle it's in.
        #expect(SteamInstall.isSteamOpen(in: b.id, commands: [#"c:\program files (x86)\steam\steam.exe -silent"#]))
        #expect(!SteamInstall.isSteamOpen(in: b.id, commands: ["/x/\(UUID().uuidString.lowercased())/steam.exe"]))
    }

    // MARK: Adding and pictures

    /// A15, B8
    @Test func aGamesOwnProgramIsNotTakenForAnInstaller() async throws {
        func kind(_ n: String) -> String { ConfirmAdd.kind(of: URL(filePath: "/tmp/\(n)")) }
        #expect(kind("Hades.exe") == "The game itself" && kind("witcher3.EXE") == "The game itself")
        #expect(kind("Setup_Hades.exe") == "An installer" && kind("hades-installer.exe") == "An installer" && kind("Hades.msi") == "An installer")
        // The sheet really starts with it.
        let mirror = Mirror(reflecting: ConfirmAdd(file: URL(filePath: "/tmp/Hades.exe")))
        let kindState = try #require(mirror.children.first { $0.label == "_kind" }?.value as? State<String>)
        #expect(kindState.wrappedValue == "The game itself")
    }

    /// Answers every request itself, so nothing goes online.
    private final class Answer: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var picture: Data?
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let d = Self.picture, let r = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil) else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed); client?.urlProtocol(self, didLoad: d); client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }
    /// A20
    @Test func yourPictureStaysWhenNoOtherIsFound() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder); Answer.picture = nil }
        let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [Answer.self]
        let banners = Banners(own: f.folder.appending(path: "Wide"), cache: f.folder.appending(path: "Cache"), session: URLSession(configuration: c))
        let g = Item(id: "x", name: "My Own Game", place: .steam, steamID: 5)
        let mine = try Data(contentsOf: picture(80, 20, in: f.folder))
        try banners.set(mine, for: g)
        #expect(try await banners.reset(g, online: true) == false)
        #expect(banners.isOwn(g) && banners.image(g) != nil)
        #expect(try Data(contentsOf: f.folder.appending(path: "Wide/my-own-game.jpg")) == mine)
        // And goes when there is one.
        Answer.picture = try Data(contentsOf: picture(40, 10, in: f.folder))
        #expect(try await banners.reset(g, online: true))
        #expect(!banners.isOwn(g) && banners.image(g)?.representations.first?.pixelsWide == 40)
    }

    // MARK: Bottles

    /// A16: engines and winetricks that are small scripts, so no Wine runs.
    @Test func choosingDXVKPutsItInTheBottleFirst() async throws {
        let part = VersionCatalog.Component(name: "x", version: "1", url: URL(filePath: "/nowhere"), sha256: "")
        let f = try fixture(catalog: VersionCatalog(components: ["wine": part, "winetricks": part])); defer { try? FileManager.default.removeItem(at: f.folder) }
        func script(_ path: String, _ text: String) throws {
            let u = f.folder.appending(path: "Components/\(path)")
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "#!/bin/sh\n\(text)\n".write(to: u, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
        }
        for tool in ["wine", "wineserver"] { try script("wine/1/bin/\(tool)", "exit 0") }
        try script("winetricks/1/winetricks", "exit 1\nw_metadata dxvk dlls \\\n    title=\"DXVK\"")
        let b = try f.kit.bottles.createBottle(name: "A")
        try f.kit.bottles.setGraphics(backend: .off, for: b.id); try f.kit.bottles.setStatus(.ready, for: b.id)
        try FileManager.default.createDirectory(at: f.kit.bottles.driveCDirectory(for: b), withIntermediateDirectories: true)
        try f.kit.bottles.addGame(Game(name: "Portal", executablePath: "Games/portal.exe"), to: b.id)
        let m = AppModel(kit: f.kit, defaults: f.defaults), g = m.games[0]
        func now() -> Bottle { f.kit.bottles.bottle(with: b.id)! }
        var played = 0
        // It couldn't be installed: the choice isn't saved, nothing starts.
        m.setGraphics(g, .dxvk) { played += 1 }
        try await wait { f.kit.toasts.current?.style == .error }
        #expect(f.kit.toasts.current?.style == .error && now().games[0].graphicsBackend == nil && played == 0)
        #expect(f.kit.bottles.restorePoint(for: b.id) != nil)
        try script("winetricks/1/winetricks", "exit 0\nw_metadata dxvk dlls \\\n    title=\"DXVK\"")
        m.setGraphics(g, .dxvk) { played += 1 }
        try await wait { played == 1 }
        #expect(now().installedWinetricksVerbs.contains("dxvk") && now().games[0].graphicsBackend == .dxvk && played == 1)
    }

    /// A17, A25
    @Test func onlyAFinishedQuietBottleIsDuplicated() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let b = try f.kit.bottles.createBottle(name: "A"), m = AppModel(kit: f.kit, defaults: f.defaults)
        try f.kit.bottles.setStatus(.broken, for: b.id)
        m.duplicate(try #require(f.kit.bottles.bottle(with: b.id)))
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.kit.bottles.bottles.count == 1 && f.kit.toasts.current?.message.contains("isn’t finished") == true)
        try f.kit.bottles.setStatus(.ready, for: b.id)
        let ready = try #require(f.kit.bottles.bottle(with: b.id))
        // Something with the bottle's name on it, as Steam would have.
        let busy = Process(); busy.executableURL = URL(filePath: "/bin/sh"); busy.arguments = ["-c", "read x", b.id.uuidString]; busy.standardInput = Pipe()
        try busy.run(); defer { busy.terminate() }
        m.duplicate(ready)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.kit.bottles.bottles.count == 1 && f.kit.toasts.current?.message.hasPrefix("Close Steam") == true)
        busy.terminate(); busy.waitUntilExit()
        m.duplicate(ready)
        try await wait { f.kit.bottles.bottles.count == 2 }
        #expect(f.kit.bottles.bottles.map(\.name).sorted() == ["A", "A Copy"])
    }

    /// B14
    @Test func deletingABottleNeverCallsItEmpty() throws {
        var b = try fixture().kit.bottles.createBottle(name: "A")
        #expect(Words.delete(b)[0].hasPrefix("Everything installed in it goes too") && Words.delete(b)[0].contains("took off the list"))
        b.games = [Game(name: "Portal", executablePath: "x.exe")]
        #expect(Words.delete(b)[0].hasPrefix("Everything installed in it goes too") && Words.delete(b)[0].contains("includes Portal."))
    }

    // MARK: Words

    /// B15, B16, B20: a shared message must not name a button that isn't here.
    @Test func sharedMessagesNameWhatThisInterfaceHas() {
        let shared: [(String, String, String)] = [
            (GameLaunchError.rosettaMissing.localizedDescription, "Advanced", "Run it again"),
            (GameLaunchError.steamGameNeedsBottleRuntime(game: "Portal", backend: "Sikarugir 11").localizedDescription, "Bottle →", "“Portal” is set to Sikarugir 11"),
            (GameLaunchError.steamNeedsSignIn(bottle: "A (1)", windowIsBlack: true, bottleWindowIsBlack: true).localizedDescription, "Open Steam Window", "Steam in “A (1)” is signed out"),
            (L10n.string("toast.steam.hidden_prompt_cloud", "Portal"), "Open Steam Window", "“Portal”’s cloud saves"),
            (L10n.string("toast.steam.hidden_prompt", "Portal"), "Open Steam Window", "“Portal”"),
            (L10n.string("nudge.thermal"), "Rock Solid", "Frame rate"),
            (L10n.string("nudge.memory_pressure"), "Memory Diet", "Use less memory"),
            (L10n.string("toast.bottle.optional_setup_failed", "corefonts"), "bottle’s Winetricks button", "corefonts"),
        ]
        for (message, gone, here) in shared {
            #expect(message.contains(gone), "The shared text changed: \(message)")
            #expect(!Words.here(message).contains(gone) && Words.here(message).contains(here), "\(Words.here(message))")
        }
        for same in ["Opening Portal.", GameLaunchError.steamNeedsSignIn(bottle: "A", windowIsBlack: true, bottleWindowIsBlack: false).localizedDescription] { #expect(Words.here(same) == same) }
    }

    /// B18
    @Test func uninstallingPromisesOnlyWhatIsTrue() { #expect(!Words.uninstall.joined().contains("from the list")) }

    /// A22: "Go back" keeps the state it replaced. A change that needs that
    /// room asks first, and only a yes gives it up.
    @Test func whatGoBackKeptIsGivenUpOnlyWhenAgreed() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let id = try f.kit.bottles.createBottle(name: "A").id
        try f.kit.bottles.setStatus(.ready, for: id)
        try f.kit.bottles.setGraphics(backend: .sikarugir, for: id)
        let prefix = f.kit.bottles.prefixDirectory(for: try #require(f.kit.bottles.bottle(with: id)))
        try FileManager.default.createDirectory(at: prefix.appending(path: "drive_c"), withIntermediateDirectories: true)
        try f.kit.bottles.addGame(Game(name: "Old", executablePath: "Games/old.exe"), to: id)
        try f.kit.bottles.takeRestorePoint(id, reason: .backendSwitch(from: .sikarugir, to: .sikarugir11))
        try await f.kit.bottles.undoToRestorePoint(id)
        let m = AppModel(kit: f.kit, defaults: f.defaults), g = try #require(m.games.first { $0.name == "Old" })
        m.setGraphics(g, .sikarugir11)
        #expect(m.sheet == .replaceKept(id))
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.kit.bottles.restorePoint(for: id)?.reason == .undo)
        #expect(try #require(m.entry(g)).game.graphicsBackend == nil)
        m.goOn?()
        for _ in 0..<100 where m.entry(g)?.game.graphicsBackend == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(m.entry(g)?.game.graphicsBackend == .sikarugir11)
        #expect(f.kit.bottles.restorePoint(for: id)?.reason != .undo)
    }

    // MARK: Settings

    /// B15
    @Test func everythingElseShowsTheAdvancedSections() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let b = try f.kit.bottles.createBottle(name: "A"), m = AppModel(kit: f.kit, defaults: f.defaults)
        #expect(!f.kit.settings.settings.advancedMode)
        func height(_ everything: Bool) async throws -> CGFloat {
            let comps = f.extras.1, cat = f.extras.0.versionCatalog, sik11 = Sikarugir11Manager(componentManager: comps, catalog: cat)
            let (window, view) = show(BottleDetailView(bottleID: b.id, showsEverything: everything)
                .environmentObject(f.extras.0).environmentObject(comps).environmentObject(sik11).environmentObject(CrossOverManager())
                .environmentObject(GPTKManager(componentManager: comps, catalog: cat)).environmentObject(SikarugirManager(componentManager: comps, catalog: cat))
                .environmentObject(DXMTManager(componentManager: comps, catalog: cat, sikarugir11: sik11, wineManager: f.kit.wine)).environmentObject(f.kit.tricks)
                .environmentObject(UpdateManager(componentManager: comps, catalog: cat)), m, f, 760, 700); defer { window.close() }
            try await Task.sleep(for: .milliseconds(500)); view.layoutSubtreeIfNeeded()
            func scrolled(_ v: NSView) -> CGFloat { max((v as? NSScrollView)?.documentView?.frame.height ?? 0, v.subviews.map(scrolled).max() ?? 0) }
            return scrolled(view)
        }
        let less = try await height(false), more = try await height(true)
        #expect(more > less + 400, "\(less) and \(more)")
    }

    /// B17
    @Test func ownedGamesNeedAListBeforeTheyAreShown() async throws {
        func words(_ shown: Bool, _ key: Bool, _ list: Bool) -> String { NewSettingsView.ownedGames(3, shown: shown, key: key, list: list) }
        #expect(words(true, false, false).contains("needs your own Steam key") && words(false, false, false).contains("needs your own Steam key"))
        #expect(words(true, true, true) == "3 games. Your key stays in your Keychain.")
        #expect(!words(false, true, true).contains("needs your own") && !words(true, false, true).contains("Keychain"))
        // The switch waits for a list, and can always be turned off.
        for (list, on, usable) in [(false, false, false), (false, true, true), (true, false, true)] {
            let f = try fixture(list ? try owning([("Hades", 1145360)]) : nil); defer { try? FileManager.default.removeItem(at: f.folder) }
            f.kit.settings.settings.steamOwnedEnabled = on
            f.kit.settings.settings.onlineArtwork = false; f.kit.settings.settings.autoAddSteamGames = false
            let m = AppModel(kit: f.kit, defaults: f.defaults)
            let (window, view) = show(NewSettingsView.Pages(page: "Library"), m, f, 860, 600); defer { window.close() }
            func switches(_ v: NSView) -> [NSSwitch] { (v as? NSSwitch).map { [$0] } ?? v.subviews.flatMap(switches) }
            try await wait { switches(view).count == 2 }
            #expect(switches(view).filter { !$0.isEnabled }.count == (usable ? 0 : 1), "list \(list), on \(on)")
        }
    }

    /// B19
    @Test func privacyNamesEveryServiceInUse() {
        var s = AppSettings()
        #expect(NewSettingsView.services(s).map(\.title) == ["Steam"])
        #expect(NewSettingsView.services(s)[0].detail.contains("new or different Steam account signs in"))
        s.onlineCompatibilityLookups = true; s.steamGridDBKey = "k"
        #expect(NewSettingsView.services(s).map(\.title) == ["Steam", "SteamGridDB", "ProtonDB"])
        s.onlineArtwork = false
        #expect(NewSettingsView.services(s).map(\.title) == ["Steam", "ProtonDB"])
    }

    /// B6
    @Test func aBetaIsNotOfferedTheRegularFable() {
        #expect(!AppUpdateChecker.covers("com.markoalagic.fable.beta"))
        #expect(AppUpdateChecker.covers("com.markoalagic.fable") && AppUpdateChecker.covers(nil))
    }

    // MARK: What came with 1.5.0

    /// Someone who reads "No games yet" installs them all again.
    @Test func gamesThatCantBeReadAreNotCalledMissing() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let m = AppModel(kit: f.kit, defaults: f.defaults), broken = f.kit.bottles.bottlesDirectory.appending(path: "a")
        #expect(m.unreadable.isEmpty)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data(#"{"name": "Mine", "id": 3}"#.utf8).write(to: broken.appending(path: "bottle.json"))
        f.kit.bottles.loadBottles()
        #expect(m.unreadable.map(\.name) == ["Mine"] && m.unreadable[0].folder.lastPathComponent == "a")
        #expect(!m.unreadable[0].why.isEmpty && !m.unreadable[0].why.hasPrefix("bottle."))
    }

    /// A no to "use another engine?" ends the start there, with no complaint
    /// about a game that closed again.
    @Test func decliningAnotherEngineEndsTheStart() async throws {
        let catalog = VersionCatalog(components: AppState().versionCatalog.components.mapValues { .init(name: $0.name, version: $0.version, url: $0.url, sha256: "") })
        let f = try fixture(catalog: catalog); defer { try? FileManager.default.removeItem(at: f.folder) }
        let bin = f.folder.appending(path: "Components/wine/2.0/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in ["wine", "wineserver"] {
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: bin.appending(path: name))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: name).path)
        }
        let id = try f.kit.bottles.createBottle(name: "A").id
        try f.kit.bottles.setStatus(.ready, for: id)
        try f.kit.bottles.setRuntime(BottleRuntime(pins: ["wine": "1.0"]), for: id)
        try f.kit.bottles.addGame(Game(name: "G", executablePath: "Games/g.exe"), to: id)
        var asked = 0
        f.kit.launcher.askAboutMissingEngine = { _ in asked += 1; return false }
        let m = AppModel(kit: f.kit, defaults: f.defaults), g = try #require(m.games.first)
        let found = await m.diagnose(g)
        #expect(found.checks.contains { !$0.ok && $0.detail.contains("isn’t on this Mac") })
        m.play(g.id)
        try await wait { m.launch?.live != true }
        #expect(asked == 1 && m.launch?.state == .cancelled && f.kit.toasts.current == nil)
    }

    /// Shown as what it is, and gone once the player picks something else.
    @Test func graphicsFromANewerFableAreShownAndCanBeReplaced() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let id = try f.kit.bottles.createBottle(name: "A").id
        try f.kit.bottles.setStatus(.ready, for: id)
        try f.kit.bottles.addGame(Game(name: "G", executablePath: "Games/g.exe"), to: id)
        let file = f.kit.bottles.directory(for: try #require(f.kit.bottles.bottle(with: id))).appending(path: "bottle.json")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var games = try #require(json["games"] as? [[String: Any]]); games[0]["graphicsBackend"] = "vulkan9"; json["games"] = games
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        f.kit.bottles.loadBottles()
        let m = AppModel(kit: f.kit, defaults: f.defaults), g = try #require(m.games.first), e = try #require(m.entry(g))
        #expect(Graphics.now(e) == Graphics.unknown("vulkan9") && Graphics.names(for: e).first == Graphics.now(e))
        #expect(await m.diagnose(g).answer.contains("newer Fable"))
        m.setGraphics(g, nil)
        try await wait { m.entry(g)?.game.unknownBackend == nil }
        let after = try #require(m.entry(g))
        #expect(after.game.unknownBackend == nil && Graphics.now(after) == Graphics.name(nil, in: after.bottle))
    }

    /// What Fable wrote down about a run is there for the check and the report.
    @Test func aRunThatWasWrittenDownIsFound() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let id = try f.kit.bottles.createBottle(name: "A").id
        try f.kit.bottles.addGame(Game(name: "G", executablePath: "Games/g.exe"), to: id)
        let runs = RunRecorder(store: RunStore(bottles: f.kit.bottles.bottlesDirectory)); f.kit.launcher.runs = runs
        let m = AppModel(kit: f.kit, defaults: f.defaults), g = try #require(m.games.first), e = try #require(m.entry(g))
        #expect(m.lastRun(g) == nil)
        #expect(await m.diagnose(g).checks.contains { $0.detail == "No record of one." })
        let driveC = f.kit.bottles.driveCDirectory(for: e.bottle)
        let plan = GameLauncher.LaunchPlan(
            wine: URL(filePath: "/engine/bin/wine"), executable: driveC.appending(path: "Games/g.exe"), arguments: [], environment: [:],
            workingDirectory: driveC, logFile: f.folder.appending(path: "g.log"), runtimeKey: "wine", releaseWineserver: nil)
        _ = runs.began(e.game, in: e.bottle, plan: plan, driveC: driveC, steamRoot: nil, before: [])
        #expect(m.lastRun(g)?.game.name == "G")
        #expect(await !m.diagnose(g).checks.contains { $0.detail == "No record of one." })
        await runs.waitForWrites()
    }

    @Test func playTimeReadsAsItWas() {
        #expect([0, 1, 2, 59, 60, 90].map(playTime(minutes:)) == ["under a minute", "a minute", "2 minutes", "59 minutes", "1 hour", "1.5 hours"])
    }
}

import Foundation
import Testing
@testable import Fable

/// Which program tells how a game reads controllers, when the mode is set,
/// and what Fable says about it.
@Suite("Controller status")
struct ControllerStatusTests {
    private let fm = FileManager.default

    private func folder(_ files: [String: Data]) throws -> URL {
        let root = fm.temporaryDirectory.appending(path: "fable-pads-\(UUID().uuidString)", directoryHint: .isDirectory)
        for (path, data) in files {
            let file = root.appending(path: path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        return root
    }

    /// Like `ControllerRoutingTests.syntheticPE`, with delay-loaded DLLs and
    /// functions imported by name from the first DLL.
    private static func program(_ imports: [String] = ["kernel32.dll"], functions: [String] = [], delayed: [String] = [],
                                is64: Bool = true, text: String = "") -> Data {
        var d = ControllerRoutingTests.syntheticPE(imports: imports, is64: is64)
        func u32(_ o: Int, _ v: Int) { for i in 0..<4 { d[o + i] = UInt8(v >> (8 * i) & 0xFF) } }
        func put(_ s: String, at rva: Int) { d.replaceSubrange((rva - 0xC00)..<(rva - 0xC00 + s.utf8.count), with: Array(s.utf8)) }
        let directories = 0x80 + 24 + (is64 ? 112 : 96), base = is64 ? 0 : 0x400000
        if !functions.isEmpty {
            u32(0x400, 0x1200)
            for (i, name) in functions.enumerated() { u32(0x600 + i * (is64 ? 8 : 4), 0x1240 + i * 0x20); put(name, at: 0x1242 + i * 0x20) }
        }
        if !delayed.isEmpty {
            u32(directories + 13 * 8, 0x1300)
            if !is64 { u32(0x80 + 24 + 28, base) }
            for (i, name) in delayed.enumerated() {
                u32(0x700 + i * 32, is64 ? 1 : 0)                      // 0: full addresses, as old linkers wrote
                u32(0x700 + i * 32 + 4, base + 0x1380 + i * 0x20); put(name, at: 0x1380 + i * 0x20)
            }
        }
        return d + Data(text.utf8)
    }

    // MARK: Reading programs

    @Test(arguments: [true, false]) func delayLoadedLibrariesAreRead(is64: Bool) {
        let pe = Self.program(delayed: ["XINPUT1_4.dll", "hid.dll"], is64: is64)
        #expect(PEInfo.delayLoadedDLLs(of: pe) == ["xinput1_4.dll", "hid.dll"])
        #expect(PEInfo.importedDLLs(of: pe) == ["kernel32.dll"])
        #expect(PEInfo.delayLoadedDLLs(of: Self.program()).isEmpty)
    }

    @Test(arguments: [true, false]) func importedFunctionsAreRead(is64: Bool) {
        let pe = Self.program(["winmm.dll"], functions: ["timeGetTime", "joyGetPosEx"], is64: is64)
        #expect(PEInfo.importedFunctions(of: pe, from: "winmm.dll") == ["timeGetTime", "joyGetPosEx"])
        #expect(PEInfo.importedFunctions(of: pe, from: "user32.dll").isEmpty)
    }

    @Test func dosProgramsAreRecognised() {
        var dos = Data(count: 0x100); dos[0] = 0x4D; dos[1] = 0x5A
        #expect(PEInfo.isDOSProgram(dos))
        dos[0x3C] = 0x80; dos[0x80] = 0x4C; dos[0x81] = 0x45                 // LE, a DOS extender
        #expect(PEInfo.isDOSProgram(dos))
        dos[0x80] = 0x4E                                                     // NE, 16-bit Windows
        #expect(!PEInfo.isDOSProgram(dos) && PEInfo.isSixteenBit(dos))
        #expect(!PEInfo.isDOSProgram(Self.program()))
        // A packed Windows program: its header sits inside the DOS one.
        var packed = Data(count: 0x100); packed[0] = 0x4D; packed[1] = 0x5A; packed[0x3C] = 0x0C; packed[0x0C] = 0x50; packed[0x0D] = 0x45
        #expect(!PEInfo.isDOSProgram(packed))
        dos[0x3C] = 0; #expect(PEInfo.isDOSProgram(dos))
        dos[0x3E] = 0xFF; #expect(PEInfo.isDOSProgram(dos))                  // points past the end
        #expect(!PEInfo.isDOSProgram(Data("MZ".utf8)) && !PEInfo.isDOSProgram(Data()))
    }

    // MARK: Which program

    @Test func anUnrealStarterIsJudgedByTheGameItStarts() throws {
        let root = try folder([
            "Game.exe": Self.program(), "Engine/Binaries/Win64/CrashReport-Shipping.exe": Self.program(),
            "Game/Binaries/Win64/Game-Win64-Shipping.exe": Self.program(["xinput1_3.dll"]),
        ]); defer { try? fm.removeItem(at: root) }
        let starter = root.appending(path: "Game.exe")
        #expect(ControllerRouting.realProgram(for: starter).lastPathComponent == "Game-Win64-Shipping.exe")
        #expect(ControllerRouting.detect(executable: starter)?.xinput == true)
        // Two games side by side: no guessing.
        try fm.createDirectory(at: root.appending(path: "Other/Binaries/Win64"), withIntermediateDirectories: true)
        try Self.program().write(to: root.appending(path: "Other/Binaries/Win64/Other-Win64-Shipping.exe"))
        #expect(ControllerRouting.realProgram(for: starter) == starter)
    }

    /// A starter that reads controllers itself keeps the last word.
    @Test func aStarterThatReadsPadsIsBelieved() throws {
        for real in [Self.program(["hid.dll"]), Data("not a program".utf8)] {
            let root = try folder(["Game.exe": Self.program(["xinput1_3.dll"]), "Game/Binaries/Win64/Game-Win64-Shipping.exe": real])
            defer { try? fm.removeItem(at: root) }
            let found = ControllerRouting.detect(executable: root.appending(path: "Game.exe"))
            #expect(found?.xinput == true && found?.rawHID == false)
        }
        // Nothing in the starter, and the real one can't be read: keep the starter's answer.
        let root = try folder(["Game.exe": Self.program(), "Game/Binaries/Win64/Game-Win64-Shipping.exe": Data("x".utf8)])
        defer { try? fm.removeItem(at: root) }
        #expect(ControllerRouting.detect(executable: root.appending(path: "Game.exe")) != nil)
    }

    @Test func namesAreFoundAcrossPieces() throws {
        let root = try folder(["a": Data("....XInputGetState..joyGetPos".utf8)]); defer { try? fm.removeItem(at: root) }
        for piece in 1...30 {
            #expect(ControllerClues.names(["XInputGetState", "joyGetPos", "SDL"], in: root.appending(path: "a"), piece: piece) == ["XInputGetState", "joyGetPos"])
        }
        #expect(ControllerClues.names(["a"], in: root.appending(path: "missing")).isEmpty)
    }

    @Test func aUnityGameIsJudgedByItsEngineFile() throws {
        let root = try folder(["Game.exe": Self.program(), "UnityPlayer.dll": Self.program(["winmm.dll", "hid.dll"])])
        defer { try? fm.removeItem(at: root) }
        #expect(ControllerRouting.detect(executable: root.appending(path: "Game.exe"))?.rawHID == true)
    }

    /// What the program links outright decided before, and still does.
    @Test func librariesLoadedLateNeverOverrideLinkedOnes() throws {
        let root = try folder(["a.exe": Self.program(["xinput1_3.dll"], delayed: ["hid.dll"]),
                               "b/b.exe": Self.program(delayed: ["xinput1_4.dll"])])
        defer { try? fm.removeItem(at: root) }
        for path in ["a.exe", "b/b.exe"] {
            let found = try #require(ControllerRouting.detect(executable: root.appending(path: path)))
            #expect(found.xinput && !found.rawHID)
            #expect(ControllerRouting.decide(gameMode: .automatic, recipeMode: nil, detected: found, bottlePadsAsXInput: false).reason == .xinputOnly)
        }
    }

    @Test func winmmCountsOnlyWhenItReadsJoysticks() throws {
        let root = try folder(["old.exe": Self.program(["winmm.dll"], functions: ["joyGetPosEx"]),
                               "sound.exe": Self.program(["winmm.dll"], functions: ["PlaySoundA"])])
        defer { try? fm.removeItem(at: root) }
        #expect(ControllerRouting.detect(executable: root.appending(path: "old.exe"))?.oldJoystick == true)
        #expect(ControllerRouting.detect(executable: root.appending(path: "sound.exe"))?.oldJoystick == false)
    }

    @Test func aChangedFolderIsLookedAtAgain() throws {
        let root = try folder(["g.exe": Self.program()]); defer { try? fm.removeItem(at: root) }
        let exe = root.appending(path: "g.exe")
        #expect(ControllerRouting.detect(executable: exe)?.sonyPadLibrary == false)
        try Data().write(to: root.appending(path: "libScePad.dll"))
        #expect(ControllerRouting.detect(executable: exe)?.sonyPadLibrary == true)
    }

    // MARK: An engine that only knows Xbox controllers

    @Test func gptkAlwaysShowsAnXboxController() {
        for onDisk in [nil, false, true] as [Bool?] {
            for wanted in [ControllerRouting.Route.playStationNative, .xinput] {
                #expect(ControllerRouting.step(for: .init(route: wanted, reason: .gameSetting), onDisk: onDisk, bottleIsIdle: false, engine: .gptk) == .keep)
            }
        }
        func decide(_ mode: ControllerMode, _ found: ControllerRouting.InputLibraries?) -> ControllerRouting.Decision {
            ControllerRouting.decide(gameMode: mode, recipeMode: nil, detected: found, bottlePadsAsXInput: false, engine: .gptk, pad: .bluetooth)
        }
        let xbox = L10n.string("controller.status.xbox")
        let both = decide(.automatic, .init(sonyPadLibrary: true, xinput: true))
        #expect(both.route == .xinput && both.needsNewerEngine && Self.status(both, engine: .gptk).line == xbox)
        let sonyOnly = Self.status(decide(.automatic, .init(sonyPadLibrary: true)), engine: .gptk)
        #expect(sonyOnly.line == xbox && sonyOnly.problem == L10n.string("controller.problem.engine", "GPTK", GraphicsBackend.sikarugir11.shortName))
        let chosen = Self.status(decide(.playStation, nil), engine: .gptk)
        #expect(chosen.line == xbox && chosen.problem?.contains("GPTK") == true && chosen.why == L10n.string("controller.why.gptk", "GPTK"))
        let unknown = Self.status(decide(.automatic, nil), engine: .gptk)
        #expect(unknown.line == xbox && unknown.problem == nil && !unknown.canTryXbox)
    }

    // MARK: Bluetooth

    @Test(arguments: [("scePadInit", ControllerRouting.SonyStart.cableOnly), ("scePadInit3", .canAskForBluetooth), ("scePadOpen", .unknown)])
    func theWaySonysLibraryIsStartedIsRead(function: String, start: ControllerRouting.SonyStart) throws {
        let root = try folder(["g.exe": Self.program(["libScePad.dll"], functions: ["scePadClose", function])])
        defer { try? fm.removeItem(at: root) }
        let found = try #require(ControllerRouting.detect(executable: root.appending(path: "g.exe")))
        #expect(found.sonyPadLibrary && found.sonyStart == start)
    }

    private static func sony(_ start: ControllerRouting.SonyStart, xinput: Bool, mode: ControllerMode = .automatic,
                             engine: GraphicsBackend = .sikarugir11, pad: ControllerRouting.PadLink = .bluetooth) -> ControllerRouting.Decision {
        var found = ControllerRouting.InputLibraries(sonyPadLibrary: true, xinput: xinput); found.sonyStart = start
        return ControllerRouting.decide(gameMode: mode, recipeMode: nil, detected: found, bottlePadsAsXInput: false,
                                        engine: engine, pad: pad)
    }

    @Test func aCableOnlyGameGetsAnXboxPadWithoutACable() {
        // A sleeping pad isn't there yet; it will wake up on Bluetooth.
        for pad in [ControllerRouting.PadLink.bluetooth, .none] {
            let d = Self.sony(.cableOnly, xinput: true, pad: pad)
            #expect(d.route == .xinput && d.reason == .sonyPadLibraryCableOnly && !d.needsCable)
            #expect(Self.status(d).why == L10n.string("controller.why.sony_cable") && Self.status(d).problem == nil)
            // Too late to change: a cable helps without closing anything,
            // and the page says what the running bottle does, not the wish.
            let late = Self.status(d, step: .tooLate)
            #expect(late.problem == L10n.string("controller.problem.cable_or_restart") && late.waitsForBottle)
            #expect(late.line == L10n.string("controller.status.playstation") && late.why == L10n.string("controller.why.sony"))
        }
        #expect(Self.sony(.cableOnly, xinput: true, pad: .cable).route == .playStationNative)
    }

    /// 007 First Light: it can ask for Bluetooth, and the pad did nothing until
    /// the bottle was in Xbox mode.
    @Test(arguments: [ControllerRouting.SonyStart.canAskForBluetooth, .unknown])
    func aGameThatMightNeedACableGetsAnXboxPadWithoutOne(start: ControllerRouting.SonyStart) {
        for pad in [ControllerRouting.PadLink.bluetooth, .none] {
            let d = Self.sony(start, xinput: true, pad: pad)
            #expect(d.route == .xinput && d.reason == .sonyPadLibraryMaybeCable && !d.mayNeedCable)
            #expect(Self.status(d).why == L10n.string("controller.why.sony_maybe_cable") && Self.status(d).problem == nil)
            let late = Self.status(d, step: .tooLate)
            #expect(late.line == L10n.string("controller.status.playstation") && late.why == L10n.string("controller.why.sony"))
            #expect(late.problem == L10n.string("controller.problem.maybe_cable_or_restart") && late.waitsForBottle)
        }
        let cable = Self.sony(start, xinput: true, pad: .cable)
        #expect(cable.route == .playStationNative && cable.reason == .sonyPadLibrary && !cable.mayNeedCable)
        #expect(Self.status(cable, onDisk: true).why == L10n.string("controller.why.sony_maybe_cable"))
        // Whoever picks PlayStation keeps it, with the hint about a cable.
        let chosen = Self.sony(start, xinput: true, mode: .playStation)
        #expect(chosen.route == .playStationNative && Self.status(chosen).problem == L10n.string("controller.problem.maybe_cable"))
    }

    /// Plugging a cable in mid-game must not call a working bottle wrong.
    @Test func aBottleInXboxModeIsFineForAGameThatReadsBoth() {
        let cable = Self.sony(.cableOnly, xinput: true, pad: .cable)
        #expect(ControllerRouting.step(for: cable, onDisk: true, bottleIsIdle: false, engine: .sikarugir11) == .keep)
        #expect(ControllerRouting.step(for: cable, onDisk: true, bottleIsIdle: true, engine: .sikarugir11) == .write)
        let running = Self.status(cable, onDisk: true)
        #expect(running.line == L10n.string("controller.status.xbox") && running.problem == nil)
        #expect(Self.status(cable, onDisk: false).line == L10n.string("controller.status.playstation"))
        let needsNative = Self.sony(.canAskForBluetooth, xinput: false)
        #expect(ControllerRouting.step(for: needsNative, onDisk: true, bottleIsIdle: false, engine: .sikarugir11) == .tooLate)
    }

    @Test func xinputLoadedLateCountsNextToSonysLibrary() throws {
        let root = try folder(["g.exe": Self.program(["libScePad.dll"], functions: ["scePadInit"], delayed: ["XINPUT1_4.dll", "hid.dll"])])
        defer { try? fm.removeItem(at: root) }
        let found = try #require(ControllerRouting.detect(executable: root.appending(path: "g.exe")))
        #expect(found.sonyPadLibrary && found.xinput && !found.rawHID)
        // Sony's library only lies beside the program, or is loaded late too.
        for (delayed, files) in [(["XINPUT1_4.dll"], ["libScePad.dll": Data()]), (["XINPUT1_4.dll", "libScePad.dll"], [:])] {
            let other = try folder(["g.exe": Self.program(["dinput8.dll"], delayed: delayed)].merging(files) { a, _ in a })
            defer { try? fm.removeItem(at: other) }
            #expect(ControllerRouting.detect(executable: other.appending(path: "g.exe"))?.xinput == true)
        }
    }

    @Test func withoutAnotherWayInItAsksForACable() {
        for d in [Self.sony(.cableOnly, xinput: false), Self.sony(.cableOnly, xinput: true, mode: .playStation)] {
            #expect(d.route == .playStationNative && d.needsCable)
            #expect(Self.status(d).problem == L10n.string("controller.problem.cable"))
        }
        let unsure = Self.sony(.unknown, xinput: false)
        #expect(unsure.route == .playStationNative && !unsure.needsCable)
        #expect(Self.status(unsure).problem == L10n.string("controller.problem.maybe_cable"))
        // Someone who chose Xbox isn't told about cables, and an engine that
        // can't run the library at all is the first thing to say.
        #expect(!Self.sony(.cableOnly, xinput: true, mode: .xbox).needsCable)
        let old = Self.sony(.cableOnly, xinput: false, engine: .sikarugir)
        #expect(old.needsNewerEngine && !old.needsCable && !old.mayNeedCable)
    }

    @Test func aPadOnACableWinsOverOneOnBluetooth() {
        func pad(_ transport: String, vendor: Int = 0x054C) -> HIDControllerScanner.Device {
            .init(name: "p", vendorID: vendor, productID: 1, presentsAsGamepad: true, transport: transport)
        }
        #expect(HIDControllerScanner.playStationPadLink(in: [pad("Bluetooth"), pad("USB")]) == .cable)
        #expect(HIDControllerScanner.playStationPadLink(in: [pad("Bluetooth"), pad("USB", vendor: 0x045E)]) == .bluetooth)
        #expect(HIDControllerScanner.playStationPadLink(in: [pad("USB", vendor: 0x045E)]) == .none)
    }

    // MARK: Hints explain, they don't decide

    @Test(arguments: [
        ("XInputGetState", "controller.why.maybe_xinput"), ("joyGetPosEx", "controller.why.joystick"), ("nothing", "controller.why.unknown"),
    ]) func namesInsideAProgramOnlyExplain(text: String, why: String) throws {
        let root = try folder(["g.exe": Self.program(text: text)]); defer { try? fm.removeItem(at: root) }
        let exe = root.appending(path: "g.exe")
        for padsAsXbox in [true, false] {
            let decision = ControllerRouting.decide(gameMode: .automatic, recipeMode: nil,
                                                    detected: ControllerRouting.detect(executable: exe), bottlePadsAsXInput: padsAsXbox)
            #expect(decision.reason == .bottleDefault && decision.route == .init(disableHidraw: padsAsXbox))
            let status = Self.status(decision, clues: .look(at: exe))
            #expect(status.why == L10n.string(why) && status.canTryXbox == !padsAsXbox)
        }
    }

    @Test(arguments: [("DOSBox.exe", "DOSBox"), ("scummvm.exe", "ScummVM")]) func wrappersSayTheyHaveTheirOwnSettings(file: String, name: String) throws {
        let root = try folder([file: Self.program(["sdl2.dll"])]); defer { try? fm.removeItem(at: root) }
        let why = Self.status(.init(route: .playStationNative, reason: .bottleDefault), clues: .look(at: root.appending(path: file))).why
        #expect(why.contains(name))
    }

    // MARK: Setting it

    @Test(arguments: [nil, false, true] as [Bool?], [true, false]) func theModeIsWrittenOnlyWhenNeededAndPossible(onDisk: Bool?, idle: Bool) {
        for wanted in [ControllerRouting.Route.playStationNative, .xinput] {
            let right = (onDisk ?? false) == wanted.disableHidraw
            #expect(ControllerRouting.step(for: .init(route: wanted, reason: .gameSetting), onDisk: onDisk, bottleIsIdle: idle, engine: .sikarugir11) == (right ? .keep : idle ? .write : .tooLate))
        }
    }

    @Test @MainActor func aModeThatCantBeWrittenIsReported() throws {
        let root = try folder(["none/system.reg": Data("WINE REGISTRY Version 2\n".utf8)]); defer { try? fm.removeItem(at: root) }
        let wine = WineManager(componentManager: ComponentManager(componentsDirectory: root, downloadsDirectory: root), catalog: VersionCatalog(components: [:]))
        #expect(!wine.writePlayStationPadsAsXInputOffline(true, at: root.appending(path: "none")))
        #expect(!wine.writePlayStationPadsAsXInputOffline(true, at: root.appending(path: "missing")))
    }

    /// Crashed with a DualSense connected: macOS reported the pad to a writer
    /// that was already gone. (Without a pad this only checks it is freed.)
    @Test @MainActor func aClosedPadWriterIsNotCalledAgain() async throws {
        weak var gone: DualSenseHIDWriter?
        for _ in 0..<20 { let writer = DualSenseHIDWriter(); gone = writer; _ = writer.isReady }
        #expect(gone == nil)
        try await Task.sleep(for: .milliseconds(300))
    }

    // MARK: Words

    private static func status(_ d: ControllerRouting.Decision, clues: ControllerClues? = nil, engine: GraphicsBackend = .sikarugir11,
                               step: ControllerRouting.Step = .keep, onDisk: Bool? = nil, notSaved: Bool = false) -> ControllerStatus {
        .init(decision: d, clues: clues, engine: engine, step: step, onDisk: onDisk, notSaved: notSaved)
    }

    /// The old text said Xbox here, though Fable stays with PlayStation.
    @Test func sonysLibraryWithoutXInputOnWine10SaysPlayStation() {
        let d = ControllerRouting.decide(gameMode: .automatic, recipeMode: nil, detected: .init(sonyPadLibrary: true),
                                         bottlePadsAsXInput: true, engine: .sikarugir)
        let s = Self.status(d, engine: .sikarugir)
        #expect(s.line == L10n.string("controller.status.playstation") && !s.canTryXbox)
        #expect(s.problem?.contains(GraphicsBackend.sikarugir11.shortName) == true)
    }

    @Test func onlyTheFirstProblemIsShown() {
        // No mode helps on an engine where the library can't work, so that
        // comes before anything about restarting.
        let old = ControllerRouting.Decision(route: .playStationNative, reason: .gameSetting, needsNewerEngine: true)
        for step in [ControllerRouting.Step.keep, .write, .tooLate] {
            let s = Self.status(old, engine: .sikarugir, step: step, notSaved: true)
            #expect(s.problem == L10n.string("controller.problem.engine", "Sikarugir", "Sikarugir 11") && !s.waitsForBottle)
        }
        let fallback = ControllerRouting.Decision(route: .xinput, reason: .sonyPadLibraryOldEngine, needsNewerEngine: true)
        #expect(Self.status(fallback, engine: .sikarugir, step: .tooLate).problem == L10n.string("controller.problem.other_mode"))
        #expect(Self.status(fallback, engine: .sikarugir, step: .write, notSaved: true).problem == L10n.string("controller.problem.not_saved"))
        #expect(Self.status(fallback, engine: .sikarugir).problem == L10n.string("controller.problem.engine_fallback", "Sikarugir", "Sikarugir 11"))
        let fine = ControllerRouting.Decision(route: .playStationNative, reason: .gameSetting)
        #expect(Self.status(fine).problem == nil && Self.status(fine, step: .write).problem == nil)
    }

    @Test(arguments: ["en", "es", "pt"]) func everyTextExists(language: String) throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/Fable/Resources/\(language).lproj/Localizable.strings").standardizedFileURL
        let texts = try #require(NSDictionary(contentsOf: file) as? [String: String])
        for key in ["status.playstation", "status.xbox", "why.chosen", "why.recipe", "why.sony", "why.xinput", "why.several", "why.maybe_xinput",
                    "why.joystick", "why.wrapper", "why.unknown", "problem.other_mode", "problem.not_saved", "problem.engine",
                    "problem.engine_fallback", "problem.gptk", "problem.cable", "why.sony_maybe_cable", "problem.maybe_cable_or_restart", "problem.maybe_cable", "problem.cable_or_restart", "mismatch.cable_or_restart", "mismatch.other", "why.sony_cable", "why.gptk", "bluetooth_native", "switch_later"] { #expect(texts["controller.\(key)"]?.isEmpty == false, "\(key)") }
        #expect(texts["install.dos_game"] != nil && texts["install.sixteen_bit_game"] != nil)
    }
}

/// Read-only: what Fable says about the games in a real bottle.
/// `FABLE_PADS_BOTTLE=<path to Bottles/id>`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FABLE_PADS_BOTTLE"] != nil))
struct LivePads {
    @Test func say() throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["FABLE_PADS_BOTTLE"]!)
        let bottle = try JSONDecoder().decode(Bottle.self, from: Data(contentsOf: folder.appending(path: "bottle.json")))
        let driveC = folder.appending(path: "prefix/drive_c")
        for game in bottle.games where FileManager.default.fileExists(atPath: driveC.appending(path: game.executablePath).path) {
            let start = ContinuousClock.now
            let d = ControllerRouting.decision(for: game, in: bottle, driveC: driveC)
            let c = d.reason == .bottleDefault ? ControllerClues.look(at: driveC.appending(path: game.executablePath)) : nil
            let took = ContinuousClock.now - start
            let s = ControllerStatus(decision: d, clues: c, engine: game.graphicsBackend ?? bottle.graphicsBackend, step: .keep, notSaved: false)
            print("LIVE \(game.name) [\(d.route)] \(ControllerRouting.detect(executable: driveC.appending(path: game.executablePath)).map { "\($0.sonyStart)" } ?? "-") \(s.why) | \(s.problem ?? "-") | try Xbox: \(s.canTryXbox) | \(took)")
        }
    }
}

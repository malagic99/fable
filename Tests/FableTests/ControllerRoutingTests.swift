import Foundation
import Testing

@testable import Fable

@Suite("Controller routing")
struct ControllerRoutingTests {

    // MARK: Decision order

    @Test
    func gameSettingWinsOverEverything() {
        let sony = ControllerRouting.InputLibraries(sonyPadLibrary: true)
        let decision = ControllerRouting.decide(
            gameMode: .xbox, recipeMode: .playStation, detected: sony, bottlePadsAsXInput: false)
        #expect(decision == .init(route: .xinput, reason: .gameSetting))

        let other = ControllerRouting.decide(
            gameMode: .playStation, recipeMode: .xbox, detected: nil, bottlePadsAsXInput: true)
        #expect(other == .init(route: .playStationNative, reason: .gameSetting))
    }

    @Test
    func recipeWinsOverDetection() {
        let decision = ControllerRouting.decide(
            gameMode: .automatic, recipeMode: .xbox,
            detected: .init(sonyPadLibrary: true), bottlePadsAsXInput: false)
        #expect(decision == .init(route: .xinput, reason: .recipe))
    }

    /// 007 First Light links `libScePad.dll` next to XInput and DirectInput.
    /// It needs the raw pad even when the bottle is set to Xbox mode.
    @Test
    func sonyPadLibraryMeansNative() {
        let libraries = ControllerRouting.InputLibraries(
            imports: ["kernel32.dll", "dinput8.dll", "setupapi.dll", "libscepad.dll", "xinput9_1_0.dll"],
            bundledFiles: [])
        #expect(libraries.sonyPadLibrary && libraries.xinput)
        let decision = ControllerRouting.decide(
            gameMode: .automatic, recipeMode: nil, detected: libraries, bottlePadsAsXInput: true)
        #expect(decision.route == .playStationNative && decision.reason == .sonyPadLibrary && !decision.needsNewerEngine)
        #expect(decision.isGameSpecific)
    }

    /// Some games load Sony's library at run time instead of importing it.
    @Test
    func bundledSonyLibraryCountsToo() {
        let libraries = ControllerRouting.InputLibraries(
            imports: ["xinput1_4.dll"], bundledFiles: ["libscepad.dll", "game.exe"])
        #expect(libraries.sonyPadLibrary)
    }

    /// Sikarugir's Wine 10 build leaves gs:0x60 empty, which crashes Sony's
    /// library: XInput is the only way in there, if the game reads it.
    @Test
    func sonyLibraryOnSikarugir10FallsBackToXInput() {
        let libraries = ControllerRouting.InputLibraries(sonyPadLibrary: true, xinput: true)
        let decision = ControllerRouting.decide(
            gameMode: .automatic, recipeMode: nil, detected: libraries,
            bottlePadsAsXInput: false, engine: .sikarugir)
        #expect(decision == .init(route: .xinput, reason: .sonyPadLibraryOldEngine, needsNewerEngine: true))
        #expect(decision.isGameSpecific)
    }

    @Test
    func sonyLibraryWithoutXInputStaysNativeButNeedsNewerEngine() {
        let decision = ControllerRouting.decide(
            gameMode: .automatic, recipeMode: nil, detected: .init(sonyPadLibrary: true),
            bottlePadsAsXInput: true, engine: .sikarugir)
        #expect(decision.route == .playStationNative && decision.needsNewerEngine)
    }

    @Test(arguments: [GraphicsBackend.sikarugir11, .dxmt, .off, .dxvk, .crossover])
    func sonyLibraryRunsNativeOnOtherEngines(_ engine: GraphicsBackend) {
        let decision = ControllerRouting.decide(
            gameMode: .automatic, recipeMode: nil, detected: .init(sonyPadLibrary: true, xinput: true),
            bottlePadsAsXInput: true, engine: engine)
        #expect(decision.route == .playStationNative && decision.reason == .sonyPadLibrary && !decision.needsNewerEngine)
    }

    /// A chosen mode is kept, but the engine problem is still flagged.
    @Test
    func chosenNativeOnSikarugir10IsKeptAndFlagged() {
        let decision = ControllerRouting.decide(
            gameMode: .playStation, recipeMode: nil, detected: .init(sonyPadLibrary: true),
            bottlePadsAsXInput: false, engine: .sikarugir)
        #expect(decision.route == .playStationNative && decision.reason == .gameSetting && decision.needsNewerEngine)
    }

    @Test
    func xinputOnlyMeansXbox() {
        let libraries = ControllerRouting.InputLibraries(imports: ["kernel32.dll", "xinput1_3.dll"], bundledFiles: [])
        let decision = ControllerRouting.decide(
            gameMode: .automatic, recipeMode: nil, detected: libraries, bottlePadsAsXInput: false)
        #expect(decision == .init(route: .xinput, reason: .xinputOnly))
    }

    /// SDL or the game's own HID code may support the pad natively, so
    /// XInput alongside them proves nothing: keep the bottle's setting.
    @Test(arguments: ["sdl2.dll", "sdl3.dll", "hid.dll", "gameinput.dll"])
    func otherPadReadersKeepTheBottleSetting(_ other: String) {
        let libraries = ControllerRouting.InputLibraries(imports: ["xinput1_4.dll", other], bundledFiles: [])
        let decision = ControllerRouting.decide(
            gameMode: .automatic, recipeMode: nil, detected: libraries, bottlePadsAsXInput: false)
        #expect(decision == .init(route: .playStationNative, reason: .bottleDefault))
        #expect(!decision.isGameSpecific)
    }

    @Test
    func unknownGameFollowsTheBottle() {
        let on = ControllerRouting.decide(gameMode: .automatic, recipeMode: nil, detected: nil, bottlePadsAsXInput: true)
        #expect(on == .init(route: .xinput, reason: .bottleDefault))
        let off = ControllerRouting.decide(gameMode: .automatic, recipeMode: .automatic, detected: nil, bottlePadsAsXInput: false)
        #expect(off == .init(route: .playStationNative, reason: .bottleDefault))
    }

    @Test
    func routeMapsToDisableHidraw() {
        #expect(ControllerRouting.Route.xinput.disableHidraw)
        #expect(!ControllerRouting.Route.playStationNative.disableHidraw)
        #expect(ControllerRouting.Route(disableHidraw: true) == .xinput)
    }

    /// Steam starts the bottle for every game in it, so its own client never
    /// gets a game-specific route, whatever its saved mode says.
    @Test
    func steamClientUsesTheBottleSetting() throws {
        var steam = Game(name: "Steam", executablePath: "Program Files (x86)/Steam/steam.exe")
        steam.controllerMode = .playStation
        var bottle = Bottle(name: "Steam Ready")
        bottle.playStationPadsAsXInput = true
        let decision = ControllerRouting.decision(
            for: steam, in: bottle, driveC: FileManager.default.temporaryDirectory)
        #expect(decision == .init(route: .xinput, reason: .bottleDefault))
    }

    @Test
    func aceCombatRecipePinsXbox() {
        let recipe = GameRecipeCatalog.recipe(forExecutablePath: "Games/AC3R/ac3r.exe")
        #expect(recipe?.controllerMode == .xbox)
    }

    // MARK: Detection from a real file

    @Test
    func detectReadsImportsAndFolder() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "fable-controller-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let exe = folder.appending(path: "Game.exe")
        try Self.syntheticPE(imports: ["KERNEL32.dll", "XINPUT1_3.dll"]).write(to: exe)

        #expect(ControllerRouting.detect(executable: exe) == .init(xinput: true))
        #expect(ControllerRouting.detect(executable: folder.appending(path: "missing.exe")) == nil)
    }

    // MARK: PE imports

    @Test
    func importTableIsParsed() {
        let names = PEInfo.importedDLLs(of: Self.syntheticPE(imports: ["libScePad.dll", "XINPUT9_1_0.dll"]))
        #expect(names == ["libscepad.dll", "xinput9_1_0.dll"])
    }

    @Test
    func thirtyTwoBitImportTableIsParsed() {
        let names = PEInfo.importedDLLs(of: Self.syntheticPE(imports: ["DINPUT8.dll"], is64: false))
        #expect(names == ["dinput8.dll"])
    }

    @Test
    func nonPEHasNoImports() {
        #expect(PEInfo.importedDLLs(of: Data("not a program".utf8)) == nil)
        #expect(PEInfo.importedDLLs(of: Data(repeating: 0, count: 0x2000)) == nil)
    }

    /// A header claiming an absurd section count must not drive the walk.
    @Test
    func corruptSectionCountIsRejected() {
        var pe = Self.syntheticPE(imports: ["xinput1_3.dll"])
        pe[0x86] = 0xFF
        pe[0x87] = 0xFF
        #expect(PEInfo.importedDLLs(of: pe) == nil)
    }

    /// A minimal PE with one section holding the import descriptors and
    /// their names: enough for the import walk, nothing else.
    static func syntheticPE(imports: [String], is64: Bool = true) -> Data {
        var d = Data(count: 0x800)
        func u16(_ o: Int, _ v: Int) { d[o] = UInt8(v & 0xFF); d[o + 1] = UInt8(v >> 8 & 0xFF) }
        func u32(_ o: Int, _ v: Int) { for i in 0..<4 { d[o + i] = UInt8(v >> (8 * i) & 0xFF) } }
        d[0] = 0x4D; d[1] = 0x5A
        let pe = 0x80
        u32(0x3C, pe)
        u32(pe, 0x0000_4550)
        u16(pe + 4, is64 ? 0x8664 : 0x14C)
        u16(pe + 6, 1)
        let optionalSize = is64 ? 0xF0 : 0xE0
        u16(pe + 20, optionalSize)
        let optional = pe + 24
        u16(optional, is64 ? 0x20B : 0x10B)
        let directories = optional + (is64 ? 112 : 96)
        u32(directories + 8, 0x1000)                 // import directory RVA
        u32(directories + 12, (imports.count + 1) * 20)
        let section = optional + optionalSize
        u32(section + 8, 0x400)                      // virtual size
        u32(section + 12, 0x1000)                    // RVA
        u32(section + 16, 0x400)                     // raw size
        u32(section + 20, 0x400)                     // raw offset
        for (index, name) in imports.enumerated() {
            let nameRVA = 0x1100 + index * 0x20
            u32(0x400 + index * 20 + 12, nameRVA)
            let bytes = Array(name.utf8)
            d.replaceSubrange((nameRVA - 0x1000 + 0x400)..<(nameRVA - 0x1000 + 0x400 + bytes.count), with: bytes)
        }
        return d
    }

    // MARK: Registry

    private static let winebusSection = """
        [System\\\\ControlSet001\\\\Services\\\\winebus] 1796057017
        #time=1dd80e9f25748c4
        "Description"="Wine HID bus driver"
        "DisableHidraw"=dword:00000000
        "Start"=dword:00000003

        [System\\\\ControlSet001\\\\Services\\\\winehid] 1791653446
        "Description"="Wine HID Minidriver"
        """

    @Test
    func existingValueIsReplaced() throws {
        let updated = try #require(WineManager.settingPlayStationPadsAsXInput(true, inSystemReg: Self.winebusSection))
        #expect(updated.contains(#""DisableHidraw"=dword:00000001"#))
        #expect(!updated.contains(#""DisableHidraw"=dword:00000000"#))
        #expect(updated.contains(#""Description"="Wine HID Minidriver""#))
    }

    @Test
    func unchangedValueWritesNothing() {
        #expect(WineManager.settingPlayStationPadsAsXInput(false, inSystemReg: Self.winebusSection) == nil)
    }

    @Test
    func missingValueIsInsertedAfterMetadata() throws {
        let text = Self.winebusSection.replacingOccurrences(of: "\"DisableHidraw\"=dword:00000000\n", with: "")
        let updated = try #require(WineManager.settingPlayStationPadsAsXInput(true, inSystemReg: text))
        let lines = updated.components(separatedBy: "\n")
        #expect(lines[2] == #""DisableHidraw"=dword:00000001"#)
        // Only inside winebus's own section.
        #expect(updated.components(separatedBy: "DisableHidraw").count == 2)
    }

    @Test
    func missingWinebusKeyWritesNothing() {
        #expect(WineManager.settingPlayStationPadsAsXInput(true, inSystemReg: "WINE REGISTRY Version 2\n") == nil)
    }

    /// The writer's output must read back through the existing reader.
    @Test @MainActor
    func offlineWriteRoundTrips() throws {
        let prefix = FileManager.default.temporaryDirectory
            .appending(path: "fable-reg-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: prefix) }
        try Self.winebusSection.write(to: prefix.appending(path: "system.reg"), atomically: true, encoding: .utf8)

        let manager = WineManager(
            componentManager: ComponentManager(componentsDirectory: prefix, downloadsDirectory: prefix),
            catalog: VersionCatalog(components: [:]))
        #expect(manager.writePlayStationPadsAsXInputOffline(true, at: prefix))
        #expect(WineManager.currentPlayStationPadsAsXInput(at: prefix) == true)
        #expect(manager.writePlayStationPadsAsXInputOffline(true, at: prefix))
        #expect(manager.writePlayStationPadsAsXInputOffline(false, at: prefix))
        #expect(WineManager.currentPlayStationPadsAsXInput(at: prefix) == false)
    }

    // MARK: Bluetooth

    @Test
    func bluetoothPlayStationPadIsFound() {
        let usbPad = HIDControllerScanner.Device(
            name: "DualSense Wireless Controller", vendorID: 0x054C, productID: 0x0CE6,
            presentsAsGamepad: true, transport: "USB")
        let btPad = HIDControllerScanner.Device(
            name: "DualSense Wireless Controller", vendorID: 0x054C, productID: 0x0CE6,
            presentsAsGamepad: true, transport: "Bluetooth")
        let xbox = HIDControllerScanner.Device(
            name: "Xbox Wireless Controller", vendorID: 0x045E, productID: 0x0B13,
            presentsAsGamepad: true, transport: "Bluetooth")
        #expect(HIDControllerScanner.playStationPadOnBluetooth(in: [usbPad, xbox]) == nil)
        #expect(HIDControllerScanner.playStationPadOnBluetooth(in: [xbox, btPad]) == btPad)
    }

    // MARK: Persistence

    @Test
    func olderBottlesDecodeAsAutomatic() throws {
        let json = #"{"id":"3A0FB1A8-0000-0000-0000-000000000000","name":"G","executablePath":"g.exe"}"#
        let game = try JSONDecoder().decode(Game.self, from: Data(json.utf8))
        #expect(game.controllerMode == .automatic)
    }

    @Test
    func unknownModeDecodesAsAutomatic() throws {
        let json = #"{"id":"3A0FB1A8-0000-0000-0000-000000000000","name":"G","executablePath":"g.exe","controllerMode":"steamDeck"}"#
        let game = try JSONDecoder().decode(Game.self, from: Data(json.utf8))
        #expect(game.controllerMode == .automatic)
    }

    @Test
    func modeRoundTrips() throws {
        var game = Game(name: "007 First Light", executablePath: "Games/007/007FirstLight.exe")
        game.controllerMode = .playStation
        let decoded = try JSONDecoder().decode(Game.self, from: JSONEncoder().encode(game))
        #expect(decoded.controllerMode == .playStation)
    }

    @Test @MainActor
    func exportedRecipeKeepsOnlyAChosenMode() {
        var game = Game(name: "G", executablePath: "g.exe")
        let bottle = Bottle(name: "B")
        #expect(UserRecipeStore.recipe(from: game, in: bottle).controllerMode == nil)
        game.controllerMode = .xbox
        #expect(UserRecipeStore.recipe(from: game, in: bottle).controllerMode == .xbox)
    }

    @Test @MainActor
    func messagesNameTheGameAndBottle() {
        let message = GameLauncher.controllerMismatchMessage(
            game: "007 First Light", bottle: "Steam Ready", reason: .sonyPadLibrary)
        #expect(message.contains("007 First Light") && message.contains("Steam Ready"))
        #expect(!message.contains("controller.mismatch"))
        // Only a game found to read XInput is said to do so.
        let xinput = GameLauncher.controllerMismatchMessage(game: "G", bottle: "B", reason: .xinputOnly)
        for reason in [ControllerRouting.Reason.gameSetting, .recipe, .sonyPadLibraryOldEngine] {
            let other = GameLauncher.controllerMismatchMessage(game: "G", bottle: "B", reason: reason)
            #expect(other != xinput && other.contains("G") && !other.contains("controller.mismatch"))
        }
        let engine = GameLauncher.controllerEngineMessage(game: "007 First Light", engine: "Sikarugir", route: .xinput)
        #expect(engine.contains("Sikarugir 11") && !engine.contains("controller.engine"))
    }

    // MARK: Steam on Wine 11

    @Test(arguments: [GraphicsBackend.sikarugir11, .dxmt])
    func steamOnWine11GetsSoftwareCEF(_ runtime: GraphicsBackend) {
        let args = GameLauncher.steamClientArguments(
            ["-no-cef-sandbox", "-cef-disable-gpu-compositing"],
            executablePath: "Program Files (x86)/Steam/Steam.exe", runtime: runtime)
        #expect(args == ["-no-cef-sandbox", "-cef-disable-gpu-compositing", "-cef-disable-gpu"])
        // Not twice.
        #expect(GameLauncher.steamClientArguments(args, executablePath: "Steam/steam.exe", runtime: runtime) == args)
    }

    @Test
    func otherLaunchesAreUnchanged() {
        #expect(GameLauncher.steamClientArguments(["-x"], executablePath: "Program Files (x86)/Steam/steam.exe", runtime: .sikarugir) == ["-x"])
        #expect(GameLauncher.steamClientArguments(["-x"], executablePath: "Games/007/007FirstLight.exe", runtime: .sikarugir11) == ["-x"])
    }
}

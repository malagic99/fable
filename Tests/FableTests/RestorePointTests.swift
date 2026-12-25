import Foundation
import Testing
@testable import Fable

@MainActor
@Suite struct RestorePointTests {
    private let fm = FileManager.default

    private func makeManager() throws -> (BottleManager, URL) {
        let dir = fm.temporaryDirectory.appending(path: "RestorePoints-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return (BottleManager(bottlesDirectory: dir), dir)
    }

    private func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ url: URL) -> String? {
        (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test
    func undoSwapsThePrefixAndTheSettingsAndCanItselfBeUndone() async throws {
        let (manager, dir) = try makeManager()
        defer { try? fm.removeItem(at: dir) }
        var bottle = try manager.createBottle(name: "Steam Ready")
        let prefix = manager.prefixDirectory(for: bottle)
        let registry = prefix.appending(path: "system.reg")
        try write("wine 10", to: registry)
        try manager.setGraphics(backend: .sikarugir, for: bottle.id)

        try manager.takeRestorePoint(bottle.id, reason: .backendSwitch(from: .sikarugir, to: .dxmt))
        // The switch happens, and Wine 11 rewrites the prefix.
        try manager.setGraphics(backend: .dxmt, for: bottle.id)
        try write("wine 11", to: registry)
        bottle = try #require(manager.bottle(with: bottle.id))

        let restored = try await manager.undoToRestorePoint(bottle.id)
        #expect(restored.reason == .backendSwitch(from: .sikarugir, to: .dxmt))
        #expect(read(registry) == "wine 10")
        #expect(manager.bottle(with: bottle.id)?.graphicsBackend == .sikarugir)
        #expect(manager.bottle(with: bottle.id)?.name == "Steam Ready")

        // The state it replaced is now the restore point: undo the undo.
        let point = try #require(manager.restorePoint(for: bottle.id))
        #expect(point.reason == .undo)
        #expect(point.bottle.graphicsBackend == .dxmt)
        try await manager.undoToRestorePoint(bottle.id)
        #expect(read(registry) == "wine 11")
        #expect(manager.bottle(with: bottle.id)?.graphicsBackend == .dxmt)
        // No working folders are left behind.
        let leftovers = try fm.contentsOfDirectory(atPath: manager.directory(for: bottle).path)
            .filter { $0.hasPrefix(".") }
        #expect(leftovers.isEmpty)
    }

    @Test
    func aNewerRestorePointReplacesTheOlderAndDeleteRemovesIt() async throws {
        let (manager, dir) = try makeManager()
        defer { try? fm.removeItem(at: dir) }
        let bottle = try manager.createBottle(name: "B")
        let file = manager.prefixDirectory(for: bottle).appending(path: "drive_c/f.txt")
        try write("one", to: file)
        try manager.takeRestorePoint(bottle.id, reason: .dxvkInstall)
        try write("two", to: file)
        try manager.takeRestorePoint(bottle.id, reason: .engineMove)

        #expect(manager.restorePoint(for: bottle.id)?.reason == .engineMove)
        let saved = RestorePoints.folder(in: manager.directory(for: bottle)).appending(path: "prefix/drive_c/f.txt")
        #expect(read(saved) == "two")
        // The bottle's own prefix is untouched by taking a point.
        #expect(read(file) == "two")

        try manager.deleteRestorePoint(bottle.id)
        #expect(manager.restorePoint(for: bottle.id) == nil)
        await #expect(throws: RestorePointError.self) { try await manager.undoToRestorePoint(bottle.id) }
    }

    @Test
    func aPointBeforeANewerWineIsNotReplaced() throws {
        // The point before a move to a newer Wine is the only way back to
        // the older one: a later DXVK install must not replace it
        // (scan 2026-12-04, Medium 9).
        let (manager, dir) = try makeManager()
        defer { try? fm.removeItem(at: dir) }
        let bottle = try manager.createBottle(name: "B")
        let file = manager.prefixDirectory(for: bottle).appending(path: "drive_c/f.txt")
        try write("wine 10", to: file)
        #expect(try manager.takeRestorePoint(bottle.id, reason: .backendSwitch(from: .sikarugir, to: .sikarugir11)))
        try write("wine 11", to: file)
        #expect(try manager.takeRestorePoint(bottle.id, reason: .dxvkInstall) == false)

        #expect(manager.restorePoint(for: bottle.id)?.reason == .backendSwitch(from: .sikarugir, to: .sikarugir11))
        let saved = RestorePoints.folder(in: manager.directory(for: bottle)).appending(path: "prefix/drive_c/f.txt")
        #expect(read(saved) == "wine 10")
    }

    @Test
    func undoNamesTheGamesItTakesAway() throws {
        let (manager, dir) = try makeManager()
        defer { try? fm.removeItem(at: dir) }
        let bottle = try manager.createBottle(name: "B")
        try fm.createDirectory(at: manager.prefixDirectory(for: bottle), withIntermediateDirectories: true)
        let old = Game(name: "Old", executablePath: "Games/old.exe")
        try manager.addGame(old, to: bottle.id)
        try manager.takeRestorePoint(bottle.id, reason: .engineMove)
        let new = Game(name: "New", executablePath: "Games/new.exe")
        try manager.addGame(new, to: bottle.id)

        let current = try #require(manager.bottle(with: bottle.id))
        let point = try #require(manager.restorePoint(for: bottle.id))
        #expect(RestorePoints.gamesLost(current: current, restoring: point).map(\.name) == ["New"])
    }

    /// Only a move to a newer Wine is one-way; DXVK is handled on its own.
    @Test
    func oneWaySwitchesAreTheOnesToANewerWine() {
        #expect(RestorePoints.isOneWay(from: .sikarugir, to: .dxmt))
        #expect(RestorePoints.isOneWay(from: .sikarugir, to: .sikarugir11))
        #expect(RestorePoints.isOneWay(from: .sikarugir, to: .off))
        #expect(RestorePoints.isOneWay(from: .gptk, to: .sikarugir))
        #expect(!RestorePoints.isOneWay(from: .sikarugir11, to: .dxmt))
        #expect(!RestorePoints.isOneWay(from: .off, to: .sikarugir))
        #expect(!RestorePoints.isOneWay(from: .dxmt, to: .dxmt))
    }

    @Test
    func aRestorePointWithoutItsPrefixIsNotOffered() throws {
        let (manager, dir) = try makeManager()
        defer { try? fm.removeItem(at: dir) }
        let bottle = try manager.createBottle(name: "B")
        try fm.createDirectory(at: manager.prefixDirectory(for: bottle), withIntermediateDirectories: true)
        try manager.takeRestorePoint(bottle.id, reason: .engineMove)
        try fm.removeItem(at: RestorePoints.folder(in: manager.directory(for: bottle)).appending(path: "prefix"))
        #expect(manager.restorePoint(for: bottle.id) == nil)
    }

    @Test
    func aSwitchThatCannotBeReversedNamesItsReason() {
        #expect(RestorePoints.reasonToSave(from: .sikarugir, to: .sikarugir11, installsDXVK: false)
                == .backendSwitch(from: .sikarugir, to: .sikarugir11))
        #expect(RestorePoints.reasonToSave(from: .sikarugir11, to: .dxvk, installsDXVK: true) == .dxvkInstall)
        #expect(RestorePoints.reasonToSave(from: .sikarugir11, to: .sikarugir, installsDXVK: false) == nil)
        #expect(RestorePoints.reasonToSave(from: .sikarugir11, to: .dxmt, installsDXVK: false) == nil)
    }

    /// The step every backend control goes through. The compatibility
    /// banner's Use button skipped it, so its switch couldn't be undone.
    @Test
    func switchingToANewerWineSavesTheBottleFirst() async throws {
        let (manager, dir) = try makeManager()
        let components = fm.temporaryDirectory.appending(path: "RestorePoints-c-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir); try? fm.removeItem(at: components) }
        let bottle = try manager.createBottle(name: "B")
        try write("wine 10", to: manager.prefixDirectory(for: bottle).appending(path: "system.reg"))
        try manager.setGraphics(backend: .sikarugir, for: bottle.id)

        let catalog = AppState().versionCatalog
        let comps = ComponentManager(componentsDirectory: components, downloadsDirectory: components)
        let wine = WineManager(componentManager: comps, catalog: catalog)
        let sikarugir11 = Sikarugir11Manager(componentManager: comps, catalog: catalog)
        let launcher = GameLauncher()
        launcher.configure(.init(
            bottleManager: manager, componentManager: comps, wineManager: wine,
            gptkManager: GPTKManager(componentManager: comps, catalog: catalog),
            crossOverManager: CrossOverManager(),
            sikarugirManager: SikarugirManager(componentManager: comps, catalog: catalog),
            sikarugir11Manager: sikarugir11,
            dxmtManager: DXMTManager(
                componentManager: comps, catalog: catalog, sikarugir11: sikarugir11, wineManager: wine),
            triggerController: DualSenseTriggerController(), activityMonitor: ActivityMonitor(),
            toastCenter: ToastCenter()))

        let current = try #require(manager.bottle(with: bottle.id))
        try await launcher.saveRestorePointIfNeeded(
            in: current, from: .sikarugir, to: .gptk, installsDXVK: false)
        #expect(manager.restorePoint(for: bottle.id) == nil)

        try await launcher.saveRestorePointIfNeeded(
            in: current, from: .sikarugir, to: .sikarugir11, installsDXVK: false)
        let point = try #require(manager.restorePoint(for: bottle.id))
        #expect(point.reason == .backendSwitch(from: .sikarugir, to: .sikarugir11))
        #expect(point.bottle.graphicsBackend == .sikarugir)

        // After an undo, the same switch asks before it deletes the state the
        // undo kept.
        try await manager.undoToRestorePoint(bottle.id)
        await #expect(throws: try #require(manager.undoneStateLoss(for: bottle.id))) {
            try await launcher.saveRestorePointIfNeeded(
                in: current, from: .sikarugir, to: .sikarugir11, installsDXVK: false)
        }
        #expect(manager.restorePoint(for: bottle.id)?.reason == .undo)
        try await launcher.saveRestorePointIfNeeded(
            in: current, from: .sikarugir, to: .sikarugir11, installsDXVK: false, replacingUndo: true)
        #expect(manager.restorePoint(for: bottle.id)?.reason == .backendSwitch(from: .sikarugir, to: .sikarugir11))
    }
}

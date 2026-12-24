import Foundation
import Testing
@testable import Fable

/// The two data-integrity bugs from the 2027 roadmap's January list: cloned
/// bottles sharing game ids, and two copies of Fable writing the same data.
@MainActor
@Suite struct DataSafetyTests {
    private func makeTempManager() throws -> (BottleManager, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "FableDataSafety-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (BottleManager(bottlesDirectory: dir), dir)
    }

    // MARK: Clone and import

    @Test
    func cloneGivesGamesFreshIDs() throws {
        let (manager, dir) = try makeTempManager()
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = try manager.createBottle(name: "Steam Ready")
        try manager.addGame(Game(name: "Steam", executablePath: "Program Files (x86)/Steam/steam.exe"), to: source.id)
        try manager.addGame(Game(name: "CONTROL", executablePath: "Games/CONTROL/Control.exe"), to: source.id)
        let original = try #require(manager.bottle(with: source.id))

        let clone = try manager.cloneBottle(source.id, newName: "Steam Ready (test)")

        #expect(clone.games.map(\.name) == original.games.map(\.name))
        #expect(clone.games.map(\.executablePath) == original.games.map(\.executablePath))
        #expect(Set(clone.games.map(\.id)).isDisjoint(with: original.games.map(\.id)))
        // The source keeps its ids, and with them its playtime and notes.
        #expect(manager.bottle(with: source.id)?.games.map(\.id) == original.games.map(\.id))
        // And the clone's games are queued to inherit the source's history.
        let copies = manager.takeGameIDCopies()
        #expect(copies == Dictionary(uniqueKeysWithValues: zip(clone.games.map(\.id), original.games.map(\.id))))
        #expect(manager.takeGameIDCopies().isEmpty)
    }

    @Test
    func freshIDsChangeNothingElse() {
        var game = Game(name: "BioShock", executablePath: "Bioshock/bioshock.exe", arguments: "-dx9")
        game.controllerMode = .xbox
        let copy = BottleManager.withFreshGameIDs([game])[0]
        #expect(copy.id != game.id)
        var sameID = copy
        sameID.id = game.id
        #expect(sameID == game)
    }

    // MARK: Repair of bottles that already share ids

    @Test
    func oldestBottleKeepsSharedIDs() {
        let shared = Game(name: "CONTROL", executablePath: "c.exe")
        let other = Game(name: "UNDERTALE", executablePath: "u.exe")
        let original = Bottle(name: "A", createdAt: Date(timeIntervalSince1970: 100), games: [shared, other])
        let clone = Bottle(name: "B", createdAt: Date(timeIntervalSince1970: 200), games: [shared, other])

        let result = BottleManager.reassigningDuplicateGameIDs([original, clone])

        #expect(result.bottles[0].games.map(\.id) == [shared.id, other.id])
        #expect(!result.bottles[1].games.contains { $0.id == shared.id || $0.id == other.id })
        #expect(result.changed == [clone.id])
        // Each new id points back at the one it replaced.
        #expect(Set(result.copies.values) == [shared.id, other.id])
        #expect(Set(result.copies.keys) == Set(result.bottles[1].games.map(\.id)))
    }

    @Test
    func duplicateInsideOneBottleIsFixed() {
        let game = Game(name: "X", executablePath: "x.exe")
        let bottle = Bottle(name: "A", games: [game, game])
        let result = BottleManager.reassigningDuplicateGameIDs([bottle])
        #expect(Set(result.bottles[0].games.map(\.id)).count == 2)
        #expect(result.bottles[0].games[0].id == game.id)
        #expect(result.changed == [bottle.id])
    }

    @Test
    func uniqueIDsAreLeftAlone() {
        let a = Bottle(name: "A", games: [Game(name: "1", executablePath: "1.exe")])
        let b = Bottle(name: "B", games: [Game(name: "2", executablePath: "2.exe")])
        let result = BottleManager.reassigningDuplicateGameIDs([a, b])
        #expect(result.changed.isEmpty)
        #expect(result.bottles == [a, b])
    }

    /// What older Fables left on disk: a clone whose bottle.json repeats the
    /// source's game ids. Loading fixes it once and saves the fix.
    @Test
    func loadingRepairsAndSaves() throws {
        let (manager, dir) = try makeTempManager()
        defer { try? FileManager.default.removeItem(at: dir) }

        let a = try manager.createBottle(name: "A")
        try manager.addGame(Game(name: "CONTROL", executablePath: "c.exe"), to: a.id)
        let gameID = try #require(manager.bottle(with: a.id)?.games.first?.id)
        // Written the way the old clone did: same games, later date.
        var b = try #require(manager.bottle(with: a.id))
        b.id = UUID()
        b.name = "B"
        b.createdAt = .now.addingTimeInterval(60)
        let bDir = dir.appending(path: b.id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(b).write(to: bDir.appending(path: "bottle.json"))

        let reloaded = BottleManager(bottlesDirectory: dir)
        #expect(reloaded.bottle(with: a.id)?.games.first?.id == gameID)
        let fixedID = try #require(reloaded.bottle(with: b.id)?.games.first?.id)
        #expect(fixedID != gameID)

        #expect(reloaded.takeGameIDCopies() == [fixedID: gameID])

        // Saved: a second load finds nothing to fix and keeps the same id.
        let again = BottleManager(bottlesDirectory: dir)
        #expect(again.bottle(with: b.id)?.games.first?.id == fixedID)
        #expect(again.takeGameIDCopies().isEmpty)
    }

    // MARK: History follows the new ids

    @Test
    func newIDsInheritPlaytimeAndNotes() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "FableStats-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = GameStatsStore(fileURL: file)
        let old = UUID(), new = UUID()
        store.sessionStarted(old, at: Date(timeIntervalSince1970: 0))
        store.sessionEnded(old, engineKey: "sikarugir11=11.0_1", at: Date(timeIntervalSince1970: 600))
        store.setNotes("Medium preset, not Ultra", for: old)

        store.inheritHistory([new: old])

        #expect(store.stats[new] == store.stats[old])
        #expect(store.stats[new]?.evidenceSeconds(onEngine: "sikarugir11=11.0_1") == 600)
        // Persisted.
        #expect(GameStatsStore(fileURL: file).stats[new]?.notes == "Medium preset, not Ultra")
    }

    @Test
    func existingHistoryIsNotOverwritten() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "FableStats-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = GameStatsStore(fileURL: file)
        let old = UUID(), new = UUID()
        store.setNotes("old", for: old)
        store.setNotes("mine", for: new)
        store.inheritHistory([new: old])
        #expect(store.notes(for: new) == "mine")
    }

    // MARK: One Fable per data folder

    @Test
    func secondLockOnTheSameFileFails() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "FableLock-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: AppInstanceLock.filename)

        var first = try FileLock.acquire(at: file)
        #expect(first != nil)
        #expect(try FileLock.acquire(at: file) == nil)

        // Released when the holder goes away (as on quit or crash).
        first = nil
        #expect(try FileLock.acquire(at: file) != nil)
    }

    @Test
    func lockFileNamesItsHolder() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "FableLock-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: AppInstanceLock.filename)

        let lock = try FileLock.acquire(at: file)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.trimmingCharacters(in: .whitespacesAndNewlines) == "\(ProcessInfo.processInfo.processIdentifier)")
        _ = lock
    }

    /// A new language: Fable starts again while the old one is still leaving.
    @Test
    func aCopyStartedByAQuittingOneWaitsForIt() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "FableLock-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: AppInstanceLock.filename)
        final class Holder: @unchecked Sendable { var lock: FileLock? }
        let first = Holder()
        first.lock = try FileLock.acquire(at: file)
        #expect(AppInstanceLock.acquire(in: folder, waitingAtMost: 0.2) == false)
        Thread.detachNewThread { Thread.sleep(forTimeInterval: 0.3); first.lock = nil }
        #expect(AppInstanceLock.acquire(in: folder, waitingAtMost: 10))
    }

    @Test
    func appLockRefusesASecondCopy() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "FableLock-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }

        // Another Fable already holds it.
        let other = try FileLock.acquire(at: folder.appending(path: AppInstanceLock.filename))
        #expect(other != nil)
        #expect(AppInstanceLock.acquire(in: folder) == false)
    }
}

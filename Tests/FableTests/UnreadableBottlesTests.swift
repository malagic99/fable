import Foundation
import Testing
@testable import Fable

/// A bottle that can't be read is shown, and nothing Fable does touches it.
@MainActor
struct UnreadableBottlesTests {
    private let fm = FileManager.default

    private func folder() throws -> URL {
        let folder = fm.temporaryDirectory.appending(path: "fable-unread-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func write(_ text: String, _ file: URL) throws {
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    @Test
    func theyAreListedWithTheirNameAndReason() throws {
        let place = try folder()
        defer { try? fm.removeItem(at: place) }
        try write(#"{"name": "Mine", "id": 3}"#, place.appending(path: "a/bottle.json"))
        try write("{", place.appending(path: "b/bottle.json"))
        try write("x", place.appending(path: "c/prefix/drive_c/game.exe"))
        // Nothing of a bottle in it, so nothing to worry anyone with.
        try write("x", place.appending(path: "d/file"))

        let manager = BottleManager(bottlesDirectory: place)
        #expect(manager.bottles.isEmpty && !manager.couldNotListBottles)
        #expect(manager.unreadableBottles == [
            .init(folder: "a", reason: .unreadableSettings, name: "Mine"), .init(folder: "b", reason: .unreadableSettings),
            .init(folder: "c", reason: .noSettings),
        ])
        for bottle in manager.unreadableBottles { #expect(!bottle.reason.explanation.hasPrefix("bottle.")) }
    }

    @Test
    func aFolderThatCantBeListedIsNotShownAsEmpty() throws {
        let place = try folder()
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: place.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.path)
            try? fm.removeItem(at: place)
        }
        #expect(BottleManager(bottlesDirectory: place).couldNotListBottles)
    }

    /// Everything that makes a bottle, beside one that can't be read.
    @Test
    func otherBottlesLeaveThemAsTheyAre() async throws {
        let place = try folder()
        defer { try? fm.removeItem(at: place) }
        let broken = place.appending(path: UUID().uuidString)
        try write(#"{"name": "Mine"}"#, broken.appending(path: "bottle.json"))
        try write("x", broken.appending(path: "prefix/drive_c/game.exe"))

        let manager = BottleManager(bottlesDirectory: place)
        let made = try manager.createBottle(name: "Mine")
        try manager.cloneBottle(made.id, newName: "Copy")
        #expect(await (try manager.deleteBottle(made.id)).value)
        #expect(manager.unreadableBottles.map(\.folder) == [broken.lastPathComponent])
        #expect(try String(contentsOf: broken.appending(path: "bottle.json"), encoding: .utf8) == #"{"name": "Mine"}"#)
        #expect(fm.fileExists(atPath: broken.appending(path: "prefix/drive_c/game.exe").path))
    }

    /// A pin that can't be read could name any of them.
    @Test
    func noEngineCountsAsUnusedWhileABottleCantBeRead() throws {
        let place = try folder(), bottles = place.appending(path: "Bottles")
        defer { try? fm.removeItem(at: place) }
        for version in ["1.0", "2.0"] { try write("x", place.appending(path: "Components/wine/\(version)/file")) }
        let components = ComponentManager(
            componentsDirectory: place.appending(path: "Components"), downloadsDirectory: place.appending(path: "Downloads"))
        func unused() -> [String] {
            EngineInventory.unusedVersions(
                bottleManager: BottleManager(bottlesDirectory: bottles), componentManager: components, keep: [:]).map(\.version)
        }
        let bottle = try BottleManager(bottlesDirectory: bottles).createBottle(name: "B")
        #expect(unused() == ["1.0"])

        let broken = bottles.appending(path: "broken/bottle.json")
        try write("{", broken)
        #expect(unused().isEmpty)
        try fm.removeItem(at: broken.deletingLastPathComponent())
        #expect(unused() == ["1.0"])

        // The bottle is fine, only its engine record isn't.
        let file = bottles.appending(path: "\(bottle.id.uuidString)/bottle.json")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json["runtime"] = "fromLater"
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        #expect(unused().isEmpty)
        json["runtime"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: file)

        // Nor its restore point.
        let point = RestorePoints.folder(in: file.deletingLastPathComponent())
        try write("x", point.appending(path: "prefix/system.reg"))
        try write("{", point.appending(path: RestorePoints.metadataName))
        #expect(unused().isEmpty)
    }
}

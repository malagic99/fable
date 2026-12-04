import Foundation
import Testing
@testable import Fable

@MainActor
@Suite struct SettingsManagerTests {
    private func tempConfig() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "SettingsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: "config.json")
    }

    @Test
    func startsWithDefaultsWhenFileMissing() {
        let url = tempConfig()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let manager = SettingsManager(configURL: url)
        #expect(manager.settings == AppSettings())
        #expect(manager.settings.defaultWindowsVersion == .win10)
        #expect(!manager.settings.defaultDXMTEnabled)
    }

    @Test
    func anUnknownValueResetsOnlyItsOwnSetting() throws {
        // A newer Fable's option this version doesn't know must not throw
        // away the rest — the SteamGridDB key above all (scan 2026-12-04).
        let url = tempConfig()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"steamGridDBKey":"secret-key","libraryGrouping":"some-future-grouping","advancedMode":true}"#.utf8)
            .write(to: url)

        let manager = SettingsManager(configURL: url)
        #expect(manager.settings.steamGridDBKey == "secret-key")
        #expect(manager.settings.advancedMode)
        #expect(manager.settings.libraryGrouping == .none)
    }

    @Test
    func anUnreadableConfigIsKeptAside() throws {
        let url = tempConfig()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)

        let manager = SettingsManager(configURL: url)
        #expect(manager.settings == AppSettings())
        let aside = url.appendingPathExtension("unreadable")
        #expect(try String(contentsOf: aside, encoding: .utf8) == "not json")
    }

    @Test
    func theConfigIsReadableOnlyByThisUser() throws {
        let url = tempConfig()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let manager = SettingsManager(configURL: url)
        manager.settings.steamGridDBKey = "secret-key"
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test
    func anOlderWorldReadableConfigIsTightenedAtLaunch() throws {
        let url = tempConfig()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"steamGridDBKey":"secret-key"}"#.utf8).write(to: url)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)

        let manager = SettingsManager(configURL: url)
        #expect(manager.settings.steamGridDBKey == "secret-key")
        #expect(try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test
    func changesPersistAcrossInstances() {
        let url = tempConfig()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let manager = SettingsManager(configURL: url)
        manager.settings.defaultWindowsVersion = .win7
        manager.settings.defaultDXMTEnabled = true
        manager.settings.defaultDXMTConfig.maxFrameRate = 60

        let reloaded = SettingsManager(configURL: url)
        #expect(reloaded.settings.defaultWindowsVersion == .win7)
        #expect(reloaded.settings.defaultDXMTEnabled)
        #expect(reloaded.settings.defaultDXMTConfig.maxFrameRate == 60)
    }

    @Test
    func advancedModeDefaultsOffAndPersists() {
        let url = tempConfig()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let manager = SettingsManager(configURL: url)
        #expect(!manager.settings.advancedMode)   // simple, click-and-play by default

        manager.settings.advancedMode = true
        let reloaded = SettingsManager(configURL: url)
        #expect(reloaded.settings.advancedMode)
    }

    @Test
    func legacyConfigWithoutAdvancedModeDecodesOff() throws {
        // A config.json written before the field existed must still load.
        let json = #"{"defaultWindowsVersion": "win10"}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(!settings.advancedMode)
    }

    @Test
    func corruptedFileFallsBackToDefaults() throws {
        let url = tempConfig()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{not json]".utf8).write(to: url)

        let manager = SettingsManager(configURL: url)
        #expect(manager.settings == AppSettings())
    }

    @Test
    func unknownKeysAreToleratedOnDecode() throws {
        let json = """
        {"defaultWindowsVersion": "win11", "someFutureSetting": 42}
        """
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(settings.defaultWindowsVersion == .win11)
        #expect(settings.defaultDXMTConfig == DXMTConfig())
    }
}

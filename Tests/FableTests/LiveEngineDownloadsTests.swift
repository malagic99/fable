import Foundation
import Testing
@testable import Fable

/// A home folder made for a test, for the few tests that do the real thing.
enum SpareHome {
    /// Throws unless Fable's data folder is inside $CFFIXED_USER_HOME and that
    /// is neither the account's own home nor a folder around it.
    static func require() throws {
        let given = try #require(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"].flatMap { $0.isEmpty ? nil : $0 })
        let account = try #require(getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) })
        try #require(isSpare(given, account: account, data: AppPaths.applicationSupport.path))
        try AppPaths.ensureDirectoriesExist() // As the app does when it opens.
    }
    static func isSpare(_ given: String, account: String, data: String) -> Bool {
        func parts(_ path: String) -> [String] { URL(filePath: path).resolvingSymlinksInPath().standardizedFileURL.pathComponents }
        let home = parts(given), own = parts(account)
        return home.count > 1 && !own.starts(with: home) && parts(data).starts(with: home) && !parts(data).starts(with: own + ["Library"])
    }
}

@Suite("Live engine downloads")
struct LiveEngineDownloadsTests {
    @Test
    func theUsersOwnHomeIsNeverSpare() {
        let data = "/Library/Application Support/Fable"
        #expect(SpareHome.isSpare("/tmp/spare", account: "/Users/a", data: "/tmp/spare" + data))
        for home in ["/Users/a", "/Users/a/", "/Users", "/"] {
            #expect(!SpareHome.isSpare(home, account: "/Users/a", data: "/Users/a" + data))
        }
        // The variable is set, but Fable isn't using it.
        #expect(!SpareHome.isSpare("/tmp/spare", account: "/Users/a", data: "/Users/a" + data))
    }

    /// Opt-in: every engine Fable downloads, from its address to a drawn frame,
    /// in an empty home. This is what notices a download that went away:
    /// Sikarugir deleted two in December 2026 and every new install failed.
    /// `CFFIXED_USER_HOME=/empty/dir FABLE_LIVE_ENGINES=1`, with
    /// FABLE_LIVE_ENGINE_LEGACY=1 for the legacy Wine 10 setup.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABLE_LIVE_ENGINES"] != nil)) @MainActor
    func everyEngineDownloadsAndDraws() async throws {
        try SpareHome.require()
        let catalog = try VersionCatalog.loadBundled(), components = ComponentManager()
        let sikarugir = SikarugirManager(componentManager: components, catalog: catalog)
        sikarugir.useLegacySetup = ProcessInfo.processInfo.environment["FABLE_LIVE_ENGINE_LEGACY"] != nil
        let sikarugir11 = Sikarugir11Manager(componentManager: components, catalog: catalog)
        let installer = InstallerEngineManager(componentManager: components, catalog: catalog)
        let wine = WineManager(componentManager: components, catalog: catalog)
        // At the same time, as when someone sets up two bottles: the templates
        // are one download, and two engines need the same one.
        async let first: Void = sikarugir.ensureInstalled()
        async let second: Void = sikarugir11.ensureInstalled()
        async let third: Void = wine.ensureWineInstalled()
        async let fourth: Void = installer.ensureInstalled()
        _ = try await (first, second, third, fourth)
        #expect(installer.isInstalled)

        let launcher = GameLauncher()
        launcher.configure(.init(
            bottleManager: BottleManager(), componentManager: components, wineManager: wine,
            gptkManager: GPTKManager(componentManager: components, catalog: catalog),
            crossOverManager: CrossOverManager(), sikarugirManager: sikarugir, sikarugir11Manager: sikarugir11,
            dxmtManager: DXMTManager(componentManager: components, catalog: catalog, sikarugir11: sikarugir11, wineManager: wine),
            triggerController: DualSenseTriggerController(), activityMonitor: ActivityMonitor(), toastCenter: ToastCenter()))
        for backend in [GraphicsBackend.sikarugir, .sikarugir11] {
            let result = await launcher.runCanary(backend: backend, pins: [:])
            print("LIVE \(backend.rawValue) \(result.rungs.map { "\($0.id.rawValue)=\($0.status.rawValue)" }.joined(separator: " "))")
            #expect(result.rungs.allSatisfy { $0.status == .passed })
        }
    }
}

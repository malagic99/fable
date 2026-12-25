import Foundation

/// Every engine Fable can run a program on, without the app around them.
@MainActor
struct EngineRuntime: RuntimeResolving {
    let components: ComponentManager
    let wine: WineManager
    let gptk: GPTKManager
    let crossOver: CrossOverManager
    let sikarugir: SikarugirManager
    let sikarugir11: Sikarugir11Manager
    let dxmt: DXMTManager
    /// Every engine needs Rosetta. Tests, whose engines don't, point it
    /// elsewhere.
    var rosettaMarker = Rosetta.runtimeMarker

    /// From the app's own managers.
    init(
        components: ComponentManager, wine: WineManager, gptk: GPTKManager, crossOver: CrossOverManager,
        sikarugir: SikarugirManager, sikarugir11: Sikarugir11Manager, dxmt: DXMTManager
    ) {
        self.components = components
        self.wine = wine
        self.gptk = gptk
        self.crossOver = crossOver
        self.sikarugir = sikarugir
        self.sikarugir11 = sikarugir11
        self.dxmt = dxmt
    }

    init(catalog: VersionCatalog, components: ComponentManager = ComponentManager()) {
        let wine = WineManager(componentManager: components, catalog: catalog)
        let sikarugir11 = Sikarugir11Manager(componentManager: components, catalog: catalog)
        self.init(
            components: components, wine: wine,
            gptk: GPTKManager(componentManager: components, catalog: catalog),
            crossOver: CrossOverManager(),
            sikarugir: SikarugirManager(componentManager: components, catalog: catalog),
            sikarugir11: sikarugir11,
            dxmt: DXMTManager(componentManager: components, catalog: catalog, sikarugir11: sikarugir11, wineManager: wine))
    }

    // MARK: What a launch runs

    func wineBinary(for backend: GraphicsBackend) throws -> URL {
        switch backend {
        case .gptk: try gptk.wineBinary()
        case .crossover: try crossOver.wineBinary()
        case .sikarugir: try sikarugir.wineBinary()
        case .sikarugir11: try sikarugir11.wineBinary()
        case .dxmt where !DXMTManager.isHeldBack:
            try dxmt.engineWineBinary() ?? { throw GameLaunchError.dxmtNotInstalled }()
        case .off, .dxmt, .dxvk: try wine.wineBinary()
        }
    }

    func wineserverBinary(for backend: GraphicsBackend) -> URL? {
        switch backend {
        case .gptk: try? gptk.wineserverBinary()
        case .crossover: try? crossOver.wineserverBinary()
        case .sikarugir: try? sikarugir.wineserverBinary()
        case .sikarugir11: try? sikarugir11.wineserverBinary()
        case .dxmt where !DXMTManager.isHeldBack:
            dxmt.engineWineBinary()?.deletingLastPathComponent().appending(path: "wineserver")
        case .off, .dxmt, .dxvk: nil
        }
    }

    func dxmtPackage() -> URL? { dxmt.packageRoot() }

    /// A lab's DXVK. The app has none of its own: it is in the bottles.
    func dxvkLibraries(pins: [String: String]) -> DXVKManager.Libraries? {
        EnginePins.$current.withValue(pins) { components.installedDirectory(for: DXVKManager.componentID) }
            .map(DXVKManager.Libraries.init(unpacked:))
    }

    // MARK: Versions

    /// Component id to version: what a launch on `backend` under `pins` runs.
    /// With DXMT's package, a lab's DXVK, and the template of Sikarugir 11. Empty when the
    /// engine isn't installed.
    func versions(for backend: GraphicsBackend, pins: [String: String]) -> [String: String] {
        EnginePins.$current.withValue(pins) {
            guard (try? wineBinary(for: backend)) != nil else { return [:] }
            var versions = launchVersions(for: backend)
            if backend == .dxmt, !DXMTManager.isHeldBack {
                versions[DXMTManager.componentID] = dxmt.installedVersion
            }
            if backend == .dxvk {
                versions[DXVKManager.componentID] = components.installedDirectory(for: DXVKManager.componentID)?.lastPathComponent
            }
            return versions
        }
    }

    /// The versions a bottle is stamped with, under the pins in effect
    /// (`EnginePins.current`). Without DXMT's, which isn't pinned.
    func launchVersions(for backend: GraphicsBackend) -> [String: String] {
        // DXMT runs on a copy of this engine. Neither takes the newest one.
        if backend.engineComponentIDs == [Sikarugir11Manager.engineComponentID] {
            guard let root = try? sikarugir11.engineRoot() else { return [:] }
            var versions = [Sikarugir11Manager.engineComponentID: root.lastPathComponent]
            if backend == .sikarugir11 {
                versions[Sikarugir11Manager.templateComponentID] =
                    Sikarugir11Manager.assembledTemplateVersion(engineRoot: root)
            }
            return versions
        }
        var versions: [String: String] = [:]
        for id in backend.engineComponentIDs {
            versions[id] = components.installedDirectory(for: id)?.lastPathComponent
        }
        return versions
    }

    func root(ofComponent id: String, version: String) -> URL? {
        components.installedDirectory(for: id, version: version)
    }
}

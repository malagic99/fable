import Foundation

enum DXMTError: LocalizedError {
    case notInCatalog
    case payloadNotFound(String)

    var errorDescription: String? {
        switch self {
        case .notInCatalog:
            "The version catalog has no DXMT entry."
        case .payloadNotFound(let what):
            "The DXMT component is missing \(what). Try reinstalling it."
        }
    }
}

/// Installs DXMT (DirectX 11 over Metal) and enables it per bottle.
///
/// Fable ships its own DXMT build (scripts/build-dxmt.sh) in DXMT's *native*
/// mode. The package root holds:
///  - `system32/` and `syswow64/`: d3d11, dxgi, d3d10core (and nvapi64) as
///    plain Windows DLLs, copied into the bottle and forced native;
///  - `x86_64-windows/` and `i386-windows/`: winemetal.dll (and nvngx.dll),
///    which stay Wine builtins, plus `x86_64-unix/winemetal.so`, the Metal
///    bridge they call.
///
/// The builtins are copied into the bottle too, and the launch puts the
/// package root on `WINEDLLPATH`: Wine only looks a builtin up on
/// `WINEDLLPATH` when the bottle has a file by that name, and then loads the
/// matching winemetal.so from the same root. Nothing is written into the
/// Wine engine, so DXMT stays a per-bottle choice.
///
/// Upstream's release is the builtin build, which can't work this way: Wine
/// refuses a builtin-stamped DLL under a native override, and a builtin
/// override loads Wine's own d3d11 from the engine instead.
///
/// DXMT doesn't run on Fable's main Wine (11.10): to put its Metal layer in a
/// game's window it calls `macdrv_functions` in the engine's display driver,
/// which that build doesn't export. Sikarugir's Wine 11 engine exports it, and
/// (unlike the Wine 9 installer engine, where DXMT draws but Unity 6 games
/// ignore clicks) implements the pointer input newer games read the mouse
/// through. So DXMT bottles run on a copy of that engine
/// (``assembleEngine(package:sikarugirEngineRoot:wineLibrary:)``). The copy is
/// an APFS clone kept inside the DXMT package's folder, so it costs almost no
/// disk and goes away with the package.
@MainActor
final class DXMTManager: ObservableObject {
    let componentManager: ComponentManager
    let catalog: VersionCatalog

    static let componentID = "dxmt"

    /// DLLs DXMT replaces; forced native when enabled, builtin when not.
    nonisolated static let overriddenDLLs = ["d3d10core", "d3d11", "dxgi", "nvapi64"]

    /// Package folders and the bottle folder each one is copied into.
    nonisolated static let stagedFolders = [
        ("system32", "system32"), ("x86_64-windows", "system32"),
        ("syswow64", "syswow64"), ("i386-windows", "syswow64"),
    ]

    /// While true, launches on a DXMT bottle use Wine's own Direct3D and
    /// nothing is downloaded or copied into bottles. v1.3.13 held DXMT back
    /// because it couldn't show a frame on Wine 11.10, whose display driver
    /// doesn't export the window functions DXMT puts its Metal layer in a
    /// window with. DXMT now runs on its own copy of Sikarugir's Wine 11
    /// engine, where Pure Skill Demo renders and takes clicks and the engine
    /// test's window rung passes (2026-11-30). Set it back to true to fall
    /// back to Wine's own Direct3D everywhere.
    nonisolated static let isHeldBack = false

    /// The engine DXMT's copy is made from, and the Wine whose plain
    /// Direct3D 12 it carries; both installed on first use.
    let sikarugir11: Sikarugir11Manager
    let wineManager: WineManager

    init(
        componentManager: ComponentManager, catalog: VersionCatalog,
        sikarugir11: Sikarugir11Manager? = nil, wineManager: WineManager? = nil
    ) {
        self.componentManager = componentManager
        self.catalog = catalog
        self.sikarugir11 = sikarugir11 ?? Sikarugir11Manager(componentManager: componentManager, catalog: catalog)
        self.wineManager = wineManager ?? WineManager(componentManager: componentManager, catalog: catalog)
    }

    /// The package and the engine copy it runs on are both in place.
    var isInstalled: Bool { engineWineBinary() != nil }

    /// The version folder the package was found in ("0.80-fable.2").
    var installedVersion: String? {
        guard let root = packageRoot() else { return nil }
        let versions = componentManager.installedVersions(for: Self.componentID)
        return versions.contains(root.lastPathComponent)
            ? root.lastPathComponent
            : root.deletingLastPathComponent().lastPathComponent
    }

    /// Installs the catalog's DXMT and removes other installed versions:
    /// DXMT isn't pinned per bottle, and older installs are upstream's
    /// builtin build, which ``packageRoot(installedIn:)`` won't use anyway.
    ///
    /// Also installs Sikarugir's Wine 11 engine and Fable's Wine, and makes
    /// DXMT's copy of the engine.
    func ensureInstalled() async throws {
        guard !Self.isHeldBack else { return }
        // One install at a time: the bottle picker, Play and the engine test
        // can all ask at once, and two installs wrote the same download and
        // removed each other's folders (scan 2026-12-04, Medium 12).
        try await installing.run { try await self.install() }
    }

    private let installing = SharedTask()

    /// True while a game runs on DXMT. Set by GameLauncher; old DXMT
    /// versions hold that game's engine copy and DLLs, so they're only
    /// removed when nothing runs on DXMT.
    var isInUse: () -> Bool = { false }

    private func install() async throws {
        guard let dxmt = catalog.dxmt else { throw DXMTError.notInCatalog }
        let installed = try await componentManager.install(id: Self.componentID, component: dxmt)
        for version in componentManager.installedVersions(for: Self.componentID)
        where version != installed.lastPathComponent && !isInUse() {
            if let old = componentManager.installedDirectory(for: Self.componentID, version: version),
               let aside = try? componentManager.setAside(old) {
                try? FileManager.default.removeItem(at: aside)
            }
        }
        if (try? sikarugir11.engineRoot()) == nil { try await sikarugir11.ensureInstalled() }
        if (try? wineManager.wineBinary()) == nil { try await wineManager.ensureWineInstalled() }
        guard let package = packageRoot() else { throw DXMTError.payloadNotFound("its native-mode package") }
        let engineRoot = try sikarugir11.engineRoot()
        if Self.assembledEngine(package: package, sikarugirEngineRoot: engineRoot) == nil {
            try Self.assembleEngine(
                package: package, sikarugirEngineRoot: engineRoot,
                wineLibrary: Self.wineLibrary(wineBinary: try wineManager.wineBinary()))
        }
    }

    // MARK: The engine DXMT runs on

    /// Written last into a finished engine copy.
    nonisolated static let engineMarker = ".fable-dxmt-engine"
    /// Engine files replaced by the package's: the Metal bridge. Sikarugir's
    /// own winemetal belongs to Apple's D3DMetal renderer, and Wine would load
    /// it ahead of the one on `WINEDLLPATH`.
    nonisolated static let engineBridgeFiles = [
        "x86_64-windows/winemetal.dll", "i386-windows/winemetal.dll", "x86_64-unix/winemetal.so",
    ]
    /// Engine files replaced by Fable's Wine's: Direct3D 12. Sikarugir's is
    /// D3DMetal's, which calls into the bridge and crashes against DXMT's.
    /// Games still probe for it (Unity does, right after its D3D11 device, and
    /// delay-loads it, so it can't just be switched off); Wine's own fails
    /// cleanly where there's no Vulkan driver for it.
    nonisolated static let engineDirect3D12Files = [
        "x86_64-windows/d3d12.dll", "x86_64-windows/d3d12core.dll",
        "i386-windows/d3d12.dll", "i386-windows/d3d12core.dll",
    ]
    /// Engine files removed: D3DMetal's NVIDIA libraries, made for its own
    /// Direct3D. DXMT's nvapi64 is staged in the bottle and its nvngx is found
    /// on `WINEDLLPATH`.
    nonisolated static let engineRemovedFiles = [
        "x86_64-windows/nvngx.dll", "x86_64-windows/nvapi64.dll",
        "i386-windows/nvngx.dll", "i386-windows/nvapi.dll",
    ]

    /// `lib/wine` of the Wine whose `bin/wine` is `wineBinary`.
    nonisolated static func wineLibrary(wineBinary: URL) -> URL {
        wineBinary.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "lib/wine", directoryHint: .isDirectory)
    }

    /// The Wine of DXMT's engine copy (under the bottle's pins), if it's
    /// been made.
    func engineWineBinary() -> URL? {
        guard let package = packageRoot(), let engineRoot = try? sikarugir11.engineRoot(),
              let bundle = Self.assembledEngine(package: package, sikarugirEngineRoot: engineRoot)
        else { return nil }
        return bundle.appending(path: "bin/wine")
    }

    /// Where the copy of `sikarugirEngineRoot` for `package` lives.
    nonisolated static func engineDirectory(package: URL, sikarugirEngineRoot: URL) -> URL {
        package.appending(path: "engine", directoryHint: .isDirectory)
            .appending(path: "sikarugir11-\(sikarugirEngineRoot.lastPathComponent)", directoryHint: .isDirectory)
    }

    /// The copy's `wswine.bundle`, when it's finished.
    nonisolated static func assembledEngine(package: URL, sikarugirEngineRoot: URL) -> URL? {
        let directory = engineDirectory(package: package, sikarugirEngineRoot: sikarugirEngineRoot)
        let bundle = directory.appending(path: "wswine.bundle", directoryHint: .isDirectory)
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.appending(path: engineMarker).path),
              fm.isExecutableFile(atPath: bundle.appending(path: "bin/wine").path)
        else { return nil }
        return bundle
    }

    /// Whether the package in this version folder has an engine copy to run on.
    nonisolated static func isAssembled(_ version: URL) -> Bool {
        guard let copies = packageRoot(installedIn: [version])?.appending(path: "engine", directoryHint: .isDirectory) else { return false }
        return ((try? FileManager.default.contentsOfDirectory(at: copies, includingPropertiesForKeys: nil)) ?? [])
            .contains { FileManager.default.fileExists(atPath: $0.appending(path: engineMarker).path) }
    }

    /// Copies the Sikarugir engine (an APFS clone) with the package's Metal
    /// bridge, `wineLibrary`'s Direct3D 12 and none of D3DMetal's NVIDIA
    /// libraries. Built aside and moved into place, so a half-made copy is
    /// never used. Returns the copy's `wswine.bundle`.
    @discardableResult
    nonisolated static func assembleEngine(package: URL, sikarugirEngineRoot: URL, wineLibrary: URL) throws -> URL {
        let fm = FileManager.default
        let source = sikarugirEngineRoot.appending(path: "wswine.bundle", directoryHint: .isDirectory)
        guard fm.fileExists(atPath: source.appending(path: "bin/wine").path) else {
            throw DXMTError.payloadNotFound("Sikarugir's Wine 11 engine")
        }
        let directory = engineDirectory(package: package, sikarugirEngineRoot: sikarugirEngineRoot)
        // Copies that Fable was closed in the middle of are of no use.
        let copies = directory.deletingLastPathComponent(), half = ".\(directory.lastPathComponent)-"
        for name in (try? fm.contentsOfDirectory(atPath: copies.path)) ?? [] where name.hasPrefix(half) {
            try? fm.removeItem(at: copies.appending(path: name))
        }
        let staging = copies.appending(path: half + UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let bundle = staging.appending(path: "wswine.bundle", directoryHint: .isDirectory)
        try fm.copyItem(at: source, to: bundle)
        let lib = bundle.appending(path: "lib/wine", directoryHint: .isDirectory)
        func replace(_ file: String, from root: URL, what: String) throws {
            let from = root.appending(path: file)
            guard fm.fileExists(atPath: from.path) else {
                if file.hasPrefix("i386") { return }   // a 64-bit-only source
                throw DXMTError.payloadNotFound(what.isEmpty ? file : "\(what) \(file)")
            }
            let to = lib.appending(path: file)
            try? fm.removeItem(at: to)
            try fm.copyItem(at: from, to: to)
        }
        for file in engineBridgeFiles { try replace(file, from: package, what: "") }
        for file in engineDirect3D12Files { try replace(file, from: wineLibrary, what: "Wine's") }
        for file in engineRemovedFiles { try? fm.removeItem(at: lib.appending(path: file)) }
        try Data().write(to: staging.appending(path: engineMarker))
        try? fm.removeItem(at: directory)
        try fm.moveItem(at: staging, to: directory)
        return directory.appending(path: "wswine.bundle", directoryHint: .isDirectory)
    }

    // MARK: Payload discovery

    /// The installed native-mode package root, if there is one.
    func packageRoot() -> URL? {
        Self.packageRoot(installedIn: componentManager.installedVersions(for: Self.componentID)
            .compactMap { componentManager.installedDirectory(for: Self.componentID, version: $0) })
    }

    /// First folder (newest version first) holding the native layout:
    /// `system32/d3d11.dll` and the Metal bridge. Looks one level down too,
    /// since the tarball nests everything in a `v<version>/` folder.
    nonisolated static func packageRoot(installedIn versionDirectories: [URL]) -> URL? {
        let fm = FileManager.default
        let sorted = versionDirectories.sorted {
            VersionCompare.isNewer($0.lastPathComponent, than: $1.lastPathComponent)
        }
        func isPackage(_ url: URL) -> Bool {
            fm.fileExists(atPath: url.appending(path: "system32/d3d11.dll").path)
                && fm.fileExists(atPath: url.appending(path: "x86_64-unix/winemetal.so").path)
        }
        for version in sorted {
            if isPackage(version) { return version }
            let children = (try? fm.contentsOfDirectory(
                at: version, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            if let match = children.first(where: isPackage) { return match }
        }
        return nil
    }

    // MARK: Enabling per bottle

    /// True when DXMT's DLLs are present in the bottle's system32.
    func isEnabled(in bottle: Bottle, bottleManager: BottleManager) -> Bool {
        let system32 = bottleManager.driveCDirectory(for: bottle)
            .appending(path: "windows/system32")
        return FileManager.default.fileExists(
            atPath: system32.appending(path: "winemetal.dll").path
        )
    }

    /// Copies DXMT's DLLs into the bottle. Idempotent; launches re-stage
    /// anyway, so a DXMT update reaches every bottle without this.
    ///
    /// Also removes the winemetal.so older Fable versions copied into the
    /// Wine engine: the engine doesn't ship one, and nothing should load a
    /// stale copy.
    func enable(
        in bottle: Bottle, bottleManager: BottleManager, wineManager: WineManager,
        heldBack: Bool = isHeldBack
    ) throws {
        guard !heldBack else { return }
        try bottleManager.refuseWhileHeld(bottle)
        guard let package = packageRoot() else {
            throw DXMTError.payloadNotFound("its native-mode package")
        }
        try Self.stage(package: package, driveC: bottleManager.driveCDirectory(for: bottle))

        if let wineBinary = try? wineManager.wineBinary(
            forPrefix: bottleManager.prefixDirectory(for: bottle)) {
            let layout = WineLayout.detect(wineBinary: wineBinary)
            let legacy = wineBinary
                .deletingLastPathComponent()                // …/wine/bin
                .deletingLastPathComponent()                // …/wine
                .appending(path: "lib/wine/\(layout.unixDirectory)/winemetal.so")
            try? FileManager.default.removeItem(at: legacy)
        }
    }

    /// Copies the package's DLLs into the bottle's system32 and syswow64,
    /// skipping files that are already identical. syswow64 is only filled
    /// when the bottle has one (a 64-bit-only prefix doesn't).
    nonisolated static func stage(package: URL, driveC: URL) throws {
        let fm = FileManager.default
        let windows = driveC.appending(path: "windows", directoryHint: .isDirectory)
        guard fm.fileExists(atPath: package.appending(path: "system32").path) else {
            throw DXMTError.payloadNotFound("its 64-bit DLLs")
        }
        for (source, target) in stagedFolders {
            let from = package.appending(path: source, directoryHint: .isDirectory)
            let to = windows.appending(path: target, directoryHint: .isDirectory)
            guard fm.fileExists(atPath: from.path) else { continue }
            if target == "syswow64" && !fm.fileExists(atPath: to.path) { continue }
            try fm.createDirectory(at: to, withIntermediateDirectories: true)
            for file in try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil) {
                let dest = to.appending(path: file.lastPathComponent)
                if fm.fileExists(atPath: dest.path),
                   (try? ChecksumVerifier.sha256(of: dest)) == (try? ChecksumVerifier.sha256(of: file)) {
                    continue
                }
                try? fm.removeItem(at: dest)
                try fm.copyItem(at: file, to: dest)
            }
        }
    }

    // MARK: Launch environment

    /// WINEDLLOVERRIDES fragment, WINEDLLPATH and DXMT env vars for a game
    /// launch. `package` is the native-mode package root; it is only used
    /// when `enabled`.
    nonisolated static func launchEnvironment(
        enabled: Bool,
        package: URL?,
        config: DXMTConfig,
        baseOverrides: String,
        logFile: URL?
    ) -> [String: String] {
        let direction = enabled ? "n" : "b"
        let overrides = "\(baseOverrides);\(overriddenDLLs.joined(separator: ","))=\(direction)"
        var env: [String: String] = ["WINEDLLOVERRIDES": overrides]
        if enabled {
            if let package { env["WINEDLLPATH"] = package.path }
            env.merge(config.environment(logFile: logFile)) { _, new in new }
        }
        return env
    }
}

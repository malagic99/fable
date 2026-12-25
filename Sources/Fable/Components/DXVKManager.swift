import CryptoKit
import Foundation

/// DXVK routing — the open-source DirectX 9–11→Vulkan→MoltenVK→Metal
/// path for modern Wine.
///
/// IMPORTANT: DXVK only handles D3D9/10/11 → Vulkan; D3D12 → Vulkan is the SEPARATE
/// vkd3d-proton project. A D3D12 game (e.g. any modern UE5 title)
/// needs vkd3d-proton's d3d12.dll + d3d12core.dll alongside DXVK's
/// dxgi.dll. Fable installs only DXVK: vkd3d-proton has no production
/// macOS support, so D3D12 games need Sikarugir.
/// A namespace, not an object: every member is static and nothing ever held an
/// instance. It was an `ObservableObject` that no view observed and no root
/// injected.
enum DXVKManager {
    /// DLLs the stack provides — forced native so Wine loads the
    /// prefix copies instead of its builtins. d3d12core is vkd3d-proton
    /// 3.x's split-out core (d3d12.dll depends on it).
    static let routedDLLs = ["d3d9", "d3d10core", "d3d11", "d3d12", "d3d12core", "dxgi"]

    /// The Memory Diet's DXVK face: a prefix-level config file capping the
    /// VRAM DXVK advertises (MoltenVK otherwise reports Metal's ~3/4-of-RAM
    /// working set as *dedicated* VRAM, so games budget toward memory the
    /// unified pool can't actually spare). `DXVK_CONFIG_FILE` works on every
    /// DXVK we route, unlike the 2.1+ `DXVK_CONFIG` var.
    static let memoryDietConfigName = "fable-dxvk.conf"

    /// Writes (or refreshes) the hardware-sized config into the prefix and
    /// returns its URL. Skips the write when content already matches.
    static func ensureMemoryDietConfig(at prefix: URL, vramMB: Int) throws -> URL {
        let url = prefix.appending(path: memoryDietConfigName)
        let content = MemoryDiet.dxvkConfig(vramMB: vramMB) + "\n"
        if (try? String(contentsOf: url, encoding: .utf8)) != content {
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        return url
    }

    /// Environment fragment routing d3d10core/d3d11/d3d12/dxgi to
    /// native so DXVK's DLLs win over Wine's built-ins. DXVK reads
    /// extra config from `DXVK_*` vars the user can set per-game.
    static func launchEnvironment(
        baseOverrides: String,
        frameRateCap: Int?,
        logFile: URL?,
        configFile: URL? = nil
    ) -> [String: String] {
        var env: [String: String] = [:]
        env["WINEDLLOVERRIDES"] = "\(baseOverrides);\(routedDLLs.joined(separator: ","))=n"
        if let frameRateCap, frameRateCap > 0 {
            env["DXVK_FRAME_RATE"] = String(frameRateCap)
        }
        if let logFile {
            env["DXVK_LOG_PATH"] = logFile.deletingLastPathComponent().path
        }
        if let configFile {
            env["DXVK_CONFIG_FILE"] = configFile.path
        }
        return env
    }
}

// MARK: - The engine test

extension DXVKManager {
    /// Not an engine Fable installs: winetricks puts DXVK into a bottle. Only
    /// a lab has a folder by this name, unpacked from winetricks' download.
    static let componentID = "dxvk"

    /// The libraries that winetricks' `dxvk` puts into a bottle.
    static let installedDLLs = ["dxgi", "d3d9", "d3d10core", "d3d11"]

    /// DXVK's libraries, in a bottle or unpacked.
    struct Libraries: Equatable, Sendable {
        var bits64: URL
        var bits32: URL

        init(inBottle driveC: URL) {
            bits64 = driveC.appending(path: "windows/system32", directoryHint: .isDirectory)
            bits32 = driveC.appending(path: "windows/syswow64", directoryHint: .isDirectory)
        }

        /// As in DXVK's own releases.
        init(unpacked root: URL) {
            bits64 = root.appending(path: "x64", directoryHint: .isDirectory)
            bits32 = root.appending(path: "x32", directoryHint: .isDirectory)
        }

        /// Those that aren't Wine's own, which every bottle has by the same
        /// names.
        fileprivate static func files(in folder: URL) -> [URL] {
            installedDLLs.map { folder.appending(path: "\($0).dll") }.filter(WineEnv.isMicrosoftDLL)
        }

        /// Whether there is anything to test. The engine test is 64-bit.
        var areInstalled: Bool { !Self.files(in: bits64).isEmpty }

        /// Stands for the files the engine test uses, so that its result isn't
        /// shown for another DXVK. From their sizes and dates: views ask for
        /// it, and winetricks keeps the dates of DXVK's release. nil without
        /// DXVK.
        var id: String? {
            let files = Self.files(in: bits64)
            guard !files.isEmpty else { return nil }
            let lines = files.map { file -> String in
                let info = try? FileManager.default.attributesOfItem(atPath: file.path)
                let size = (info?[.size] as? NSNumber)?.int64Value ?? 0
                let date = Int64((info?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
                return "\(file.lastPathComponent) \(size) \(date)"
            }
            return SHA256.hash(data: Data(lines.joined(separator: "\n").utf8))
                .prefix(6).map { String(format: "%02x", $0) }.joined()
        }

        /// Copies them where winetricks puts them. A new prefix keeps them:
        /// Wine adds its own only where there is none.
        func stage(into driveC: URL) throws {
            let fm = FileManager.default, bottle = Libraries(inBottle: driveC)
            for (from, to) in [(bits64, bottle.bits64), (bits32, bottle.bits32)] {
                try fm.createDirectory(at: to, withIntermediateDirectories: true)
                for file in Self.files(in: from) {
                    try fm.copyItem(at: file, to: to.appending(path: file.lastPathComponent))
                }
            }
        }
    }

    /// What Wine and DXVK print about themselves only when asked to. Fable
    /// asks for it in the engine test and nowhere else.
    static func addTrace(to environment: inout [String: String]) {
        let debug = environment[WineEnv.debug].map { "\($0)," } ?? ""
        environment[WineEnv.debug] = debug + "+loaddll"
        environment["DXVK_LOG_LEVEL"] = "info"
    }

    /// Where a run's Direct3D really came from, in Wine's and DXVK's own
    /// words. The setting alone proves nothing: a game set to DXVK has run on
    /// Wine's own Direct3D, which can draw with Vulkan too.
    struct Trace: Equatable, Sendable {
        /// Names of libraries that Wine loaded from the bottle, not its own.
        var native: Set<String> = []
        /// Those that were Wine's own.
        var builtin: Set<String> = []
        /// "v3.0", from DXVK's log.
        var version: String?
        /// Why DXVK turned the graphics driver down, from its log.
        var refusal: String?

        init(_ standardError: String) {
            var error: String?
            for line in standardError.split(whereSeparator: \.isNewline) {
                let line = line.trimmingCharacters(in: .whitespaces)
                if line.contains(":loaddll:"), let start = line.range(of: "Loaded L\"") {
                    // …Loaded L"C:\\windows\\system32\\d3d11.dll" at 00006FFFFD730000: native
                    let path = line[start.upperBound...].prefix { $0 != "\"" }
                    let name = path.split(separator: "\\").last?.lowercased() ?? ""
                    if line.hasSuffix(": native") { native.insert(name) }
                    if line.hasSuffix(": builtin") { builtin.insert(name) }
                } else if line.hasPrefix("info:") {
                    let text = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if text.hasPrefix("DXVK: ") { version = String(text.dropFirst(6)) }
                    if text.hasPrefix("Skipping: ") { refusal = String(text.dropFirst(10)) }
                } else if line.hasPrefix("err:") {
                    // Wine's own errors start with a thread's number.
                    error = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
                }
            }
            refusal = refusal ?? error
        }

        /// The engine test's step about the libraries: a different answer than
        /// passed, or nil when both are DXVK's.
        var problem: (status: CanaryStatus, detail: String)? {
            let needed = ["dxgi.dll", "d3d11.dll"]
            if let wines = needed.first(where: builtin.contains) {
                return (.failed, "Wine's own \(wines) was loaded, not DXVK's")
            }
            if let unknown = needed.first(where: { !native.contains($0) }) {
                return (.inconclusive, "Wine didn't say whose \(unknown) was loaded")
            }
            // Something else's, such as DXMT's, which has the same names.
            return version == nil ? (.failed, "the libraries in the bottle didn't report themselves as DXVK's") : nil
        }
    }
}

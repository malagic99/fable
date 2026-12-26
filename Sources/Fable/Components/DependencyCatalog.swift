import Foundation

/// A runtime a Windows game may need, installable into any bottle.
struct Dependency: Identifiable, Sendable {
    let id: String
    let name: String
    let url: URL
    let kind: RedistInstaller.Kind
    /// Download is a zip containing the actual installer.
    let isZipped: Bool
    /// File whose presence (relative to drive_c) means it's installed.
    let detectionPath: String
    /// Registry key under HKLM whose `Installed` value means it's present,
    /// checked instead of ``detectionPath`` when set.
    ///
    /// Needed wherever Wine ships a builtin of the same name: every prefix has
    /// `system32/msvcp140.dll` from creation, so a file check reports the
    /// Visual C++ runtime as installed on a bottle that has never seen it, and
    /// Fable then skips the install that games are actually asking for. This
    /// key is written only by a real MSI install — and is the same one the
    /// game launchers themselves check.
    var detectionRegistryKey: String?
    /// What the download must pass before it runs inside a bottle.
    let check: DownloadCheck
}

/// How a downloaded installer is checked before Fable runs it.
enum DownloadCheck: Sendable {
    /// For links that always serve the newest build (Microsoft's `aka.ms`),
    /// where no fixed hash can work: the file's Authenticode signature must
    /// cover every byte and chain to the publisher's own root.
    case signedBy(AuthenticodePublisher)
    /// For files that never change.
    case sha256(String)

    func verify(_ file: URL) throws {
        switch self {
        case .signedBy(let publisher): try Authenticode.verify(file, publisher: publisher)
        case .sha256(let expected): try ChecksumVerifier.verify(file, sha256: expected)
        }
    }
}

enum DependencyCatalog {
    static let all: [Dependency] = [
        Dependency(
            id: "vcredist-x64",
            name: "Visual C++ 2015–2022 (64-bit)",
            url: URL(string: "https://aka.ms/vs/17/release/vc_redist.x64.exe")!,
            kind: .vcRedist,
            isZipped: false,
            detectionPath: "windows/system32/msvcp140.dll",
            detectionRegistryKey: #"Software\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"#,
            check: .signedBy(.microsoft)
        ),
        Dependency(
            id: "vcredist-x86",
            name: "Visual C++ 2015–2022 (32-bit)",
            url: URL(string: "https://aka.ms/vs/17/release/vc_redist.x86.exe")!,
            kind: .vcRedist,
            isZipped: false,
            detectionPath: "windows/syswow64/msvcp140.dll",
            detectionRegistryKey: #"Software\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x86"#,
            check: .signedBy(.microsoft)
        ),
        Dependency(
            id: "openal",
            name: "OpenAL audio runtime",
            url: URL(string: "https://openal.org/downloads/oalinst.zip")!,
            kind: .openAL,
            isZipped: true,
            detectionPath: "windows/system32/OpenAL32.dll",
            // Creative's 2009 installer, unchanged since: the oalinst.exe
            // inside still matches its own (long-expired) Creative signature.
            check: .sha256("d165bcb7628fd950d14847585468cc11943b2a1da92a59a839d397c68f9d4b06")
        ),
        Dependency(
            id: "directx-jun2010",
            name: "DirectX 9 runtime (June 2010)",
            url: URL(string: "https://download.microsoft.com/download/8/4/A/84A35BF1-DAFE-4AE8-82AF-AD2AE20B6B14/directx_Jun2010_redist.exe")!,
            kind: .directX,
            isZipped: false,
            detectionPath: "windows/system32/d3dx9_43.dll",
            // Not a hash: Microsoft re-signed this 2010 file (it no longer
            // matches the hash winetricks pins), and could again.
            check: .signedBy(.microsoft)
        ),
    ]
}

/// Downloads and installs catalog dependencies into a bottle.
@MainActor
final class DependencyInstaller: ObservableObject {
    /// Dependency ids currently downloading/installing.
    @Published private(set) var installing: Set<String> = []

    func isInstalled(_ dependency: Dependency, bottle: Bottle, bottleManager: BottleManager) -> Bool {
        Self.isInstalled(dependency, prefix: bottleManager.prefixDirectory(for: bottle))
    }

    nonisolated static func isInstalled(_ dependency: Dependency, prefix: URL) -> Bool {
        if let key = dependency.detectionRegistryKey {
            let registry = prefix.appending(path: "system.reg")
            let text = (try? String(contentsOf: registry, encoding: .utf8)) ?? ""
            return registryReportsInstalled(key, in: text)
        }
        return FileManager.default.fileExists(
            atPath: prefix.appending(path: "drive_c/\(dependency.detectionPath)").path)
    }

    /// True when `key`'s section in a Wine `system.reg` carries
    /// `"Installed"=dword:00000001`. Pure, so the parsing is tested without a
    /// prefix on disk.
    ///
    /// A section runs from its `[key]` line to the next `[`, and the value may
    /// sit anywhere inside it — so a naive "key appears in the file" check
    /// would also match the neighbouring `Installer\UserData` breadcrumbs that
    /// reference the same path as a string.
    nonisolated static func registryReportsInstalled(_ key: String, in registry: String) -> Bool {
        // Windows registry keys are case-insensitive and Wine preserves
        // whatever case wrote them: Microsoft's MSI creates `…\Runtimes\X64`
        // while winetricks' verbs create `…\x64`. Matching exactly would call
        // a real install missing on half the bottles in the wild.
        let wanted = "[\(key)]".lowercased()
        var insideSection = false
        for line in registry.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("[") {
                insideSection = line.lowercased().hasPrefix(wanted)
                continue
            }
            guard insideSection else { continue }
            let normalized = line.replacingOccurrences(of: " ", with: "")
            if normalized.hasPrefix("\"Installed\"=dword:") {
                return normalized.hasSuffix("1") && !normalized.hasSuffix("0000000")
            }
        }
        return false
    }

    func install(
        _ dependency: Dependency,
        bottle: Bottle,
        bottleManager: BottleManager,
        wineManager: WineManager
    ) async throws {
        installing.insert(dependency.id)
        defer { installing.remove(dependency.id) }

        let fm = FileManager.default
        let workDir = AppPaths.downloads.appending(
            path: "dep-\(dependency.id)-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        var installerFile = workDir.appending(path: dependency.url.lastPathComponent)
        try await DownloadManager.download(from: dependency.url, to: installerFile)
        // Checked before anything is unpacked or run.
        let downloaded = installerFile
        try await Task.detached { try dependency.check.verify(downloaded) }.value

        if dependency.isZipped {
            let result = try await ProcessRunner.run(
                URL(filePath: "/usr/bin/ditto"),
                arguments: ["-x", "-k", installerFile.path, workDir.path]
            )
            guard result.succeeded else {
                throw ComponentError.extractionFailed(result.standardError)
            }
            guard let exe = try fm.contentsOfDirectory(at: workDir, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension.lowercased() == "exe" }) else {
                throw ComponentError.extractionFailed("no installer inside \(dependency.url.lastPathComponent)")
            }
            installerFile = exe
        }

        // Checking and unpacking don't notice a cancel, and once started, a
        // Windows installer doesn't either.
        try Task.checkCancellation()
        try await RedistInstaller().install(
            [installerFile],
            bottle: bottle,
            bottleManager: bottleManager,
            wineManager: wineManager
        )
    }
}

import Foundation

/// Finds an Unreal Engine game's user `Engine.ini` inside a bottle's
/// `drive_c`, and decides whether a game is even Unreal. Kept separate from
/// `MemoryDiet` (pure string ops) and takes plain URLs so it tests against a
/// temp directory with no bottle machinery.
///
/// Layout it relies on (verified against real Steam UE installs):
///   <install>/<Project>/Binaries/Win64/<X>-Win64-Shipping.exe   ← UE marker
///   drive_c/users/<user>/AppData/Local/<Project>/Saved/Config/
///       {Windows,WindowsNoEditor}/Engine.ini                    ← the file
enum MemoryDietLocator {
    private static let configPlatforms = ["Windows", "WindowsNoEditor"]  // UE5, UE4

    /// The UE project name (the directory holding `Binaries/Win64/*-Win64-
    /// Shipping.exe`), or nil if this doesn't look like an Unreal game.
    static func unrealProjectName(driveC: URL, executablePath: String) -> String? {
        unrealNames(driveC: driveC, executablePath: executablePath).first
    }

    /// The names the game's folder in LocalAppData can have: the project's
    /// folder, then the `X` of `X-Win64-Shipping.exe`. Empty when it isn't an
    /// Unreal game.
    private static func unrealNames(driveC: URL, executablePath: String) -> [String] {
        let exe = driveC.appending(path: normalizedPath(executablePath))
        // Search the install root — the exe may be a launcher at the top, or
        // the shipping exe itself deeper in. Cap the walk so a huge install
        // never turns this into a disk crawl.
        let installRoot = installRoot(forExe: exe)
        guard let enumerator = FileManager.default.enumerator(
            at: installRoot, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var scanned = 0
        for case let url as URL in enumerator {
            scanned += 1
            if scanned > 6000 { break }  // shipping exe lives near the top
            guard url.lastPathComponent.hasSuffix("-Win64-Shipping.exe") else { continue }
            // …/<Project>/Binaries/Win64/<X>-Win64-Shipping.exe
            let win64 = url.deletingLastPathComponent()          // Win64
            let binaries = win64.deletingLastPathComponent()     // Binaries
            guard binaries.lastPathComponent == "Binaries" else { continue }
            let project = binaries.deletingLastPathComponent()   // <Project>
            let target = String(url.lastPathComponent.dropLast("-Win64-Shipping.exe".count))
            return project.lastPathComponent == target ? [target] : [project.lastPathComponent, target]
        }
        return []
    }

    /// The game's user `Engine.ini`: the existing file if present, else the
    /// path to create (parent `AppData/Local/<Project>` must already exist,
    /// i.e. the game has run once). Returns nil for non-UE games or when no
    /// folder has the game's name: the only other Unreal config in a bottle
    /// is another game's, and was edited as this one's (review 2026-12-22).
    static func engineINI(driveC: URL, executablePath: String) -> URL? {
        let names = unrealNames(driveC: driveC, executablePath: executablePath)
        guard !names.isEmpty else { return nil }
        let usersDir = driveC.appending(path: "users", directoryHint: .isDirectory)
        let users = ((try? FileManager.default.contentsOfDirectory(at: usersDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.hasDirectoryPath && $0.lastPathComponent != "Public" }

        // Exact project match: prefer an existing file; else the create-path
        // if the game's LocalAppData folder exists.
        var createPath: URL?
        for name in names { for user in users {
            let localApp = user.appending(path: "AppData/Local/\(name)", directoryHint: .isDirectory)
            for platform in configPlatforms {
                let ini = localApp.appending(path: "Saved/Config/\(platform)/Engine.ini")
                if FileManager.default.fileExists(atPath: ini.path) { return ini }
            }
            if createPath == nil, FileManager.default.fileExists(atPath: localApp.path) {
                createPath = localApp.appending(path: "Saved/Config/Windows/Engine.ini")
            }
        } }
        return createPath
    }

    // MARK: Helpers

    private static func installRoot(forExe exe: URL) -> URL {
        // If the exe is the shipping exe itself (…/Binaries/Win64/…), the
        // install root is three levels up; otherwise it's the exe's folder.
        let parent = exe.deletingLastPathComponent()
        if parent.lastPathComponent == "Win64",
           parent.deletingLastPathComponent().lastPathComponent == "Binaries" {
            return parent.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        }
        return parent
    }

    /// Windows `\` → `/` so `appending(path:)` builds a real URL.
    private static func normalizedPath(_ p: String) -> String {
        p.replacingOccurrences(of: "\\", with: "/")
    }

}

// MARK: - Disk state (read / toggle)

extension MemoryDietLocator {
    /// The Memory Diet state for a game: whether it's even applicable (a UE
    /// `Engine.ini` was located) and, if so, the pool cap currently applied.
    struct Status: Equatable {
        /// The resolved `Engine.ini` (existing or create-path); nil = not a
        /// UE game / no config location. `isApplicable` keys the UI off this.
        let iniURL: URL?
        /// The pool cap Fable's block currently writes, or nil if not applied.
        let appliedPoolMB: Int?

        var isApplicable: Bool { iniURL != nil }
        var isApplied: Bool { appliedPoolMB != nil }
    }

    static func status(driveC: URL, executablePath: String) -> Status {
        guard let ini = engineINI(driveC: driveC, executablePath: executablePath) else {
            return Status(iniURL: nil, appliedPoolMB: nil)
        }
        let content = (try? IniText(contentsOf: ini))?.text ?? ""
        return Status(iniURL: ini, appliedPoolMB: MemoryDiet.appliedPoolMB(content))
    }

    /// Applies (or removes) the diet by editing the game's `Engine.ini`,
    /// creating the file + parent dirs if needed. Throws if the config
    /// location couldn't be found (non-UE game).
    static func setEnabled(_ on: Bool, driveC: URL, executablePath: String, poolMB: Int) throws {
        guard let ini = engineINI(driveC: driveC, executablePath: executablePath) else {
            throw MemoryDietError.notUnreal
        }
        // Only a missing file counts as empty. One that can't be read is left
        // alone: writing would lose the settings in it (review 2026-12-22).
        var file = try IniText(contentsOf: ini)
        file.text = on ? MemoryDiet.apply(to: file.text, poolMB: poolMB)
                       : MemoryDiet.remove(from: file.text)
        try FileManager.default.createDirectory(
            at: ini.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try file.data().write(to: ini, options: .atomic)
    }
}

/// An `.ini` with the encoding it was saved in, so an edit keeps the rest of
/// the file as it was. Windows editors save UTF-16 and code pages too.
struct IniText {
    var text = ""
    private var encoding = String.Encoding.utf8
    private var mark = Data()

    /// Empty for a file that doesn't exist yet.
    init(contentsOf url: URL) throws {
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return }
        let marks: [([UInt8], String.Encoding)] = [
            ([0xEF, 0xBB, 0xBF], .utf8), ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian),
        ]
        if let (bytes, marked) = marks.first(where: { data.starts(with: $0.0) }) {
            (mark, encoding) = (Data(bytes), marked)
        } else if data.contains(0) {
            throw MemoryDietError.unreadable  // UTF-16 without a mark, or not text
        } else if String(data: data, encoding: .utf8) == nil {
            // Read as Windows' Western code page. If it was another one, the
            // bytes still go back unchanged, which is checked below.
            encoding = .windowsCP1252
        }
        guard let decoded = String(data: data.dropFirst(mark.count), encoding: encoding) else {
            throw MemoryDietError.unreadable
        }
        text = decoded
        guard try self.data() == data else { throw MemoryDietError.unreadable }
    }

    func data() throws -> Data {
        guard let body = text.data(using: encoding) else { throw MemoryDietError.unreadable }
        return mark + body
    }
}

enum MemoryDietError: LocalizedError {
    case notUnreal
    case unreadable
    var errorDescription: String? {
        switch self {
        case .notUnreal: L10n.string("memdiet.error.not_unreal")
        case .unreadable: L10n.string("memdiet.error.unreadable")
        }
    }
}

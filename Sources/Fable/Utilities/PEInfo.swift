import Foundation

/// Minimal PE header inspection — enough to know how to run a binary.
enum PEInfo {
    enum Architecture {
        /// 32-bit (PE32) — crashes Wine's WoW64 in several installer
        /// unpackers; prefer the compatibility runtime.
        case pe32
        /// 64-bit (PE32+).
        case pe64
    }

    static func architecture(of url: URL) -> Architecture? {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 0x1000) else { return nil }
        try? handle.close()
        return architecture(of: head)
    }

    static func architecture(of data: Data) -> Architecture? {
        guard data.count > 0x40, data[data.startIndex] == 0x4D, data[data.startIndex + 1] == 0x5A else {
            return nil
        }
        let peOffset = Int(readU32(data, 0x3C))
        guard peOffset > 0, peOffset + 26 <= data.count,
              readU32(data, peOffset) == 0x0000_4550 else { return nil }

        let magic = readU16(data, peOffset + 24)
        switch magic {
        case 0x10B: return .pe32
        case 0x20B: return .pe64
        default: return nil
        }
    }

    /// True for a 16-bit Windows program ("NE", Windows 3.x era — many
    /// mid-90s setup.exe files). These can't run on Apple Silicon at all:
    /// Wine's 16-bit support needs CPU features Rosetta doesn't provide, and
    /// the program just hangs at 100% CPU with no window.
    static func isSixteenBit(_ data: Data) -> Bool {
        guard data.count > 0x40, data[data.startIndex] == 0x4D, data[data.startIndex + 1] == 0x5A else {
            return false
        }
        let offset = Int(readU32(data, 0x3C))
        guard offset > 0, offset + 2 <= data.count else { return false }
        return data[data.startIndex + offset] == 0x4E && data[data.startIndex + offset + 1] == 0x45
    }

    static func isSixteenBit(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 0x1000) else { return false }
        try? handle.close()
        return isSixteenBit(head)
    }

    /// True for a console program (`IMAGE_SUBSYSTEM_WINDOWS_CUI`, e.g.
    /// cmd.exe). Run like a game — output to a log, no console attached —
    /// it prints its prompt, reads no input, and exits before anything
    /// shows; it needs a console window (`wineconsole`).
    static func isConsoleProgram(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 0x1000) else { return false }
        try? handle.close()
        return subsystem(of: head) == consoleSubsystem
    }

    static let consoleSubsystem: UInt16 = 3

    /// The optional header's Subsystem field (2 = GUI, 3 = console) — at the
    /// same offset in PE32 and PE32+.
    static func subsystem(of data: Data) -> UInt16? {
        guard architecture(of: data) != nil else { return nil }
        let peOffset = Int(readU32(data, 0x3C))
        let field = peOffset + 24 + 68
        guard field + 2 <= data.count else { return nil }
        return readU16(data, field)
    }

    /// The DLL names in the executable's import table, lowercased, in file
    /// order. nil when the file isn't a readable PE or has no import table.
    /// Reads only the headers and the import entries (a 60 MB game exe costs
    /// a few kilobytes), so it's cheap enough to call before a launch.
    static func importedDLLs(of url: URL) -> [String]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return importedDLLs { offset, count in
            guard (try? handle.seek(toOffset: UInt64(offset))) != nil else { return nil }
            return try? handle.read(upToCount: count)
        }
    }

    /// Same as ``importedDLLs(of:)`` over an in-memory image (tests).
    static func importedDLLs(of data: Data) -> [String]? {
        importedDLLs { offset, count in
            guard offset >= 0, offset < data.count else { return nil }
            let start = data.startIndex + offset
            return data.subdata(in: start..<min(start + count, data.endIndex))
        }
    }

    /// Upper bounds that keep a corrupt or hostile header from turning the
    /// walk into a long read: no real game has hundreds of sections or
    /// thousands of imported DLLs.
    private static let maxSections = 96
    private static let maxImports = 1024

    private static func importedDLLs(read: (Int, Int) -> Data?) -> [String]? {
        guard let head = read(0, 0x1000), architecture(of: head) != nil else { return nil }
        let peOffset = Int(readU32(head, 0x3C))
        let sectionCount = Int(readU16(head, peOffset + 6))
        let optionalSize = Int(readU16(head, peOffset + 20))
        let optional = peOffset + 24
        let is64 = readU16(head, optional) == 0x20B
        // Data directory 1 (imports) follows the 16 fixed directories' start.
        let directories = optional + (is64 ? 112 : 96)
        guard sectionCount > 0, sectionCount <= maxSections,
              directories + 16 <= optional + optionalSize else { return nil }
        let importRVA = Int(readU32(head, directories + 8))
        guard importRVA != 0 else { return nil }

        let tableOffset = optional + optionalSize
        guard let table = read(tableOffset, sectionCount * 40), table.count == sectionCount * 40 else { return nil }
        struct Section { let rva, virtualSize, rawSize, rawOffset: Int }
        let sections = (0..<sectionCount).map { i in
            Section(rva: Int(readU32(table, i * 40 + 12)), virtualSize: Int(readU32(table, i * 40 + 8)),
                    rawSize: Int(readU32(table, i * 40 + 16)), rawOffset: Int(readU32(table, i * 40 + 20)))
        }
        func fileOffset(_ rva: Int) -> Int? {
            for s in sections where rva >= s.rva && rva < s.rva + max(s.virtualSize, s.rawSize) {
                return rva - s.rva + s.rawOffset
            }
            return nil
        }

        guard let start = fileOffset(importRVA) else { return nil }
        var names: [String] = []
        for index in 0..<maxImports {
            guard let entry = read(start + index * 20, 20), entry.count == 20 else { break }
            let nameRVA = Int(readU32(entry, 12))
            if nameRVA == 0 { break }  // the all-zero terminator
            guard let nameOffset = fileOffset(nameRVA), let raw = read(nameOffset, 256) else { continue }
            let bytes = raw.prefix { $0 != 0 }
            if let name = String(bytes: bytes, encoding: .ascii), !name.isEmpty {
                names.append(name.lowercased())
            }
        }
        return names
    }

    private static func readU16(_ data: Data, _ offset: Int) -> UInt16 {
        guard offset + 2 <= data.count else { return 0 }
        return UInt16(data[data.startIndex + offset])
            | UInt16(data[data.startIndex + offset + 1]) << 8
    }

    private static func readU32(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        var value: UInt32 = 0
        for i in (0..<4).reversed() {
            value = value << 8 | UInt32(data[data.startIndex + offset + i])
        }
        return value
    }
}

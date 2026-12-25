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
        reading(url) { importedDLLs(read: $0) }
    }

    /// Same as ``importedDLLs(of:)`` over an in-memory image (tests).
    static func importedDLLs(of data: Data) -> [String]? {
        importedDLLs(read: reader(data))
    }

    /// The DLLs the program loads only once it first calls them, lowercased.
    /// Windows keeps these in a table of their own.
    static func delayLoadedDLLs(of url: URL) -> [String] {
        reading(url) { delayLoadedDLLs(read: $0) } ?? []
    }

    static func delayLoadedDLLs(of data: Data) -> [String] {
        delayLoadedDLLs(read: reader(data)) ?? []
    }

    /// The functions the executable imports by name from `dll` (lowercased).
    static func importedFunctions(of url: URL, from dll: String) -> [String] {
        reading(url) { importedFunctions(from: dll, read: $0) } ?? []
    }

    static func importedFunctions(of data: Data, from dll: String) -> [String] {
        importedFunctions(from: dll, read: reader(data)) ?? []
    }

    /// Upper bounds that keep a corrupt or hostile header from turning the
    /// walk into a long read: no real game has hundreds of sections or
    /// thousands of imported DLLs.
    private static let maxSections = 96
    private static let maxImports = 1024
    private static let maxFunctions = 2048

    private typealias Read = (_ offset: Int, _ count: Int) -> Data?

    private static func reading<T>(_ url: URL, _ body: (Read) -> T?) -> T? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return body { offset, count in
            guard offset >= 0, (try? handle.seek(toOffset: UInt64(offset))) != nil else { return nil }
            // Empty past the end of the file; nil only when reading failed.
            do { return try handle.read(upToCount: count) ?? Data() } catch { return nil }
        }
    }

    private static func reader(_ data: Data) -> Read {
        { offset, count in
            guard offset >= 0 else { return nil }
            guard offset < data.count else { return Data() }
            let start = data.startIndex + offset
            return data.subdata(in: start..<min(start + count, data.endIndex))
        }
    }

    /// The parts of the headers the table walks need.
    private struct Layout {
        struct Section { let rva, virtualSize, rawSize, rawOffset: Int }
        let is64: Bool
        let imageBase: Int
        let importRVA: Int
        let delayRVA: Int
        let sections: [Section]

        func fileOffset(_ rva: Int) -> Int? {
            for s in sections where rva >= s.rva && rva < s.rva + max(s.virtualSize, s.rawSize) {
                return rva - s.rva + s.rawOffset
            }
            return nil
        }
    }

    private static func layout(_ read: Read) -> Layout? {
        guard let head = read(0, 0x1000), architecture(of: head) != nil else { return nil }
        let peOffset = Int(readU32(head, 0x3C))
        let sectionCount = Int(readU16(head, peOffset + 6))
        let optionalSize = Int(readU16(head, peOffset + 20))
        let optional = peOffset + 24
        let is64 = readU16(head, optional) == 0x20B
        // Data directory 1 is the imports, 13 the delay-loaded ones.
        let directories = optional + (is64 ? 112 : 96)
        guard sectionCount > 0, sectionCount <= maxSections,
              directories + 16 <= optional + optionalSize else { return nil }
        let hasDelay = directories + 14 * 8 <= optional + optionalSize
        let tableOffset = optional + optionalSize
        guard let table = read(tableOffset, sectionCount * 40), table.count == sectionCount * 40 else { return nil }
        return Layout(
            is64: is64,
            imageBase: is64 ? 0 : Int(readU32(head, optional + 28)),
            importRVA: Int(readU32(head, directories + 8)),
            delayRVA: hasDelay ? Int(readU32(head, directories + 13 * 8)) : 0,
            sections: (0..<sectionCount).map { i in
                .init(rva: Int(readU32(table, i * 40 + 12)), virtualSize: Int(readU32(table, i * 40 + 8)),
                      rawSize: Int(readU32(table, i * 40 + 16)), rawOffset: Int(readU32(table, i * 40 + 20)))
            })
    }

    private static func name(at rva: Int, _ layout: Layout, _ read: Read) -> String? {
        guard let offset = layout.fileOffset(rva), let raw = read(offset, 256),
              let name = String(bytes: raw.prefix { $0 != 0 }, encoding: .ascii), !name.isEmpty else { return nil }
        return name
    }

    private static func importedDLLs(read: Read) -> [String]? {
        guard let layout = layout(read), layout.importRVA != 0,
              let start = layout.fileOffset(layout.importRVA) else { return nil }
        var names: [String] = []
        for index in 0..<maxImports {
            guard let entry = read(start + index * 20, 20), entry.count == 20 else { break }
            let nameRVA = Int(readU32(entry, 12))
            if nameRVA == 0 { break }  // the all-zero terminator
            if let name = name(at: nameRVA, layout, read) { names.append(name.lowercased()) }
        }
        return names
    }

    private static func delayLoadedDLLs(read: Read) -> [String]? {
        guard let layout = layout(read), layout.delayRVA != 0,
              let start = layout.fileOffset(layout.delayRVA) else { return nil }
        var names: [String] = []
        for index in 0..<maxImports {
            guard let entry = read(start + index * 32, 32), entry.count == 32 else { break }
            var nameRVA = Int(readU32(entry, 4))
            if nameRVA == 0 { break }
            // Linkers before 2002 wrote full addresses here.
            if readU32(entry, 0) & 1 == 0 { nameRVA -= layout.imageBase }
            if let name = name(at: nameRVA, layout, read) { names.append(name.lowercased()) }
        }
        return names
    }

    private static func importedFunctions(from dll: String, read: Read) -> [String]? {
        guard let layout = layout(read), layout.importRVA != 0,
              let start = layout.fileOffset(layout.importRVA) else { return nil }
        let size = layout.is64 ? 8 : 4
        var functions: [String] = []
        var slotsLeft = maxFunctions  // for the whole file, not per entry
        for index in 0..<maxImports {
            guard let entry = read(start + index * 20, 20), entry.count == 20 else { break }
            let nameRVA = Int(readU32(entry, 12))
            if nameRVA == 0 { break }
            guard name(at: nameRVA, layout, read)?.lowercased() == dll else { continue }
            // Old linkers left the first table out; the second one then
            // still holds the names.
            let names = Int(readU32(entry, 0)), thunks = names != 0 ? names : Int(readU32(entry, 16))
            guard let table = layout.fileOffset(thunks) else { continue }
            for slot in 0..<slotsLeft {
                slotsLeft -= 1
                guard let value = read(table + slot * size, size), value.count == size else { break }
                let low = readU32(value, 0), high = size == 8 ? readU32(value, 4) : 0
                if low == 0, high == 0 { break }
                let byNumber = (size == 8 ? high : low) & 0x8000_0000 != 0
                // Two bytes of hint come before the name.
                if !byNumber, let function = name(at: Int(low) + 2, layout, read) { functions.append(function) }
            }
        }
        return functions
    }

    /// True for a program made for DOS: it has the DOS header and no Windows
    /// part behind it. Wine can't run these; DOSBox can.
    static func isDOSProgram(_ url: URL) -> Bool {
        reading(url) { isDOSProgram(read: $0) } ?? false
    }

    static func isDOSProgram(_ data: Data) -> Bool { isDOSProgram(read: reader(data)) ?? false }

    private static func isDOSProgram(read: Read) -> Bool? {
        guard let head = read(0, 0x40), head.count == 0x40, readU16(head, 0) == 0x5A4D else { return false }
        let offset = Int(readU32(head, 0x3C))
        // Some packers put the Windows header inside the DOS one, so any
        // offset counts.
        guard offset > 0 else { return true }
        guard let signature = read(offset, 2) else { return false }
        guard signature.count == 2 else { return true }
        // PE is Windows, NE is 16-bit Windows, which has its own answer.
        return ![0x4550, 0x454E].contains(readU16(signature, 0))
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

import Foundation
import Testing
@testable import Fable

/// The engine test for DXVK. Its libraries are files of the bottle, and Wine
/// has some of the same names that draw too, so above all: a run that wasn't
/// on DXVK never passes for one that was.
@Suite("DXVK engine test")
struct DXVKEngineTestTests {
    // MARK: What a run says

    /// Written by the program when every step works.
    private static let healthy = """
        pe=ok bits=64
        dll.d3d12=skipped
        d3d12.device=skipped
        d3d12.queue=skipped
        dll.dxgi=ok path=C:\\windows\\system32\\dxgi.dll
        adapter=ok vendor=0x106b device=0x0000 vram_mb=0 name=Apple M4 Pro
        dll.d3d11=ok path=C:\\windows\\system32\\d3d11.dll
        d3d11.device=ok level=0xb000
        winemetal=failed not loaded
        present=ok
        done
        """
    /// The same on DXVK 3.0, Wine 11.10 and an M4 Pro (2026-12-25).
    private static let refused = """
        pe=ok bits=64
        dll.d3d12=skipped
        d3d12.device=skipped
        d3d12.queue=skipped
        dll.dxgi=ok path=C:\\windows\\system32\\dxgi.dll
        adapter=failed hr=0x80004005
        dll.d3d11=ok path=C:\\windows\\system32\\d3d11.dll
        crash=0xc0000005 stage=d3d11.device
        """
    /// What Wine and DXVK printed in that run.
    private static let refusedErrors = #"""
        00d8:trace:loaddll:build_module Loaded L"C:\\windows\\system32\\winevulkan.dll" at 79900000: builtin
        0024:trace:loaddll:build_module Loaded L"C:\\windows\\system32\\dxgi.dll" at 00006FFFFDE60000: native
        0024:trace:loaddll:build_module Loaded L"C:\\windows\\system32\\winevulkan.dll" at 00006FFFFE810000: builtin
        info:  Game: fable-canary64.exe
        info:  DXVK: v3.0
        info:  Build: x86_64 gcc 16.1.0
        [mvk-info] Created VkInstance for Vulkan version 1.3.334, as requested by app
        info:  Found device: Apple M4 Pro (MoltenVK 0.2.2209)
        info:    Skipping: Device does not support required feature 'geometryShader'
        warn:  DXVK: No adapters found. Please check your device filter settings
        warn:  and Vulkan drivers. A Vulkan 1.3 capable setup is required.
        err:   Failed to initialize DXVK.
        0024:trace:loaddll:free_modref Unloaded module L"C:\\windows\\system32\\winevulkan.dll" : builtin
        0024:trace:loaddll:build_module Loaded L"C:\\windows\\system32\\d3d11.dll" at 00006FFFFD730000: native
        """#
    private static let healthyErrors = refusedErrors.split(separator: "\n")
        .filter { !$0.contains("Skipping") && !$0.hasPrefix("err:") }.joined(separator: "\n")

    private func rungs(_ output: String, _ errors: String) -> [CanaryRung] {
        EngineCanary.rungs(output: output, exit: .exited(0), errorTail: "", backend: .dxvk, dxvk: .init(errors))
    }

    private func result(_ rungs: [CanaryRung], engineKey: String? = "wine=1") -> CanaryResult {
        CanaryResult(backend: .dxvk, engineKey: engineKey, manifestID: nil, date: .now, durationSeconds: 1, rungs: rungs, fableVersion: nil)
    }

    @Test
    func whatWineAndDXVKPrintIsRead() {
        let trace = DXVKManager.Trace(Self.refusedErrors)
        #expect(trace.native == ["dxgi.dll", "d3d11.dll"])
        #expect(trace.builtin == ["winevulkan.dll"])
        #expect(trace.version == "v3.0")
        #expect(trace.refusal == "Device does not support required feature 'geometryShader'")
        #expect(trace.problem == nil)
        // Without a reason of its own, DXVK's last error. Not Wine's.
        let error = DXVKManager.Trace("err:   Failed to initialize DXVK.\n0024:err:module:LdrInitializeThunk failed")
        #expect(error.refusal == "Failed to initialize DXVK.")
    }

    @Test
    func directX12IsNamedAsNotCoveredAndNeverPassed() {
        let found = rungs(Self.healthy, Self.healthyErrors)
        #expect(found.map(\.id) == CanaryRung.ID.allCases)
        #expect(found.map(\.status) == [.passed, .passed, .unsupported, .passed, .passed, .passed])
        #expect(found[1].detail == "DXVK v3.0")
        let result = self.result(found)
        // It keeps nothing from passing, and isn't counted as a passed check.
        #expect(result.provesRuntime)
        #expect(result.judged.count == 5)
        #expect(result.firstProblem == nil)
        #expect(!EngineCanary.unsupportedResult(backend: .dxvk, engineKey: nil).allPassed)
        // For an engine that has it, it does.
        var other = result
        other.backend = .sikarugir
        #expect(!other.allPassed)
    }

    /// The error code is the same for every reason, so DXVK's own words are
    /// what makes the result useful.
    @Test
    func aRefusedDriverSaysWhichFeatureIsMissing() throws {
        let found = rungs(Self.refused, Self.refusedErrors)
        #expect(found.map(\.status) == [.passed, .passed, .unsupported, .failed, .failed, .skipped])
        #expect(found[3].code == StepCode.adapterMissing.rawValue)
        #expect(found[3].detail == "no graphics adapter (error 0x80004005). DXVK says: Device does not support required feature 'geometryShader'")
        #expect(found[4].code == StepCode.runCrashed.rawValue)
        #expect(result(found).firstProblem?.id == .adapter)
    }

    /// Seen on 2026-12-25: with Wine's own libraries every step passes, a
    /// frame included.
    @Test
    func winesOwnDirect3DIsNotDXVK() {
        for library in ["dxgi.dll", "d3d11.dll"] {
            let errors = Self.healthyErrors.split(separator: "\n").map {
                $0.contains(library) ? $0.replacingOccurrences(of: ": native", with: ": builtin") : String($0)
            }.joined(separator: "\n")
            let found = rungs(Self.healthy, errors)
            #expect(found.map(\.status) == [.passed, .failed, .unsupported, .skipped, .skipped, .skipped])
            #expect(found[1].code == StepCode.dllNotDXVK.rawValue)
            #expect(found[1].detail == "Wine's own \(library) was loaded, not DXVK's")
        }
    }

    /// DXMT puts libraries of the same names into a bottle.
    @Test
    func someoneElsesLibrariesAreNotDXVK() {
        let errors = Self.healthyErrors.replacingOccurrences(of: "info:  DXVK: v3.0\n", with: "")
        let found = rungs(Self.healthy, errors)
        #expect(found[1].status == .failed && found[1].code == StepCode.dllNotDXVK.rawValue)
        #expect(!found.dropFirst(2).contains { $0.status == .passed })
    }

    @Test
    func withoutProofNothingIsClaimed() {
        for errors in ["", Self.healthyErrors.replacingOccurrences(of: "loaddll", with: "other")] {
            let found = rungs(Self.healthy, errors)
            #expect(found[1].status == .inconclusive && found[1].code == StepCode.dllNotDXVK.rawValue)
            #expect(!found.dropFirst().contains { $0.status == .passed })
        }
        let untraced = EngineCanary.rungs(output: Self.healthy, exit: .exited(0), errorTail: "", backend: .dxvk)
        #expect(untraced[1].status == .inconclusive)
    }

    @Test
    func aMissingLibraryIsNamedWithoutAReasonThatIsntOne() {
        let output = Self.refused.replacingOccurrences(of: #"dll.d3d11=ok path=C:\windows\system32\d3d11.dll"#, with: "dll.d3d11=failed error=126")
            .replacingOccurrences(of: "crash=0xc0000005 stage=d3d11.device", with: "d3d11.device=skipped\nwinemetal=skipped\npresent=skipped\ndone")
        let found = rungs(output, Self.refusedErrors)
        #expect(found[1].code == StepCode.dllNotLoaded.rawValue)
        #expect(found[1].detail == "d3d11.dll did not load (error 126)")
        #expect(found.map(\.status) == [.passed, .failed, .unsupported, .failed, .skipped, .skipped])
    }

    @Test
    func theLogsAreAskedForOnTopOfWhatIsSet() {
        var environment = [WineEnv.debug: "fixme-all,-msync", "DXVK_LOG_LEVEL": "none"]
        DXVKManager.addTrace(to: &environment)
        #expect(environment == [WineEnv.debug: "fixme-all,-msync,+loaddll", "DXVK_LOG_LEVEL": "info"])
        var none: [String: String] = [:]
        DXVKManager.addTrace(to: &none)
        #expect(none[WineEnv.debug] == "+loaddll")
    }

    // MARK: Moving a bottle

    @Test
    func whatDXVKCantDoOnEitherEngineDoesntHoldABottleBack() {
        let failed = result(rungs(Self.refused, Self.refusedErrors)), passed = result(rungs(Self.healthy, Self.healthyErrors))
        #expect(!EngineCanary.blocksMove(passed, current: nil))
        #expect(!EngineCanary.blocksMove(failed, current: failed))
        // It worked, or stopped elsewhere, or isn't known.
        #expect(EngineCanary.blocksMove(failed, current: passed))
        #expect(EngineCanary.blocksMove(failed, current: nil))
        #expect(EngineCanary.blocksMove(failed, current: result(rungs(Self.healthy, ""))))

        func neverStarted(_ code: StepCode) -> CanaryResult {
            result([CanaryRung(id: .windowsProgram, status: .inconclusive, code: code.rawValue)])
        }
        // No DXVK in the bottle: there is nothing to try again.
        #expect(!EngineCanary.blocksMove(neverStarted(.engineNotInstalled), current: neverStarted(.engineNotInstalled)))
        #expect(EngineCanary.blocksMove(neverStarted(.runTimedOut), current: neverStarted(.runTimedOut)))
        // Any other engine is judged alone.
        var other = failed
        other.backend = .sikarugir11
        #expect(EngineCanary.blocksMove(other, current: other))
    }

    // MARK: Which DXVK

    /// Long enough to be read as a library. Wine's own say so.
    static func library(_ name: String, wines: Bool = false) -> Data {
        Data("MZ".utf8) + Data(repeating: 0, count: 62) + Data("\(wines ? "Wine builtin DLL" : "") \(name)".utf8)
    }

    /// A drive C with these in system32.
    private func bottle(_ libraries: [String], wines: [String] = [], in root: URL) throws -> URL {
        let driveC = root.appending(path: "\(UUID().uuidString)/prefix/drive_c", directoryHint: .isDirectory)
        let folder = driveC.appending(path: "windows/system32")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in libraries + wines {
            let file = folder.appending(path: "\(name).dll")
            try Self.library(name, wines: wines.contains(name)).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_780_000_000)], ofItemAtPath: file.path)
        }
        return driveC
    }

    private func withFolder<T>(_ work: (URL) throws -> T) throws -> T {
        let root = FileManager.default.temporaryDirectory.appending(path: "FableDXVK-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        return try work(root)
    }

    @Test
    func aResultIsFiledUnderTheDXVKThatWasTested() throws {
        try withFolder { root in
            func key(_ driveC: URL, _ backend: GraphicsBackend = .dxvk) -> String? {
                EngineCanary.testedKey(engineKey: "wine=1", backend: backend, driveC: driveC)
            }
            let one = try bottle(DXVKManager.installedDLLs, in: root), same = try bottle(DXVKManager.installedDLLs, in: root)
            let first = try #require(key(one))
            #expect(first.hasPrefix("wine=1,dxvk="))
            #expect(key(same) == first)
            // Another version, or another program's library over it.
            try Data(Self.library("d3d11") + Data("newer".utf8)).write(to: same.appending(path: "windows/system32/d3d11.dll"))
            #expect(key(same) != nil && key(same) != first)
            // Wine's own don't make a bottle one with DXVK.
            #expect(key(try bottle([], wines: DXVKManager.installedDLLs, in: root)) == nil)
            #expect(key(root) == nil)
            // Only DXVK is in the bottle.
            #expect(key(one, .sikarugir) == "wine=1")
            #expect(EngineCanary.testedKey(engineKey: nil, backend: .dxvk, driveC: one) == nil)
        }
    }

    @Test
    func onlyDXVKsOwnLibrariesAreCopied() throws {
        try withFolder { root in
            let from = try bottle(["dxgi", "d3d11", "xinput1_3"], wines: ["d3d9"], in: root)
            let to = root.appending(path: "drive_c", directoryHint: .isDirectory)
            try DXVKManager.Libraries(inBottle: from).stage(into: to)
            #expect(try FileManager.default.contentsOfDirectory(atPath: to.appending(path: "windows/system32").path).sorted() == ["d3d11.dll", "dxgi.dll"])
        }
    }

    /// The label on a game goes by the DXVK in its own bottle.
    @Test @MainActor
    func aGamesLabelGoesByTheDXVKInItsBottle() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "FableDXVK-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        var bottle = Bottle(name: "B", graphicsBackend: .dxvk)
        bottle.runtime = BottleRuntime(pins: ["wine": "1"])
        let system32 = root.appending(path: "\(bottle.id.uuidString)/prefix/drive_c/windows/system32")
        try FileManager.default.createDirectory(at: system32, withIntermediateDirectories: true)
        try Self.library("d3d11").write(to: system32.appending(path: "d3d11.dll"))

        let tested = EngineCanary.testedKey(
            engineKey: "wine=1", backend: .dxvk, driveC: root.appending(path: "\(bottle.id.uuidString)/prefix/drive_c"))
        let results = [CanaryStore.key(backend: .dxvk, engineKey: tested):
            result(rungs(Self.healthy, Self.healthyErrors), engineKey: tested)]
        func assessment() -> GameConfidence.Assessment {
            GameConfidence.assessment(
                Game(name: "Nobody's Game", executablePath: "nobody.exe"), in: bottle, recipes: UserRecipeStore(directory: root),
                quirks: QuirkService(), bottles: root,
                engineTest: { results[CanaryStore.key(backend: $0, engineKey: $1)] })
        }
        #expect(assessment().confidence == .engineChecked)
        try Self.library("d3d11, another one").write(to: system32.appending(path: "d3d11.dll"))
        #expect(assessment().confidence == .unknown)
    }

    // MARK: In a lab

    private func makeArchive(_ version: String, in place: LabPlace, files: [String] = ["x64/d3d11.dll", "x64/dxgi.dll", "x32/d3d11.dll"]) async throws {
        for file in files {
            let url = place.folder.appending(path: "unpacked/dxvk-\(version)/\(file)")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.library(file).write(to: url)
        }
        let cache = place.real.appending(path: "Components/winetricks-cache/dxvk")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let packed = try await ProcessRunner.run(URL(filePath: "/usr/bin/tar"), arguments: [
            "-czf", cache.appending(path: "dxvk-\(version).tar.gz").path, "-C", place.folder.appending(path: "unpacked").path, "dxvk-\(version)",
        ])
        try #require(packed.succeeded)
    }

    /// What winetricks downloaded for a bottle is the DXVK that Fable has.
    @Test
    func aLabGetsTheDXVKThatWinetricksDownloaded() async throws {
        let place = try LabPlace()
        try await makeArchive("3.0", in: place)
        try place.write("no archive", "\(LabPlace.components)/winetricks-cache/dxvk/dxvk-notes.txt")
        let lab = try await place.makeLab(["dxvk"])
        #expect(try Lab.finishedVersions(of: "dxvk", in: lab.data).map(\.version) == ["3.0"])
        #expect(place.exists("the lab/data/Components/dxvk/3.0/x64/d3d11.dll"))
        #expect(try lab.record().engines["dxvk"]?["3.0"]?.filesID != nil)
        #expect(try lab.files(of: "dxvk", "3.0").entries.count == 3)
        // None is no reason to go without a lab.
        let other = try LabPlace()
        #expect(try await other.makeLab(["dxvk"]).record().engines.isEmpty)
    }

    @Test
    func aDamagedDownloadMakesNoLab() async throws {
        let place = try LabPlace()
        try place.write("cut short", "\(LabPlace.components)/winetricks-cache/dxvk/dxvk-3.0.tar.gz")
        await #expect(throws: CommandMode.Problem.self) { try await place.makeLab(["dxvk"]) }
        #expect(!place.exists("the lab"))
        // Unless nobody asked for DXVK by name: the engines are worth a lab.
        try place.addEngines()
        let lab = try await place.makeLab(["gptk", "dxvk"], optional: ["dxvk"])
        #expect(try lab.record().engines.keys.sorted() == ["gptk"])
        #expect(try Lab.finishedVersions(of: "dxvk", in: lab.data).isEmpty)

        let other = try LabPlace()
        try await makeArchive("3.0", in: other, files: ["readme.txt"])
        await #expect(throws: CommandMode.Problem.self) { try await other.makeLab(["dxvk"]) }
        #expect(!other.exists("the lab"))
    }
}

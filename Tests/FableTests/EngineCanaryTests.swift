import Foundation
import Testing
@testable import Fable

/// v1.3: the validation ladder. These lock how a run's output becomes rungs —
/// above all that nothing unproven is ever reported as passed.
@Suite("Engine canary")
struct EngineCanaryTests {

    /// What the program wrote on a real Sikarugir Wine 10 engine (M4 Pro).
    private let healthy = """
    fable-canary 1
    pe=ok bits=64
    dll.d3d12=ok path=C:\\windows\\system32\\d3d12.dll
    d3d12.device=ok
    d3d12.queue=ok
    dll.dxgi=ok path=C:\\windows\\system32\\dxgi.dll
    adapter=ok vendor=0x1002 device=0x66af vram_mb=18186 name=AMD Compatibility Mode
    dll.d3d11=ok path=C:\\windows\\system32\\d3d11.dll
    d3d11.device=ok level=0xb000
    present=ok
    done
    """

    private func statuses(_ rungs: [CanaryRung]) -> [CanaryStatus] { rungs.map(\.status) }

    @Test
    func aHealthyEnginePassesEveryRung() {
        let rungs = EngineCanary.rungs(output: healthy, exit: .exited(0), errorTail: "")
        #expect(rungs.map(\.id) == CanaryRung.ID.allCases)
        #expect(statuses(rungs) == [.passed, .passed, .passed, .passed, .passed, .passed])
        #expect(rungs.first { $0.id == .adapter }?.detail == "AMD Compatibility Mode")
    }

    /// The real failure seen with the renderer removed: the engine asserted
    /// and hung while loading d3d12.dll, after writing only the first lines.
    @Test
    func aHangStopsAtTheRungInProgressAndSkipsTheRest() {
        let partial = "fable-canary 1\npe=ok bits=64\n"
        let rungs = EngineCanary.rungs(
            output: partial, exit: .timedOut,
            errorTail: "Assertion failed: (GFXTHandle && \"Failed to dlopen D3DMetal\")")
        #expect(statuses(rungs) == [.passed, .failed, .skipped, .skipped, .skipped, .skipped])
        #expect(rungs[1].detail?.contains("Failed to dlopen D3DMetal") == true)
    }

    @Test
    func skippedIsNeverPassed() {
        let partial = "fable-canary 1\npe=ok bits=64\n"
        let result = CanaryResult(
            backend: .sikarugir, engineKey: nil, manifestID: nil, date: .now, durationSeconds: 1,
            rungs: EngineCanary.rungs(output: partial, exit: .timedOut, errorTail: ""), fableVersion: nil)
        #expect(!result.allPassed)
        #expect(result.hasFailure)
        #expect(result.firstProblem?.id == .rendererLoads)
        // An engine that can't be tested claims nothing either.
        let unsupported = EngineCanary.unsupportedResult(backend: .crossover, engineKey: nil)
        #expect(!unsupported.allPassed)
        #expect(!unsupported.hasFailure)
        #expect(CanaryResult(backend: .sikarugir, engineKey: nil, manifestID: nil, date: .now,
                             durationSeconds: 0, rungs: [], fableVersion: nil).allPassed == false)
    }

    @Test
    func aFailedDeviceIsReportedWithItsErrorAndLaterRungsStillRun() {
        let output = healthy
            .replacingOccurrences(of: "d3d12.device=ok", with: "d3d12.device=failed hr=0x887a0004")
            .replacingOccurrences(of: "d3d12.queue=ok", with: "d3d12.queue=skipped")
        let rungs = EngineCanary.rungs(output: output, exit: .exited(0), errorTail: "")
        #expect(statuses(rungs) == [.passed, .passed, .failed, .passed, .passed, .passed])
        #expect(rungs[2].detail == "no D3D12 device (error 0x887a0004)")
    }

    @Test
    func aMissingDLLFailsLoadingAndItsDeviceRungIsSkipped() {
        let output = """
        fable-canary 1
        pe=ok bits=64
        dll.d3d12=failed error=126
        d3d12.device=skipped
        d3d12.queue=skipped
        dll.dxgi=ok path=C:\\windows\\system32\\dxgi.dll
        adapter=ok vendor=0x1 device=0x2 vram_mb=1 name=Some Adapter
        dll.d3d11=ok path=x
        d3d11.device=ok level=0xb000
        present=ok
        done
        """
        let rungs = EngineCanary.rungs(output: output, exit: .exited(0), errorTail: "")
        #expect(statuses(rungs) == [.passed, .failed, .skipped, .passed, .passed, .passed])
        #expect(rungs[1].detail == "d3d12.dll did not load (error 126)")
    }

    @Test
    func aCrashNamesItselfAndNothingAfterItCounts() {
        let output = "fable-canary 1\npe=ok bits=64\ndll.d3d12=ok path=x\ncrash=0xc0000005 stage=d3d12.device\n"
        let rungs = EngineCanary.rungs(output: output, exit: .exited(3), errorTail: "")
        #expect(statuses(rungs) == [.passed, .failed, .skipped, .skipped, .skipped, .skipped])
        // dll.dxgi was never reached, so loading didn't finish: that is where it stopped.
        #expect(rungs[1].detail == "crashed (0xc0000005)")
    }

    @Test
    func wineNotStartingFailsTheFirstRung() {
        let rungs = EngineCanary.rungs(output: "", exit: .exited(1), errorTail: "dyld: Library not loaded: @rpath/libinotify.0.dylib")
        #expect(statuses(rungs) == [.failed, .skipped, .skipped, .skipped, .skipped, .skipped])
        #expect(rungs[0].detail?.contains("libinotify") == true)
        let noStart = EngineCanary.rungs(output: "", exit: .couldNotStart("Bad CPU type in executable"), errorTail: "")
        #expect(noStart[0].detail == "Bad CPU type in executable")
        // The Mac's problem, or nobody's: no verdict on the engine.
        #expect(statuses(noStart) == [.inconclusive, .skipped, .skipped, .skipped, .skipped, .skipped])
        let busy = EngineCanary.rungs(output: "", exit: .timedOut, errorTail: "")
        #expect(statuses(busy) == [.inconclusive, .skipped, .skipped, .skipped, .skipped, .skipped])
    }

    @Test
    func aRunThatFinishedWithoutReportingARungIsInconclusiveNotPassed() {
        let output = "fable-canary 1\npe=ok bits=64\ndone\n"
        let rungs = EngineCanary.rungs(output: output, exit: .exited(0), errorTail: "")
        #expect(statuses(rungs) == [.passed, .inconclusive, .inconclusive, .inconclusive, .inconclusive, .inconclusive])
    }

    @Test
    func theErrorTailPrefersTheTellingLine() {
        let stderr = """
        Assertion failed: (GFXTHandle && "Failed to dlopen D3DMetal"), function D3DRMDispatch_Init_block_invoke
        [mvk-info] Created VkInstance for Vulkan version 1.0.334
        \tVK_KHR_get_physical_device_properties2 v2
        """
        #expect(EngineCanary.errorTail(of: stderr).hasPrefix("Assertion failed"))
        #expect(EngineCanary.errorTail(of: "one\ntwo\n") == "two")
        #expect(EngineCanary.errorTail(of: "") == "")
    }

    @Test
    func onlyEnginesFableCanExerciseAreTested() {
        #expect(EngineCanary.supports(.sikarugir))
        #expect(EngineCanary.supports(.sikarugir11))
        #expect(EngineCanary.supports(.gptk))
        // Held back: a DXMT bottle runs Wine's own Direct3D, which isn't
        // what the DXMT test checks.
        #expect(EngineCanary.supports(.dxmt) == !DXMTManager.isHeldBack)
        #expect(EngineCanary.programArguments(for: .dxmt) == ["no-d3d12"])
        #expect(EngineCanary.programArguments(for: .sikarugir).isEmpty)
        #expect(EngineCanary.supports(.dxvk))
        #expect(EngineCanary.programArguments(for: .dxvk) == ["no-d3d12"])
        // Wine's own Direct3D, and someone else's install.
        #expect(!EngineCanary.supports(.crossover))
        #expect(!EngineCanary.supports(.off))
    }

    // MARK: DXMT

    /// DXMT's run: no D3D12, and the D3D11 device comes with DXMT's Metal
    /// bridge in the process.
    private let dxmtHealthy = """
    fable-canary 1
    pe=ok bits=64
    dll.d3d12=skipped
    d3d12.device=skipped
    d3d12.queue=skipped
    dll.dxgi=ok path=C:\\windows\\system32\\dxgi.dll
    adapter=ok vendor=0x106b device=0x0000 vram_mb=0 name=Apple M4 Pro
    dll.d3d11=ok path=C:\\windows\\system32\\d3d11.dll
    d3d11.device=ok level=0xb000
    winemetal=ok
    present=ok
    done
    """

    @Test
    func dxmtIsJudgedWithoutADirect3D12Rung() {
        let rungs = EngineCanary.rungs(output: dxmtHealthy, exit: .exited(0), errorTail: "", backend: .dxmt)
        #expect(rungs.map(\.id) == [.windowsProgram, .rendererLoads, .adapter, .direct3D11, .present])
        #expect(statuses(rungs) == [.passed, .passed, .passed, .passed, .passed])
        let result = CanaryResult(
            backend: .dxmt, engineKey: nil, manifestID: nil, date: .now, durationSeconds: 3,
            rungs: rungs, fableVersion: nil)
        #expect(result.allPassed)
        #expect(EngineCanary.unsupportedResult(backend: .dxmt, engineKey: nil).rungs.count == 5)
    }

    /// The bug v1.3.11 fixed: a D3D11 device was created, but by Wine's own
    /// d3d11, so DXMT never ran. That is a failure, not a pass.
    @Test
    func aDeviceFromWinesOwnD3D11FailsTheDXMTRung() {
        let wined3d = dxmtHealthy.replacingOccurrences(of: "winemetal=ok", with: "winemetal=failed not loaded")
        let rungs = EngineCanary.rungs(output: wined3d, exit: .exited(0), errorTail: "", backend: .dxmt)
        #expect(statuses(rungs) == [.passed, .passed, .passed, .failed, .passed])
        #expect(rungs[3].detail?.contains("not DXMT") == true)
        // Other backends don't ask for DXMT's bridge.
        #expect(statuses(EngineCanary.rungs(output: healthy, exit: .exited(0), errorTail: "")).allSatisfy { $0 == .passed })
    }

    /// An old program that never writes the winemetal line can't pass DXMT.
    @Test
    func aDXMTRunWithoutTheBridgeFactIsNotPassed() {
        let old = dxmtHealthy.replacingOccurrences(of: "winemetal=ok\n", with: "")
        let rungs = EngineCanary.rungs(output: old, exit: .exited(0), errorTail: "", backend: .dxmt)
        #expect(rungs.first { $0.id == .direct3D11 }?.status == .inconclusive)
    }

    /// What DXMT did on Wine 11.10 (v1.3.11/12): a device, then an abort when
    /// the first swap chain asked Wine for the window. The run stops inside
    /// the window rung, so that rung fails and the device rungs still pass.
    @Test
    func aRendererThatCannotReachAWindowFailsThePresentRung() {
        let aborted = dxmtHealthy.replacingOccurrences(of: "present=ok\ndone", with: "")
        let rungs = EngineCanary.rungs(
            output: aborted, exit: .exited(134),
            errorTail: "err:   Failed to create metal view, it seems like your Wine has no exported symbols needed by DXMT.",
            backend: .dxmt)
        #expect(statuses(rungs) == [.passed, .passed, .passed, .passed, .failed])
        #expect(rungs.last?.detail?.contains("Failed to create metal view") == true)
        let result = CanaryResult(
            backend: .dxmt, engineKey: nil, manifestID: nil, date: .now, durationSeconds: 3,
            rungs: rungs, fableVersion: nil)
        #expect(result.hasFailure)
        #expect(result.firstProblem?.id == .present)
        // A reported failure names the step, with its error.
        let failed = healthy.replacingOccurrences(of: "present=ok", with: "present=failed hr=0x887a0001")
        #expect(EngineCanary.rungs(output: failed, exit: .exited(0), errorTail: "").last?.detail
                == "no frame could be shown in a window (error 0x887a0001)")
    }

    // MARK: Codes

    /// Every line of the test program that can report a failure has a code of
    /// its own, so nothing has to be read from the wording.
    @Test
    func everyFailureTheProgramReportsHasACode() throws {
        let expected: [(line: String, rung: CanaryRung.ID, code: StepCode)] = [
            ("dll.d3d12", .rendererLoads, .dllNotLoaded), ("dll.dxgi", .rendererLoads, .dllNotLoaded),
            ("dll.d3d11", .rendererLoads, .dllNotLoaded),
            ("d3d12.device", .direct3D12, .d3d12Failed), ("d3d12.queue", .direct3D12, .d3d12Failed),
            ("adapter", .adapter, .adapterMissing), ("d3d11.device", .direct3D11, .d3d11Failed),
            ("winemetal", .direct3D11, .d3d11NotDXMT), ("present", .present, .presentFailed),
        ]
        for (key, id, code) in expected {
            let backend: GraphicsBackend = key == "winemetal" ? .dxmt : .sikarugir
            var lines = (backend == .dxmt ? dxmtHealthy : healthy).components(separatedBy: "\n")
            let index = try #require(lines.firstIndex { $0.hasPrefix(key + "=") }, "\(key)")
            lines[index] = "\(key)=failed error=1"
            let rungs = EngineCanary.rungs(
                output: lines.joined(separator: "\n"), exit: .exited(0), errorTail: "", backend: backend)
            #expect(rungs.filter { $0.code != nil }.map(\.id) == [id])
            #expect(rungs.first { $0.id == id }?.code == code.rawValue)
        }
        // The ones its source writes out in full.
        let source = try String(contentsOf: URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "canary/fable-canary.c"), encoding: .utf8)
        let reported = Set(source.matches(of: /say\("([a-z0-9.]+)=failed/).map { String($0.1) })
        #expect(!reported.isEmpty && reported.isSubset(of: expected.map(\.line)))
    }

    @Test
    func aRunThatStoppedEarlySaysHow() {
        let partial = "fable-canary 1\npe=ok bits=64\n"
        func code(_ output: String, _ exit: EngineCanary.Exit) -> String? {
            EngineCanary.rungs(output: output, exit: exit, errorTail: "").first { $0.status != .passed }?.code
        }
        #expect(code(partial + "crash=0xc0000005 stage=dll.d3d12\n", .exited(3)) == "run.crashed")
        #expect(code(partial, .timedOut) == "run.timedOut")
        #expect(code(partial, .exited(1)) == "run.endedEarly")
        #expect(code(partial + "done\n", .exited(0)) == "run.endedEarly")
        #expect(code("", .couldNotStart("no")) == "run.couldNotStart")
        // Passed and never reached steps have none.
        let rungs = EngineCanary.rungs(output: partial, exit: .timedOut, errorTail: "")
        #expect(rungs.filter { $0.code != nil }.count == 1)
    }

    /// Saved by Fable 1.4.5, before steps had codes.
    @Test
    func olderResultsStillLoad() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "fable-canary-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("""
            {"sikarugir|sikarugir=A": {"schemaVersion": 1, "backend": "sikarugir", "engineKey": "sikarugir=A",
             "date": "2026-12-23T10:00:00Z", "durationSeconds": 8, "fableVersion": "1.4.5",
             "rungs": [{"id": "windowsProgram", "status": "passed"},
                       {"id": "present", "status": "failed", "detail": "no frame"}]}}
            """.utf8).write(to: file)
        let result = CanaryStore.latest(backend: .sikarugir, engineKey: "sikarugir=A", from: file)
        #expect(result?.firstProblem == CanaryRung(id: .present, status: .failed, detail: "no frame"))
    }

    @Test
    func resultsAreStoredPerEngineAndBackend() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "fable-canary-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        func result(_ key: String, passed: Bool) -> CanaryResult {
            CanaryResult(
                backend: .sikarugir, engineKey: key, manifestID: "abc",
                date: Date(timeIntervalSince1970: 1_800_000_000), durationSeconds: 8,
                rungs: [CanaryRung(id: .windowsProgram, status: passed ? .passed : .failed, detail: nil)],
                fableVersion: "1.3.0")
        }
        CanaryStore.save(result("sikarugir=A", passed: true), to: file)
        CanaryStore.save(result("sikarugir=B", passed: false), to: file)
        #expect(CanaryStore.latest(backend: .sikarugir, engineKey: "sikarugir=A", from: file)?.allPassed == true)
        #expect(CanaryStore.latest(backend: .sikarugir, engineKey: "sikarugir=B", from: file)?.hasFailure == true)
        // A result for one engine says nothing about another, or another backend.
        #expect(CanaryStore.latest(backend: .sikarugir, engineKey: "sikarugir=C", from: file) == nil)
        #expect(CanaryStore.latest(backend: .sikarugir11, engineKey: "sikarugir=A", from: file) == nil)
        // A run that never started leaves the result there is.
        var neverStarted = result("sikarugir=A", passed: false)
        neverStarted.rungs[0].status = .inconclusive
        CanaryStore.save(neverStarted, to: file)
        #expect(CanaryStore.latest(backend: .sikarugir, engineKey: "sikarugir=A", from: file)?.allPassed == true)
        // A newer run replaces the older one for the same engine.
        CanaryStore.save(result("sikarugir=A", passed: false), to: file)
        #expect(CanaryStore.latest(backend: .sikarugir, engineKey: "sikarugir=A", from: file)?.hasFailure == true)
    }

    @Test
    func everyStatusAndRungHasWording() {
        for status in [CanaryStatus.passed, .failed, .skipped, .unsupported, .inconclusive] {
            #expect(!status.label.hasPrefix("canary."))
        }
        for id in CanaryRung.ID.allCases {
            #expect(!CanaryRung(id: id, status: .passed, detail: nil).lineText.hasPrefix("canary."))
        }
        let passed = CanaryResult(
            backend: .sikarugir, engineKey: nil, manifestID: nil, date: .now, durationSeconds: 8,
            rungs: EngineCanary.rungs(output: healthy, exit: .exited(0), errorTail: ""), fableVersion: nil)
        #expect(!passed.summaryText.contains("%"))
        #expect(!EngineCanary.unsupportedResult(backend: .crossover, engineKey: nil).summaryText.contains("%"))
    }

    /// The canary programs are committed binaries. They may only change
    /// together with canary/SHA256SUMS, which `scripts/build-canary.sh`
    /// prints — so a changed program is always visible beside its source.
    @Test
    func theShippedProgramsMatchTheirRecordedChecksums() throws {
        let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sums = try String(contentsOf: repo.appending(path: "canary/SHA256SUMS"), encoding: .utf8)
        var checked = 0
        for line in sums.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2 else { continue }
            let file = repo.appending(path: "Sources/Fable/Resources/canary/\(parts[1])")
            #expect(try RuntimeIntegrity.sha256(ofFileAt: file.path) == String(parts[0]), "\(parts[1]) changed without SHA256SUMS")
            checked += 1
        }
        #expect(checked == 3)
        #expect(EngineBenchmark.program != nil)
        #expect(EngineCanary.program != nil)
    }
}

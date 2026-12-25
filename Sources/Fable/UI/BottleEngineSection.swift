import SwiftUI

/// The bottle page's "Engine" section: which engine versions this bottle is
/// pinned to, moving it to a newer one when one is installed, and undoing
/// that (or any other one-way change) from its restore point. See
/// `BottleRuntime` and `RestorePoint`.
struct BottleEngineSection: View {
    let bottle: Bottle
    /// True while a game runs in this bottle: moving then would clone a live prefix.
    let isBusy: Bool

    @EnvironmentObject private var bottleManager: BottleManager
    @EnvironmentObject private var componentManager: ComponentManager
    @EnvironmentObject private var toastCenter: ToastCenter
    @EnvironmentObject private var gameLauncher: GameLauncher

    @State private var isConfirmingMove = false
    @State private var isConfirmingUndo = false
    @State private var isConfirmingDelete = false
    @State private var isChecking = false
    /// One line per engine from the last check, nil before the first.
    @State private var checkResults: [RuntimeIntegrity.CheckLine]?
    @State private var isTesting = false
    /// The latest engine test for this bottle's engine: run now, or stored.
    @State private var canary: CanaryResult?
    @State private var isBenchmarking = false
    /// The latest benchmark of this bottle's engine: run now, or stored.
    @State private var benchmark: BenchmarkResult?

    private var isRestoring: Bool { bottleManager.undoingBottles.contains(bottle.id) }
    private var runtime: BottleRuntime? { bottle.runtime }
    private var updates: [EngineInventory.Update] {
        EngineInventory.updates(for: bottle, componentManager: componentManager)
    }

    var body: some View {
        Section {
            if let runtime, !runtime.pins.isEmpty {
                ForEach(runtime.pins.keys.sorted(), id: \.self) { id in
                    LabeledContent(Self.displayName(for: id)) {
                        Text(Self.displayVersion(runtime.pins[id] ?? "", for: id))
                            .monospacedDigit()
                    }
                }
            } else {
                Text("Not recorded yet — the next launch records the engine this bottle runs on.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Toggle("Always Use the Newest Engine", isOn: Binding(
                get: { runtime?.policy == .followNewest },
                set: { followNewest in
                    var next = runtime ?? BottleRuntime()
                    next.policy = followNewest ? .followNewest : .pinned
                    do {
                        try bottleManager.setRuntime(next, for: bottle.id)
                    } catch {
                        toastCenter.error(error.localizedDescription)
                    }
                }
            ))
            .help("Off keeps this bottle on the engine it was set up with until you move it. On moves it to every engine update automatically — the old behavior.")

            if !updates.isEmpty {
                ForEach(updates, id: \.self) { update in
                    Text(L10n.string(
                        "engine.update_available",
                        Self.displayName(for: update.componentID),
                        Self.displayVersion(update.pinned, for: update.componentID),
                        Self.displayVersion(update.newest, for: update.componentID)
                    ))
                    .font(.callout)
                }
                Button("Move to Newer Engine…") { isConfirmingMove = true }
                    .disabled(isBusy || bottle.status != .ready || isChecking)
            }

            if bottleManager.unfinishedUndos.contains(bottle.id) {
                Text(bottleManager.unfinishedUndo(of: bottle).localizedDescription).font(.callout)
            } else if let point = bottleManager.restorePoint(for: bottle.id) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(Self.restoreLine(point), systemImage: "clock.arrow.circlepath")
                        .font(.callout)
                    HStack {
                        Button(L10n.string("restore.undo_button")) { isConfirmingUndo = true }
                            .disabled(isBusy || isRestoring || bottle.status != .ready
                                      || bottleManager.exportingBottles.contains(bottle.id))
                        // The only way back after a one-way move: ask first.
                        Button(L10n.string("restore.delete_button"), role: .destructive) { isConfirmingDelete = true }
                            .disabled(isRestoring)
                        if isRestoring { ProgressView().controlSize(.small) }
                    }
                    Text(L10n.string("restore.footer"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .confirmationDialog(
                    L10n.string("restore.undo.title", bottle.name),
                    isPresented: $isConfirmingUndo
                ) {
                    Button(L10n.string("restore.undo.confirm"), role: .destructive) { undo() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(Self.undoMessage(point, current: bottle))
                }
                .confirmationDialog(
                    L10n.string("restore.delete.title", bottle.name),
                    isPresented: $isConfirmingDelete
                ) {
                    Button(L10n.string("restore.delete.confirm"), role: .destructive) { deleteRestorePoint() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(L10n.string(point.reason.isOneWay ? "restore.delete.message_one_way" : "restore.delete.message"))
                }
            } else if bottleManager.hasDamagedRestorePoint(bottle.id) {
                Text(L10n.string("restore.damaged")).font(.callout)
                // Its games and saves may still be in there: ask first.
                Button(L10n.string("restore.delete_button"), role: .destructive) { isConfirmingDelete = true }
                    .confirmationDialog(
                        L10n.string("restore.delete.title", bottle.name),
                        isPresented: $isConfirmingDelete
                    ) {
                        Button(L10n.string("restore.delete.confirm"), role: .destructive) { deleteRestorePoint() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(L10n.string("restore.delete.message"))
                    }
            }

            HStack {
                Button("Check Engine Files") { check() }
                    .disabled(isChecking)
                    .help("Compares every file of this bottle's engine with the record Fable made when it set the engine up.")
                if isChecking { ProgressView().controlSize(.small) }
            }
            HStack {
                Button("Test Engine") { test() }
                    .disabled(isTesting || isChecking || isBenchmarking)
                    .help("Runs a small test program on this bottle's engine in a throwaway bottle of its own. A small window flashes up for a moment. Your bottle is not touched.")
                if isTesting {
                    ProgressView().controlSize(.small)
                    Text(L10n.string("canary.running")).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let canary {
                CanaryResultView(result: canary)
            }
            HStack {
                Button("Benchmark Engine") { runBenchmark() }
                    .disabled(isBenchmarking || isTesting || isChecking)
                    .help("Times a fixed test scene on this bottle's engine in a throwaway bottle of its own. A small window opens for a few seconds. Your bottle is not touched.")
                if isBenchmarking {
                    ProgressView().controlSize(.small)
                    Text(L10n.string("bench.running")).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let benchmark {
                BenchmarkResultView(result: benchmark)
            }
            if let checkResults {
                ForEach(checkResults, id: \.self) { line in
                    VStack(alignment: .leading, spacing: 3) {
                        Label(line.summary, systemImage: line.symbol)
                            .foregroundStyle(line.isProblem ? .orange : .primary)
                        if let detail = line.detail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .font(.callout)
                }
            }
        } header: {
            Text("Engine")
        } footer: {
            Text("Engine updates don't change a bottle that already works. Moving saves a restore point first, unless there is still one from before an earlier move: Wine upgrades a bottle one way.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task(id: testedKey) {
            let engineKey = bottle.runtime?.engineKey(for: bottle.graphicsBackend)
            canary = CanaryStore.latest(backend: bottle.graphicsBackend, engineKey: testedKey)
            benchmark = BenchmarkStore.latest(backend: bottle.graphicsBackend, engineKey: engineKey)
        }
        .confirmationDialog(
            L10n.string("engine.move.title", bottle.name),
            isPresented: $isConfirmingMove
        ) {
            Button("Move to Newer Engine") { move() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(moveMessage)
        }
    }

    /// What this bottle's engine test is filed under.
    private var testedKey: String? {
        EngineCanary.testedKey(
            engineKey: bottle.runtime?.engineKey(for: bottle.graphicsBackend), backend: bottle.graphicsBackend,
            driveC: bottleManager.driveCDirectory(for: bottle))
    }

    /// What moving does and, when the restore point holds what the last undo
    /// put aside, that it goes. Confirming agrees to both.
    private var moveMessage: String {
        Self.moveMessage(point: bottleManager.restorePoint(for: bottle.id), loss: bottleManager.undoneStateLoss(for: bottle.id))
    }

    static func moveMessage(point: RestorePoint?, loss: RestorePointError?) -> String {
        if let point, point.reason.isOneWay {
            // Why a newer Fable saved it isn't known here.
            let key = if case .other = point.reason { "engine.restore_point.unknown_message" } else { "engine.restore_point.kept_message" }
            return L10n.string(key, day(point))
        }
        let message = L10n.string("engine.restore_point.message")
        guard let loss = loss?.errorDescription else { return message }
        return message + "\n\n" + loss
    }

    /// After a move. `kept`: the restore point it left as it was, when it saved
    /// no new one.
    static func movedMessage(_ name: String, kept: RestorePoint?) -> String {
        guard let kept else { return L10n.string("engine.moved_restore_point", name) }
        return L10n.string("engine.moved_kept_point", name, day(kept))
    }

    /// "Restore point: before switching from Sikarugir to DXMT, 30 Nov 2026".
    static func restoreLine(_ point: RestorePoint) -> String {
        L10n.string("restore.row", reasonText(point.reason), point.date.formatted(date: .abbreviated, time: .shortened))
    }

    private static func day(_ point: RestorePoint) -> String { point.date.formatted(date: .abbreviated, time: .shortened) }

    static func reasonText(_ reason: RestorePoint.Reason) -> String {
        switch reason {
        case .engineMove: L10n.string("restore.reason.engine_move")
        case .backendSwitch(let from, let to): L10n.string("restore.reason.backend_switch", from.shortName, to.shortName)
        case .dxvkInstall: L10n.string("restore.reason.dxvk_install")
        case .undo: L10n.string("restore.reason.undo")
        case .other: L10n.string("restore.reason.other")
        }
    }

    /// What undoing does, and which games it takes away.
    static func undoMessage(_ point: RestorePoint, current: Bottle) -> String {
        var text = L10n.string("restore.undo.message", point.date.formatted(date: .abbreviated, time: .shortened))
        let lost = RestorePoints.gamesLost(current: current, restoring: point)
        if !lost.isEmpty {
            text += "\n\n" + L10n.string("restore.undo.lost", lost.map(\.name).joined(separator: ", "))
        }
        return text
    }

    private func undo() {
        Task {
            do {
                let restored = try await gameLauncher.undoToRestorePoint(in: bottle)
                toastCenter.success(L10n.string(
                    "restore.undone", bottle.name, restored.date.formatted(date: .abbreviated, time: .shortened)))
            } catch {
                toastCenter.error(error.localizedDescription)
            }
        }
    }

    private func deleteRestorePoint() {
        do {
            try bottleManager.deleteRestorePoint(bottle.id)
            toastCenter.success(L10n.string("restore.deleted", bottle.name))
        } catch {
            toastCenter.error(error.localizedDescription)
        }
    }

    /// False, with the reason shown, when the bottle's own engine isn't there.
    private func ownEngineCanBeTested() -> Bool {
        do { try gameLauncher.refuseTestOfAnotherEngine(in: bottle) } catch {
            toastCenter.error(error.localizedDescription)
            return false
        }
        return true
    }

    private func test() {
        guard ownEngineCanBeTested() else { return }
        isTesting = true
        Task {
            canary = await gameLauncher.runCanary(backend: bottle.graphicsBackend, pins: bottle.enginePins, in: bottle)
            isTesting = false
        }
    }

    private func runBenchmark() {
        guard ownEngineCanBeTested() else { return }
        isBenchmarking = true
        Task {
            benchmark = await gameLauncher.runBenchmark(backend: bottle.graphicsBackend, pins: bottle.enginePins)
            isBenchmarking = false
        }
    }

    /// The engine directories this bottle runs on, under its own pins.
    private func engineRoots() -> [(id: String, root: URL?)] {
        EnginePins.$current.withValue(bottle.enginePins) {
            bottle.graphicsBackend.engineComponentIDs.map { ($0, componentManager.installedDirectory(for: $0)) }
        }
    }

    private func check() {
        let targets = engineRoots()
        isChecking = true
        Task {
            let lines = await Task.detached(priority: .userInitiated) {
                targets.map { RuntimeIntegrity.checkLine(componentID: $0.id, root: $0.root) }
            }.value
            checkResults = lines
            isChecking = false
        }
    }

    /// Moves the bottle, after checking that the engines it would move to
    /// are intact. A damaged engine blocks the move — never a bottle that is
    /// already working where it is.
    private func move() {
        // Before the tests, which take a while.
        do { try bottleManager.refuseWhileRestorePointIsDamaged(bottle.id) } catch {
            toastCenter.error(error.localizedDescription)
            return
        }
        let targets = updates.map { ($0.componentID, componentManager.newestInstalledDirectory(for: $0.componentID)) }
        isChecking = true
        Task {
            let lines = await Task.detached(priority: .userInitiated) {
                targets.map { RuntimeIntegrity.checkLine(componentID: $0.0, root: $0.1) }
            }.value
            isChecking = false
            if lines.contains(where: \.isProblem) {
                checkResults = lines
                toastCenter.error(L10n.string("integrity.move_blocked"))
                return
            }
            // Then prove the newer engine works on this Mac before the bottle
            // depends on it. A failure blocks, and so does a test that never
            // started: it can be tried again. An engine that can't be tested
            // this way is not held back for it.
            var newestPins = bottle.enginePins
            for update in updates { newestPins[update.componentID] = update.newest }
            isTesting = true
            let trial = await gameLauncher.runCanary(backend: bottle.graphicsBackend, pins: newestPins, in: bottle)
            var current: CanaryResult?
            // Without the bottle's own engine this would only test the newer
            // one again, and seem to clear it.
            if bottle.graphicsBackend == .dxvk, EngineCanary.blocksMove(trial, current: nil),
               (try? gameLauncher.refuseTestOfAnotherEngine(in: bottle)) != nil {
                current = await gameLauncher.runCanary(backend: bottle.graphicsBackend, pins: bottle.enginePins, in: bottle)
            }
            isTesting = false
            if EngineCanary.blocksMove(trial, current: current) {
                canary = trial
                toastCenter.error(L10n.string(trial.hasFailure ? "canary.move_blocked" : "canary.move_untested"))
                return
            }
            do {
                try await gameLauncher.stopWine(in: bottle)
                let saved = try bottleManager.moveToNewestEngines(bottle.id, replacingUndo: true)
                toastCenter.success(Self.movedMessage(
                    bottle.name, kept: saved ? nil : bottleManager.restorePoint(for: bottle.id)))
            } catch {
                toastCenter.error(error.localizedDescription)
            }
        }
    }

    // MARK: Labels

    static func displayName(for componentID: String) -> String {
        BottleRuntime.displayName(forComponent: componentID)
    }

    static func displayVersion(_ raw: String, for componentID: String) -> String {
        BottleRuntime.displayVersion(raw, forComponent: componentID)
    }
}

/// The engine test's summary and its rungs.
private struct CanaryResultView: View {
    let result: CanaryResult

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(result.summaryText)
                .foregroundStyle(result.hasFailure ? Color.orange : Color.primary)
            ForEach(result.rungs, id: \.self) { rung in
                Label {
                    Text(rung.lineText)
                } icon: {
                    Image(systemName: rung.status.symbol)
                        .foregroundStyle(rung.status.tint)
                }
                .font(.caption)
            }
        }
        .font(.callout)
    }
}

/// The benchmark's numbers, how they compare with other engines measured on
/// this Mac, and what they don't say.
private struct BenchmarkResultView: View {
    let result: BenchmarkResult

    private var comparisons: [String] {
        result.comparisonLines(with: BenchmarkStore.others(than: result))
    }

    private var caveat: String {
        L10n.string("bench.caveat", result.date.formatted(date: .abbreviated, time: .shortened))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(result.displayLines, id: \.self) { line in
                Text(line)
                    .foregroundStyle(result.failure == nil ? Color.primary : Color.orange)
            }
            ForEach(comparisons, id: \.self) { line in
                Text(line)
            }
            Text(caveat)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .font(.callout)
    }
}

/// Components tab section: engine versions on disk that no bottle is pinned
/// to and that aren't current. Nothing is removed without the button.
struct UnusedEnginesSection: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var componentManager: ComponentManager
    @EnvironmentObject private var bottleManager: BottleManager
    @EnvironmentObject private var toastCenter: ToastCenter

    @State private var unused: [EngineInventory.Unused] = []
    @State private var totalBytes: Int64 = 0
    @State private var isConfirming = false

    var body: some View {
        Group {
            if !unused.isEmpty {
                Section {
                    ForEach(unused, id: \.self) { item in
                        LabeledContent(BottleEngineSection.displayName(for: item.componentID)) {
                            Text(BottleEngineSection.displayVersion(item.version, for: item.componentID))
                                .monospacedDigit()
                        }
                    }
                    Button("Remove Unused Engines…", role: .destructive) { isConfirming = true }
                } header: {
                    Text("Unused Engine Versions")
                } footer: {
                    Text(L10n.string(
                        "engine.unused.footer",
                        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .confirmationDialog(
                    L10n.string("engine.unused.confirm", unused.count as CVarArg),
                    isPresented: $isConfirming
                ) {
                    Button("Remove", role: .destructive) { remove() }
                    Button("Cancel", role: .cancel) {}
                }
            }
        }
        .task(id: bottleManager.bottles.map(\.runtime)) { await refresh() }
    }

    private var catalogVersions: [String: String] {
        appState.versionCatalog.components.mapValues(\.version)
    }

    private func refresh() async {
        let found = EngineInventory.unusedVersions(
            bottleManager: bottleManager, componentManager: componentManager, keep: catalogVersions)
        let dirs = found.map(\.directory)
        let bytes = await Task.detached {
            dirs.reduce(Int64(0)) { $0 + EngineInventory.diskSize(of: $1) }
        }.value
        unused = found
        totalBytes = bytes
    }

    private func remove() {
        Task {
            let (removed, failed) = await EngineInventory.removeUnusedVersions(
                bottleManager: bottleManager, componentManager: componentManager, keep: catalogVersions)
            if failed.isEmpty {
                toastCenter.success(L10n.string("engine.unused.removed", removed.count))
            } else {
                toastCenter.error(L10n.string("engine.unused.failed", failed.joined(separator: ", ")))
            }
            await refresh()
        }
    }
}

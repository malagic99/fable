import SwiftUI

/// Components tab: install state, versions, and updates for the runtime
/// pieces (Wine, DXMT).
struct ComponentsView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var componentManager: ComponentManager
    @EnvironmentObject private var updateManager: UpdateManager
    @EnvironmentObject private var dxmtManager: DXMTManager
    @EnvironmentObject private var gptkManager: GPTKManager
    @EnvironmentObject private var wineManager: WineManager
    @EnvironmentObject private var bottleManager: BottleManager
    @EnvironmentObject private var toastCenter: ToastCenter

    var body: some View {
        Form {
            Section {
                ComponentRow(
                    id: WineManager.componentID,
                    fallback: appState.versionCatalog.wine
                )
                ComponentRow(
                    id: DXMTManager.componentID,
                    fallback: appState.versionCatalog.dxmt
                )
                ComponentRow(
                    id: GPTKManager.componentID,
                    fallback: appState.versionCatalog.components[GPTKManager.componentID]
                )
                if gptkManager.isInstalled {
                    GPTKOverlayRow()
                }
                ComponentRow(
                    id: WinetricksManager.componentID,
                    fallback: appState.versionCatalog.components[WinetricksManager.componentID]
                )
            } header: {
                HStack {
                    Text("Runtime Components")
                    Spacer()
                    // In the header, not a .toolbar: toolbar items conjure a
                    // titlebar band above the Gamer top bar (the tab-wedge bug).
                    Button {
                        Task { await updateManager.checkForUpdates() }
                    } label: {
                        Group {
                            if updateManager.isChecking {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("Check for Updates", systemImage: "arrow.triangle.2.circlepath")
                                    .labelStyle(.iconOnly)
                            }
                        }
                        // Icon-only and unpadded, the target was the glyph
                        // itself — about 14pt to aim at. The padding is inside
                        // the label so it grows the hit area rather than just
                        // spacing the button out from the header.
                        .padding(5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .disabled(updateManager.isChecking)
                    .help("Check GitHub for newer component releases")
                }
            } footer: {
                if let lastChecked = updateManager.lastChecked {
                    Text(L10n.string("components.last_checked", lastChecked.formatted(date: .omitted, time: .shortened)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            UnusedEnginesSection()

            if let error = updateManager.lastError {
                Section {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .fableThemedFormBackground()
        // Same readable cap as Settings.
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
    }
}

/// Sub-row under the GPTK component: shows the active D3DMetal build and
/// imports a newer one from Apple's Game Porting Toolkit dmg.
private struct GPTKOverlayRow: View {
    @EnvironmentObject private var gptkManager: GPTKManager
    @EnvironmentObject private var sikarugirManager: SikarugirManager
    @EnvironmentObject private var toastCenter: ToastCenter

    @State private var isImporting = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("D3DMetal")
                    .font(.callout)
                Text(gptkManager.d3dMetalVersionNote ?? L10n.string("components.d3dmetal.as_shipped"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                // The overlaid renderer and the Wine carrying it were already
                // both on screen; this is the consequence of the two together.
                if gptkManager.hasStrandedModernOverlay {
                    // Nothing to pair up when Sikarugir brings GPTK 4 itself.
                    Label(L10n.string(sikarugirManager.shipsGPTK4 ? "components.d3dmetal.stranded_overlay_included" : "components.d3dmetal.stranded_overlay"),
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.top, 2)
                }
            }
            Spacer()
            if isImporting {
                ProgressView().controlSize(.small)
            } else {
                Button("Update from Apple GPTK dmg…") { importFromDMG() }
                    .controlSize(.small)
                    .help("Overlay newer D3DMetal libraries from a downloaded Game Porting Toolkit disk image")
            }
        }
        .padding(.leading, 16)
    }

    private func importFromDMG() {
        let panel = NSOpenPanel()
        panel.title = "Choose Apple's Game Porting Toolkit disk image"
        panel.allowedContentTypes = [.diskImage]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let dmg = panel.url else { return }

        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let label = dmg.deletingPathExtension().lastPathComponent
                try await gptkManager.overlayEvaluationLibraries(fromDMG: dmg, versionLabel: label)
                toastCenter.success(L10n.string("toast.d3dmetal.updated", dmg.lastPathComponent))
            } catch {
                toastCenter.error(error.localizedDescription)
            }
        }
    }
}

/// One component's row: versions, live install state, install/update.
private struct ComponentRow: View {
    let id: String
    let fallback: VersionCatalog.Component?

    @EnvironmentObject private var componentManager: ComponentManager
    @EnvironmentObject private var updateManager: UpdateManager
    @EnvironmentObject private var dxmtManager: DXMTManager
    @EnvironmentObject private var wineManager: WineManager
    @EnvironmentObject private var winetricksManager: WinetricksManager
    @EnvironmentObject private var bottleManager: BottleManager
    @EnvironmentObject private var toastCenter: ToastCenter

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(fallback?.name ?? id)
                    .font(.headline)
                subtitle
            }
            Spacer()
            trailing
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var subtitle: some View {
        switch componentManager.state(of: id) {
        case .downloading(let progress):
            ProgressView(value: progress.fraction)
                .frame(maxWidth: 220)
        case .verifying:
            Text("Verifying download…").font(.caption).foregroundStyle(.secondary)
        case .extracting:
            Text("Extracting…").font(.caption).foregroundStyle(.secondary)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
        case .installed, .notInstalled:
            Text(versionText)
                .font(.caption)
                .foregroundStyle(.secondary)
            // Newer than the version this Fable was made and tested with.
            if updateManager.available[id] != nil {
                Text(L10n.string("components.update_untested"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var versionText: String {
        if let installed = updateManager.installedVersion(of: id) {
            if let update = updateManager.available[id] {
                return "\(installed) installed — \(update.version) available"
            }
            return "\(installed) installed"
        }
        return "Not installed"
    }

    @ViewBuilder
    private var trailing: some View {
        switch componentManager.state(of: id) {
        case .downloading, .verifying, .extracting:
            EmptyView()
        default:
            if let update = updateManager.available[id] {
                Button("Update to \(update.version)") { install(update) }
                    .buttonStyle(.borderedProminent)
            } else if updateManager.installedVersion(of: id) == nil, let fallback {
                Button("Install \(fallback.version)") { install(fallback) }
            } else {
                Label("Up to date", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .labelStyle(.titleAndIcon)
                    .font(.callout)
            }
        }
    }

    private func install(_ component: VersionCatalog.Component) {
        Task {
            do {
                // Winetricks is a single shell script, not a tarball —
                // its manager bypasses ComponentManager's tar pipeline.
                if id == WinetricksManager.componentID {
                    try await winetricksManager.ensureInstalled()
                } else {
                    try await updateManager.install(component, id: id)
                }
                // Updated DXMT DLLs must be re-copied into bottles that
                // use it. The next launch does it for one in use now.
                if id == DXMTManager.componentID {
                    for bottle in bottleManager.bottles where bottle.graphicsBackend == .dxmt && !bottleManager.isHeld(bottle.id) {
                        try dxmtManager.enable(
                            in: bottle, bottleManager: bottleManager, wineManager: wineManager
                        )
                    }
                }
                toastCenter.success(L10n.string("toast.component.installed", component.name, component.version))
            } catch {
                toastCenter.error(error.localizedDescription)
            }
        }
    }
}

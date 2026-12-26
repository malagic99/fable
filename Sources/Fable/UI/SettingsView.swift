import SwiftUI

/// Settings, grouped by intent (UI review P2):
/// Appearance (how Fable looks) · Library (how games are described) ·
/// Defaults (what new bottles get) · Advanced (storage + escape hatches) ·
/// About (version + update).
struct SettingsView: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case appearance, library, defaults, advanced, about
        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .appearance: "Appearance"
            case .library: "Library"
            case .defaults: "Defaults"
            case .advanced: "Advanced"
            case .about: "About"
            }
        }

        var symbol: String {
            switch self {
            case .appearance: "paintbrush"
            case .library: "square.grid.2x2"
            case .defaults: "slider.horizontal.3"
            case .advanced: "wrench.and.screwdriver"
            case .about: "info.circle"
            }
        }
    }

    @State private var tab: Tab = .appearance

    var body: some View {
        // An in-content strip, not a native TabView: TabView promotes its
        // tabs into the window titlebar, which floats them ABOVE the Gamer
        // top bar that logically contains them.
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Tab.allCases) { item in
                    PillTabButton(title: item.title, symbol: item.symbol,
                                  isActive: tab == item) { tab = item }
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()

            Group {
                switch tab {
                case .appearance: AppearanceSettingsTab()
                case .library: LibrarySettingsTab()
                case .defaults: DefaultsSettingsTab()
                case .advanced: AdvancedSettingsTab()
                case .about: AboutTab()
                }
            }
            // Readable line lengths: cap the forms and center them instead
            // of stretching label–value rows across the whole window.
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Appearance

private struct AppearanceSettingsTab: View {
    @EnvironmentObject private var settingsManager: SettingsManager
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var toastCenter: ToastCenter
    @State private var isOfferingRelaunch = false

    var body: some View {
        Form {
            Section {
                Picker("Style", selection: $settingsManager.settings.interfaceStyle) {
                    ForEach(InterfaceStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("Advanced Mode", isOn: $settingsManager.settings.advancedMode)

                Picker("Language", selection: Binding(
                    get: { settingsManager.settings.language },
                    set: { applyLanguage($0) }
                )) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.displayName).tag(language)
                    }
                }
            } header: {
                Text("Interface")
            } footer: {
                Text("Gamer puts your games up front as a cover wall; Classic is the bottles-first utility. Advanced Mode reveals the backend, performance, and storage panels on bottle pages. A language change applies on the next launch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Appearance", selection: $settingsManager.settings.appearance) {
                    ForEach(AppAppearance.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Theme", selection: Binding(
                    get: { settingsManager.settings.activeThemeID },
                    set: { applyTheme(id: $0) }
                )) {
                    ForEach(themeStore.skins) { skin in
                        Text(skin.name).tag(skin.id)
                    }
                }

                LabeledContent("Theme Files") {
                    HStack(spacing: 8) {
                        Button("Import…") { importTheme() }
                            .controlSize(.small)
                        Button("Export Current…") { exportTheme() }
                            .controlSize(.small)
                    }
                }

                LabeledContent("Background") {
                    HStack(spacing: 8) {
                        if settingsManager.settings.customBackgroundPath != nil {
                            Button("Clear") { settingsManager.settings.customBackgroundPath = nil }
                                .controlSize(.small)
                        }
                        Button("Choose Image…") { pickBackground() }
                            .controlSize(.small)
                    }
                }
            } header: {
                Text("Themes")
            } footer: {
                Text("Themes recolor Fable's accent, gradient, and window wash, and travel as .fableskin files you can share. A custom background image sits behind the whole window.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fableThemedFormBackground()
        .confirmationDialog(
            "Restart Fable to switch language?",
            isPresented: $isOfferingRelaunch
        ) {
            Button("Relaunch Now") { relaunch() }
            Button("Later", role: .cancel) {}
        } message: {
            Text("The language applies the next time Fable starts.")
        }
    }

    private func applyLanguage(_ language: AppLanguage) {
        settingsManager.settings.language = language
        language.apply()
        isOfferingRelaunch = true
    }

    /// Relaunch so the AppleLanguages override takes effect.
    private func relaunch() {
        AppDelegate.opensAgain = true
        // Not from a block on the main queue: while Fable waits for running
        // work to stop, that queue has to go on.
        Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { _ in
            MainActor.assumeIsolated {
                NSApp.terminate(nil)
                // Still here: macOS refused, because a dialog is open. A later
                // quit is only a quit.
                AppDelegate.opensAgain = false
            }
        }
    }

    private func applyTheme(id: String) {
        settingsManager.settings.activeThemeID = id
        // A theme carries a suggested appearance — apply it (still overridable).
        if let suggested = themeStore.skin(id: id).suggestedAppearance {
            settingsManager.settings.appearance = suggested
        }
    }

    private func importTheme() {
        guard let url = FilePicker.chooseFile(extension: "fableskin") else { return }
        do {
            let skin = try themeStore.importSkin(from: url)
            applyTheme(id: skin.id)
            toastCenter.success(L10n.string("toast.theme.imported", skin.name))
        } catch {
            toastCenter.error(L10n.string("toast.theme.import_failed"))
        }
    }

    private func exportTheme() {
        let skin = themeStore.skin(id: settingsManager.settings.activeThemeID)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(skin.name).fableskin"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try themeStore.exportData(for: skin).write(to: url, options: .atomic)
        } catch {
            toastCenter.error(L10n.string("toast.theme.export_failed"))
        }
    }

    private func pickBackground() {
        guard let url = FilePicker.chooseImage() else { return }
        do {
            settingsManager.settings.customBackgroundPath = try themeStore.storeCustomBackground(from: url)
        } catch {
            toastCenter.error(L10n.string("toast.theme.image_failed"))
        }
    }
}

// MARK: - Library

private struct LibrarySettingsTab: View {
    @EnvironmentObject private var settingsManager: SettingsManager
    @EnvironmentObject private var userRecipeStore: UserRecipeStore
    @EnvironmentObject private var toastCenter: ToastCenter
    @EnvironmentObject private var steamOwnedStore: SteamOwnedStore
    @State private var isShowingSteamOwnedSetup = false

    var body: some View {
        Form {
            Section {
                Toggle("Look Up Compatibility Online (ProtonDB)", isOn: $settingsManager.settings.onlineCompatibilityLookups)
                LabeledContent("Shared Recipes") {
                    HStack(spacing: 8) {
                        if !userRecipeStore.recipes.isEmpty {
                            Text(L10n.string("recipes.imported_count", String(userRecipeStore.recipes.count)))
                                .foregroundStyle(.secondary)
                        }
                        Button("Import Recipe…") { importRecipe() }
                            .controlSize(.small)
                    }
                }
            } header: {
                Text("Compatibility")
            } footer: {
                Text("Off by default. When on, Fable sends a game's Steam app ID to ProtonDB for its community rating. The built-in anti-cheat list (from AreWeAntiCheatYet) works offline either way.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Add Steam Games Automatically", isOn: $settingsManager.settings.autoAddSteamGames)
            } header: {
                Text("Steam")
            } footer: {
                Text("When Steam finishes installing a game in a bottle, Fable adds it to your games. It reads Steam's own files on this Mac and uses the program Steam itself would start.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Games You Own on Steam") {
                    HStack(spacing: 8) {
                        if steamOwnedStore.hasKey {
                            Label("Key in Keychain", systemImage: "lock.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button(steamOwnedStore.hasKey ? L10n.string("steam_owned.manage") : L10n.string("steam_owned.set_up")) {
                            isShowingSteamOwnedSetup = true
                        }
                        .controlSize(.small)
                    }
                }
                Toggle("Show Owned Games on the Wall", isOn: $settingsManager.settings.steamOwnedEnabled)
                    .disabled(steamOwnedStore.lastFetched == nil)
            } header: {
                Text("Steam Library")
            } footer: {
                Text("Off by default. Uses your own Steam Web API key, kept in the macOS Keychain. Fable contacts Steam when you press Fetch, and when a Steam account it hasn’t listed yet, or a different active account, signs in on this Mac. It sends your key and SteamIDs to Valve and nowhere else.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .sheet(isPresented: $isShowingSteamOwnedSetup) {
                SteamOwnedSetupView()
            }

            Section {
                Toggle("Fetch Cover Art Online", isOn: $settingsManager.settings.onlineArtwork)
                SecureField("SteamGridDB API Key (optional)", text: $settingsManager.settings.steamGridDBKey)
                    .textFieldStyle(.roundedBorder)
            } header: {
                Text("Artwork")
            } footer: {
                Text("Covers come from Steam's public CDN, cached after one fetch. Add a free SteamGridDB key for titles Steam doesn't carry. Off stops cover downloads; the update check in About has its own switch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fableThemedFormBackground()
    }

    private func importRecipe() {
        guard let url = FilePicker.chooseFile(extension: "fablerecipe") else { return }
        do {
            let recipe = try userRecipeStore.importRecipe(from: url)
            toastCenter.success(L10n.string("toast.recipe.imported", recipe.name))
        } catch {
            toastCenter.error(L10n.string("toast.recipe.import_failed"))
        }
    }
}

// MARK: - Defaults (everything a NEW bottle starts with — one home)

private struct DefaultsSettingsTab: View {
    @EnvironmentObject private var settingsManager: SettingsManager

    var body: some View {
        Form {
            Section {
                Picker("Windows Version", selection: $settingsManager.settings.defaultWindowsVersion) {
                    ForEach(WindowsVersion.allCases) { version in
                        Text(version.displayName).tag(version)
                    }
                }
                Toggle("Enable DXMT (DirectX 11 via Metal)", isOn: $settingsManager.settings.defaultDXMTEnabled)

                Picker("Frame Rate Cap", selection: Binding(
                    get: { settingsManager.settings.defaultDXMTConfig.maxFrameRate ?? 0 },
                    set: { settingsManager.settings.defaultDXMTConfig.maxFrameRate = $0 == 0 ? nil : $0 }
                )) {
                    Text("Uncapped").tag(0)
                    Text("120 fps").tag(120)
                    Text("60 fps").tag(60)
                    Text("30 fps").tag(30)
                }

                Picker("DXMT Log Level", selection: $settingsManager.settings.defaultDXMTConfig.logLevel) {
                    ForEach(DXMTConfig.LogLevel.allCases) { level in
                        Text(level.rawValue.capitalized).tag(level)
                    }
                }
            } header: {
                Text("New Bottle Defaults")
            } footer: {
                Text("Applied when a bottle is created. Existing bottles keep their own settings — change those on the bottle's page.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fableThemedFormBackground()
    }
}

// MARK: - Advanced

private struct AdvancedSettingsTab: View {
    @EnvironmentObject private var shaderCacheStore: ShaderCacheStore
    @EnvironmentObject private var onboardingState: OnboardingState
    @EnvironmentObject private var toastCenter: ToastCenter
    @EnvironmentObject private var settingsManager: SettingsManager
    @EnvironmentObject private var sikarugirManager: SikarugirManager

    @State private var isSwappingD3DMetal = false

    /// Only offer the pairing when a GPTK 4 framework is actually on the Mac —
    /// GPTK 3's is too old, and the toggle would just throw.
    private var gptk4Available: Bool { sikarugirManager.gptk4Framework() != nil }
    /// Newer engines bring GPTK 4's D3DMetal themselves: nothing to switch on.
    private var nothingToSwap: Bool {
        sikarugirManager.shipsGPTK4 && !settingsManager.settings.sikarugirUsesGPTK4D3DMetal
    }

    private func applyD3DMetalSource(_ useGPTK4: Bool) {
        let source: SikarugirManager.D3DMetalSource = useGPTK4 ? .gptk4 : .sikarugir
        sikarugirManager.preferredD3DMetalSource = source
        isSwappingD3DMetal = true
        Task {
            defer { isSwappingD3DMetal = false }
            do {
                try await sikarugirManager.setD3DMetalSource(source)
                toastCenter.success(useGPTK4
                    ? "Sikarugir now uses GPTK 4's D3DMetal. Relaunch any running game."
                    : "Sikarugir restored to its own D3DMetal.")
            } catch {
                // Put the switch back where it was — the swap didn't happen.
                settingsManager.settings.sikarugirUsesGPTK4D3DMetal = !useGPTK4
                sikarugirManager.preferredD3DMetalSource = useGPTK4 ? .sikarugir : .gptk4
                toastCenter.error(error.localizedDescription)
            }
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Use GPTK 4's D3DMetal with Sikarugir",
                       isOn: Binding(
                        get: { settingsManager.settings.sikarugirUsesGPTK4D3DMetal },
                        set: { newValue in
                            settingsManager.settings.sikarugirUsesGPTK4D3DMetal = newValue
                            applyD3DMetalSource(newValue)
                        }))
                .disabled(!gptk4Available || nothingToSwap || isSwappingD3DMetal)
            } header: {
                Text("Experimental")
            } footer: {
                Text(sikarugirManager.shipsGPTK4
                     ? L10n.string("settings.gptk4.already_included")
                     : gptk4Available
                     ? "Apple's Game Porting Toolkit 4 has a newer D3DMetal than older Sikarugir engines, but ties it to a Wine too old for modern games. This pairs GPTK 4's renderer with Sikarugir's Wine. It isn't tested the way the stock pairing is. If a game starts misbehaving, turn this off: Sikarugir's own renderer is kept and restored."
                     : "Needs Game Porting Toolkit 4 installed. GPTK 3's renderer is too old to pair with Sikarugir's Wine, so this stays off.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Legacy Wine 10 Engine Setup", isOn: Binding(
                    get: { settingsManager.settings.legacyWine10EngineSetup },
                    set: { newValue in
                        settingsManager.settings.legacyWine10EngineSetup = newValue
                        sikarugirManager.useLegacySetup = newValue
                    }))
            } header: {
                Text("Legacy")
            } footer: {
                Text("Since v1.3.5 Fable sets up the Sikarugir Wine 10 engine with the same code as its other engines, which keeps working when Sikarugir changes its template's layout. Turn this on to go back to the earlier setup if a game misbehaves after an engine update. It applies the next time an engine is set up; engines already on your Mac aren't changed. This switch will go away in a later release.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Saved Shaders",
                               value: shaderCacheStore.localBytes > 0 ? BottleDiskUsage.formatted(shaderCacheStore.localBytes) : "—")
                if let external = shaderCacheStore.externalLocation {
                    LabeledContent("Offloaded To") {
                        Text(external.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                    Button("Bring Shaders Back to Mac") {
                        Task {
                            switch await shaderCacheStore.bringBack() {
                            case .done: toastCenter.success(L10n.string("shaders.restored"))
                            case .failed: toastCenter.error(L10n.string("shaders.restore_failed"))
                            case .cacheInUse: toastCenter.error(L10n.string("shaders.restore_in_use"))
                            }
                        }
                    }
                    .disabled(shaderCacheStore.isWorking)
                } else {
                    Button("Back Up Shaders to External…") { backUpShaders() }
                        .disabled(shaderCacheStore.isWorking || (shaderCacheStore.localBytes == 0 && shaderCacheStore.liveBytes == 0))
                }
            } header: {
                Text("Shader Cache")
            } footer: {
                Text("Fable keeps a durable copy of D3DMetal's compiled shaders so they survive a reboot, and restores it automatically at startup.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // The row label already names the folder — the button just acts.
            Section("Folders") {
                LabeledContent("Bottles") {
                    Button("Open in Finder") { open(AppPaths.bottles) }
                        .controlSize(.small)
                }
                LabeledContent("Components") {
                    Button("Open in Finder") { open(AppPaths.components) }
                        .controlSize(.small)
                }
                LabeledContent("Logs") {
                    Button("Open in Finder") { open(AppPaths.logs) }
                        .controlSize(.small)
                }
            }

            Section {
                Button("settings.reset_onboarding") {
                    onboardingState.reset()
                }
                .help("Show the first-launch wizard again next time the app opens")
            } header: {
                Text("Onboarding")
            }
        }
        .formStyle(.grouped)
        .fableThemedFormBackground()
    }

    private func open(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    private func backUpShaders() {
        guard let dir = FilePicker.chooseFolder(prompt: "Back Up Here") else { return }
        Task {
            await shaderCacheStore.snapshot()       // capture the latest warmed shaders first
            if await shaderCacheStore.offload(to: dir) {
                toastCenter.success(L10n.string("shaders.backed_up", dir.lastPathComponent))
            } else {
                toastCenter.error(L10n.string("shaders.backup_failed", dir.lastPathComponent))
            }
        }
    }
}

// MARK: - About

extension AppUpdateChecker {
    /// Whether the releases it looks for update this app. A beta has numbers
    /// of its own, so the regular Fable would look like a newer one.
    nonisolated static func covers(_ bundleIdentifier: String?) -> Bool {
        bundleIdentifier?.hasSuffix(".beta") != true
    }
}

private struct AboutTab: View {
    @EnvironmentObject private var appUpdateChecker: AppUpdateChecker
    @EnvironmentObject private var settingsManager: SettingsManager
    @EnvironmentObject private var appState: AppState
    @State private var showingFeedback = false
    private let updates = AppUpdateChecker.covers(Bundle.main.bundleIdentifier)

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    LabeledContent("Fable", value: BuildInfo.versionLabel(appVersion))
                        .help(L10n.string("about.build_source.help"))
                    Spacer()
                    if !updates {
                        EmptyView()
                    } else if appUpdateChecker.isChecking {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Check for Updates") {
                            Task { await appUpdateChecker.checkIfDue(force: true) }
                        }
                        .controlSize(.small)
                    }
                }
                if updates {
                    Toggle("Check for Updates Automatically", isOn: $settingsManager.settings.checkForUpdatesAutomatically)
                        .help("When on, Fable asks GitHub for a newer release when it starts, at most once an hour.")
                }
                if !updates {
                    EmptyView()
                } else if let release = appUpdateChecker.available {
                    HStack {
                        Label("Fable \(release.version) is available", systemImage: "arrow.up.circle")
                            .foregroundStyle(.tint)
                        Spacer()
                        Button("Open Release Page") { appUpdateChecker.openInBrowser() }
                            .controlSize(.small)
                    }
                } else if let lastChecked = appUpdateChecker.lastChecked, appUpdateChecker.lastError == nil {
                    Text(L10n.string("update.last_checked_uptodate", lastChecked.formatted(date: .abbreviated, time: .shortened)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let lastError = appUpdateChecker.lastError {
                    Text(lastError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Version")
            } footer: {
                // Runtime versions live in ONE place — Components (was
                // duplicated here).
                Text("Wine, DXMT, and the other runtime pieces are managed in the Components section.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Send Feedback…") { showingFeedback = true }
            } header: {
                Text("Feedback")
            } footer: {
                Text("Bug, idea, or question — opens as a pre-filled GitHub issue you review and post yourself. Anonymous to Fable: the app sends nothing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Chip", value: HardwareProfile.current.chipName)
                LabeledContent("Unified Memory", value: "\(HardwareProfile.current.memoryGB) GB")
                LabeledContent("CPU Cores") {
                    Text("\(HardwareProfile.current.performanceCores)P + \(HardwareProfile.current.efficiencyCores)E")
                        .monospacedDigit()
                }
                if let gpuCores = HardwareProfile.current.gpuCores {
                    LabeledContent("GPU Cores", value: "\(gpuCores)")
                }
                LabeledContent("Model", value: HardwareProfile.current.modelIdentifier)
            } header: {
                Text("This Mac")
            } footer: {
                Text(L10n.string("advice.hw.d3dmetal",
                                 HardwareProfile.current.chipName,
                                 String(HardwareProfile.current.memoryGB)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Link("Wine builds — Gcenx/macOS_Wine_builds",
                     destination: URL(string: "https://github.com/Gcenx/macOS_Wine_builds")!)
                Link("DXMT — 3Shain/dxmt",
                     destination: URL(string: "https://github.com/3Shain/dxmt")!)
                Link("innoextract",
                     destination: URL(string: "https://constexpr.org/innoextract/")!)
                Link("cabextract",
                     destination: URL(string: "https://www.cabextract.org.uk/")!)
                // Not in a build that `swift run` started.
                if let licences = Bundle.main.url(forResource: "Licences", withExtension: nil) {
                    Button("Show Licences") { NSWorkspace.shared.open(licences) }
                }
            } header: {
                Text("Built On")
            } footer: {
                // Deliberately doesn't name Rosetta: which translator runs the
                // backend is a property of the backend, not of Fable, and the
                // answer changes on a native-arm64 Wine. The live value goes in
                // bug reports instead (FeedbackReport / WineLayout).
                Text("Fable runs Windows games through Wine with DirectX-to-Metal translation. Windows games are x86, and that's fine.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fableThemedFormBackground()
        .sheet(isPresented: $showingFeedback) { FeedbackSheet() }
    }
}

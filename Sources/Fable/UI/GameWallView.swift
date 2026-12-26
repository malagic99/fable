import SwiftUI

/// THE game library — one wall for both faces. Wine games and native macOS
/// games side by side, cover art, confidence dots, an inspector, and a single
/// unified Add flow (native Steam, Heroic, Mac apps, Windows installers).
/// The Gamer face embeds it under the top bar; the Classic face shows it as
/// the Library section. There is deliberately no second library surface.
struct GameWallView: View {
    /// Navigates to the Bottles section (Windows games are set up there);
    /// each face supplies its own jump.
    let openBottles: () -> Void

    @EnvironmentObject private var bottleManager: BottleManager
    @EnvironmentObject private var gameLauncher: GameLauncher
    @EnvironmentObject private var activityMonitor: ActivityMonitor
    @EnvironmentObject private var settingsManager: SettingsManager
    @EnvironmentObject private var nativeGames: NativeGamesStore
    @EnvironmentObject private var quirkService: QuirkService
    @EnvironmentObject private var userRecipeStore: UserRecipeStore
    @EnvironmentObject private var artworkStore: ArtworkStore
    @EnvironmentObject private var gameStats: GameStatsStore
    @EnvironmentObject private var steamOwned: SteamOwnedStore
    @EnvironmentObject private var toastCenter: ToastCenter

    /// The wall holds both worlds; selection distinguishes them.
    private enum Selection: Hashable {
        case wine(LibraryEntry.ID)
        case native(NativeGame.ID)
        case owned(SteamOwnedTitle.ID)
    }

    @State private var searchText = ""
    @State private var selection: Selection?
    @State private var isShowingSteamImport = false
    @State private var isShowingHeroicImport = false
    @State private var isShowingSteamBridgeAdd = false
    @State private var isShowingOwnedSetup = false
    /// App ids installed in any Steam on this Mac (bottles + native client),
    /// read from Steam's manifests off the main thread.
    @State private var installedSteamAppIDs: Set<Int> = []
    /// Installed by a bottle's Steam, but in a library Fable can't start from.
    @State private var elsewhereSteamAppIDs: Set<Int> = []

    /// Every game in every bottle, unfiltered.
    private var allEntries: [LibraryEntry] {
        LibraryIndex.entries(from: bottleManager.bottles)
    }

    /// The same game in several bottles, grouped.
    private var titles: [LibraryTitles.Title] {
        LibraryTitles.titles(allEntries)
    }

    /// The bottles a game is in (one entry for most games), looked up by any
    /// of its entries' ids.
    private func copies(of entry: LibraryEntry) -> [LibraryEntry] {
        titles.first { title in title.entries.contains { $0.id == entry.id } }?.entries ?? [entry]
    }

    /// Every entry id → all copies of its game. Built once per render for the
    /// grid, so a tile doesn't regroup the whole library.
    private var copiesIndex: [LibraryEntry.ID: [LibraryEntry]] {
        var index: [LibraryEntry.ID: [LibraryEntry]] = [:]
        for title in titles {
            for entry in title.entries { index[entry.id] = title.entries }
        }
        return index
    }

    private func chosenEntry(_ title: LibraryTitles.Title) -> LibraryEntry {
        let preferred = settingsManager.settings.preferredBottleByTitle[title.key].flatMap(UUID.init(uuidString:))
        return LibraryTitles.choose(
            title, preferredBottle: preferred,
            lastPlayed: { gameStats.stats[$0.game.id]?.lastPlayedAt },
            confidence: confidence)
    }

    /// What the wall shows. Grouped by bottle, every copy stays in its own
    /// bottle's section; otherwise a game in several bottles is one tile,
    /// played from the chosen bottle (``LibraryTitles/choose``). The search
    /// matches a game's name or any of its bottles' names.
    private var entries: [LibraryEntry] {
        guard settingsManager.settings.libraryGrouping != .bottle else {
            return LibraryIndex.entries(from: bottleManager.bottles, query: searchText)
        }
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return titles.compactMap { title in
            let matches = needle.isEmpty || title.entries.contains {
                $0.game.name.lowercased().contains(needle) || $0.bottle.name.lowercased().contains(needle)
            }
            return matches ? chosenEntry(title) : nil
        }
    }

    /// Double-click and VoiceOver's Play: the same launch as the Play
    /// button, with its errors shown. The double-click used to drop them,
    /// so a launch that couldn't start did nothing visible.
    private func play(_ entry: LibraryEntry) {
        guard entry.bottle.status == .ready else { return }
        Task {
            do {
                try await gameLauncher.launchSmart(entry.game, in: entry.bottle)
            } catch {
                toastCenter.error(error.localizedDescription)
            }
        }
    }

    /// Remembers which bottle a multi-bottle game plays from, and keeps the
    /// selection on that game.
    private func choose(_ entry: LibraryEntry) {
        guard let title = titles.first(where: { title in title.entries.contains { $0.id == entry.id } }) else { return }
        settingsManager.settings.preferredBottleByTitle[title.key] = entry.bottle.id.uuidString
        selection = .wine(entry.id)
    }

    private var nativeEntries: [NativeGame] {
        nativeGames.entries(query: searchText)
    }

    private var filter: LibraryFilter { settingsManager.settings.libraryFilter }

    /// The Steam accounts the wall can show owned games for.
    private var ownedAccountIDs: [String] {
        steamOwned.knownAccountIDs(saved: settingsManager.settings.steamOwnedSteamID)
    }

    /// The accounts shown now: every one, or the one picked in the filters.
    private var shownOwnedAccountIDs: [String] {
        SteamOwnedGames.steamIDs(for: settingsManager.settings.steamOwnedView, known: ownedAccountIDs)
    }

    /// Owned on Steam, not installed anywhere Fable knows of, one tile per
    /// game whichever accounts own it. Empty unless the user turned the
    /// feature on.
    private var ownedEntries: [SteamOwnedTitle] {
        let settings = settingsManager.settings
        guard settings.steamOwnedEnabled else { return [] }
        var installed = installedSteamAppIDs
        installed.formUnion(nativeGames.games.compactMap(\.steamAppID))
        installed.formUnion(bottleManager.bottles.flatMap { $0.games.compactMap(\.steamAppID) })
        return SteamOwnedGames.notInstalled(
            steamOwned.titles(for: shownOwnedAccountIDs), installed: installed, query: searchText)
    }

    /// Who owns a title, for its tile — nil when only one account is shown,
    /// where it would say nothing.
    private func ownerBadge(_ title: SteamOwnedTitle) -> OwnerBadge? {
        guard shownOwnedAccountIDs.count > 1 else { return nil }
        return OwnerBadge(title: title, names: title.ownerIDs.map(steamOwned.displayName(of:)))
    }

    private var selectedOwned: SteamOwnedTitle? {
        guard case .owned(let id) = selection else { return nil }
        return ownedEntries.first { $0.id == id }
    }

    private var selectedWine: LibraryEntry? {
        let visible = filter.apply(entries: entries, natives: [], owned: []).entries
        if case .wine(let id) = selection, let entry = visible.first(where: { $0.id == id }) {
            return entry
        }
        // A copy that isn't the shown one (selected under "by bottle", say):
        // stay on the same game, as the wall shows it.
        if case .wine(let id) = selection, let picked = allEntries.first(where: { $0.id == id }) {
            let siblings = Set(copies(of: picked).map(\.id))
            if let shown = visible.first(where: { siblings.contains($0.id) }) { return shown }
        }
        // Default focus: the first wine game when nothing valid is selected.
        if case .native = selection { return nil }
        if case .owned = selection, selectedOwned != nil { return nil }
        return visible.first
    }

    private var selectedNative: NativeGame? {
        guard case .native(let id) = selection else { return nil }
        return nativeEntries.first { $0.id == id }
    }

    private func isRunning(_ entry: LibraryEntry) -> Bool {
        gameLauncher.isRunning(entry.game, in: entry.bottle, activity: activityMonitor)
    }

    private func confidence(_ entry: LibraryEntry) -> GameConfidence {
        GameConfidence.assessment(
            entry.game, in: entry.bottle, recipes: userRecipeStore, quirks: quirkService,
            stats: gameStats.stats[entry.game.id]).confidence
    }

    /// The wall sliced by the active grouping (pure logic in LibraryGrouping).
    private var sections: [LibrarySection] {
        settingsManager.settings.libraryGrouping.sections(
            filter: filter, entries: entries, natives: nativeEntries, owned: ownedEntries,
            bottles: bottleManager.bottles, confidence: confidence
        )
    }

    /// Re-runs the artwork pipeline for every game that has no cover yet.
    private func fetchMissingCovers() {
        artworkStore.clearMisses()
        for entry in LibraryIndex.entries(from: bottleManager.bottles) where artworkStore.image(for: entry.game) == nil {
            let entry = entry
            Task {
                await artworkStore.fetchIfNeeded(
                    game: entry.game, bottle: entry.bottle,
                    bottleManager: bottleManager, settings: settingsManager.settings
                )
            }
        }
        for game in nativeGames.games where artworkStore.image(named: game.name) == nil {
            let game = game
            Task { await artworkStore.fetchIfNeeded(native: game, settings: settingsManager.settings) }
        }
    }

    /// Widths for the selected-game panel. The ideal is the designed size;
    /// the minimum is what it may shrink to before the window's own minimum
    /// width takes over (see MainWindow).
    static let inspectorIdealWidth: CGFloat = 264
    static let inspectorMinimumWidth: CGFloat = 216

    var body: some View {
        HStack(spacing: 0) {
            if settingsManager.settings.libraryFiltersVisible {
                LibraryFilterColumn(
                    filter: $settingsManager.settings.libraryFilter,
                    installedCount: entries.count + nativeEntries.count,
                    ownedCount: ownedEntries.count,
                    windowsCount: entries.count + ownedEntries.count,
                    macCount: nativeEntries.count,
                    setUpOwned: { isShowingOwnedSetup = true }
                )
                .frame(width: 168)
                .padding([.leading, .vertical], 14)
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Button {
                        settingsManager.settings.libraryFiltersVisible.toggle()
                    } label: {
                        Image(systemName: "sidebar.left")
                            .foregroundStyle(settingsManager.settings.libraryFiltersVisible
                                             ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    }
                    .buttonStyle(.borderless)
                    .help("Show or hide filters")
                    // The title keeps its width. In a small window the search
                    // field and the slider shrink, and then the slider goes.
                    Text("Your games")
                        .font(.title.weight(.semibold))
                        .fixedSize()
                    Spacer()
                    ViewThatFits(in: .horizontal) {
                        TileSizeControl(scale: $settingsManager.settings.tileScale)
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .layoutPriority(1)
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search", text: $searchText)
                            .textFieldStyle(.plain)
                            .frame(minWidth: 80, idealWidth: 130, maxWidth: 130)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(FableTheme.surfaceRaised, in: Capsule())
                    .layoutPriority(1)
                    // Wall-wide actions: how it's sectioned, and cover upkeep.
                    Menu {
                        Picker("Group By", selection: $settingsManager.settings.libraryGrouping) {
                            ForEach(LibraryGrouping.allCases) { grouping in
                                Text(grouping.displayName).tag(grouping)
                            }
                        }
                        Divider()
                        Button("Fetch Missing Covers", systemImage: "photo.on.rectangle.angled") {
                            fetchMissingCovers()
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Wall options")
                }
                .padding(.top, 16)

                if sections.isEmpty && !searchText.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                        .frame(maxHeight: .infinity)
                } else if sections.isEmpty && filter.availability == .owned {
                    ownedEmptyState
                        .frame(maxHeight: .infinity)
                } else if sections.isEmpty && !filter.isDefault {
                    ContentUnavailableView {
                        Label("Nothing matches these filters", systemImage: "line.3.horizontal.decrease.circle")
                    } actions: {
                        Button("Show Everything") { settingsManager.settings.libraryFilter = LibraryFilter() }
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        let coverMin = TileMetrics.coverMin(settingsManager.settings.tileScale)
                        let columns = [GridItem(.adaptive(minimum: coverMin, maximum: coverMin * 1.25), spacing: 16)]
                        // Once per render, not per owned tile: it reads each
                        // Steam bottle's sign-in list.
                        let copiesByID = copiesIndex
                        // Also once per render: each of these regroups the
                        // whole library (and the Steam check reads the disk),
                        // and asking per tile made a redraw grow with the
                        // square of the library (scan 2026-12-04).
                        let highlightedWineID = (selectedOwned == nil && selectedNative == nil) ? selectedWine?.id : nil
                        let hasNativeSteam = SteamAppManifest.nativeSteamRoot() != nil
                        let steamBottleAccounts = ownedEntries.isEmpty ? [] : bottleManager.steamBottleAccounts()
                        LazyVStack(alignment: .leading, spacing: 18) {
                            // An empty library still gets the add tile.
                            ForEach(sections.isEmpty ? [LibrarySection(id: "all", title: nil)] : sections) { section in
                                if let title = section.title {
                                    Text(title)
                                        .font(.headline)
                                        .foregroundStyle(.secondary)
                                }
                                LazyVGrid(columns: columns, spacing: 16) {
                                    ForEach(section.wine) { entry in
                                        let copies = copiesByID[entry.id] ?? [entry]
                                        let bottleCount = settingsManager.settings.libraryGrouping == .bottle
                                            ? 1 : copies.count
                                        GameCoverCard(
                                            entry: entry,
                                            isSelected: entry.id == highlightedWineID,
                                            isRunning: bottleCount > 1 ? copies.contains(where: isRunning) : isRunning(entry),
                                            bottleCount: bottleCount
                                        )
                                        .onTapGesture(count: 2) { play(entry) }
                                        .onTapGesture { selection = .wine(entry.id) }
                                        // Taps alone left VoiceOver and keyboard
                                        // users unable to select or play a game.
                                        .accessibilityElement(children: .combine)
                                        .accessibilityAddTraits(.isButton)
                                        .accessibilityAction { selection = .wine(entry.id) }
                                        .accessibilityAction(named: Text(L10n.string("game.action.launch_named", entry.game.name))) {
                                            play(entry)
                                        }
                                    }
                                    ForEach(section.native) { game in
                                        NativeCoverCard(
                                            game: game,
                                            isSelected: selection == .native(game.id),
                                            isRunning: nativeGames.isRunning(game)
                                        )
                                        .onTapGesture(count: 2) { launchNative(game) }
                                        .onTapGesture { selection = .native(game.id) }
                                        .accessibilityElement(children: .combine)
                                        .accessibilityAddTraits(.isButton)
                                        .accessibilityAction { selection = .native(game.id) }
                                        .accessibilityAction(named: Text(L10n.string("game.action.launch_named", game.name))) {
                                            launchNative(game)
                                        }
                                    }
                                    ForEach(section.owned) { game in
                                        OwnedCoverCard(
                                            game: game,
                                            owners: ownerBadge(game),
                                            isSelected: selection == .owned(game.id),
                                            isElsewhere: elsewhereSteamAppIDs.contains(game.appID),
                                            // Bottles signed in to an account that owns it first.
                                            steamBottles: SteamOwnedGames.preferring(steamBottleAccounts, owners: game.ownerIDs),
                                            install: { installThroughSteam(game, in: $0) }
                                        )
                                        .onTapGesture { selection = .owned(game.id) }
                                        .accessibilityElement(children: .combine)
                                        .accessibilityAddTraits(.isButton)
                                        .accessibilityAction { selection = .owned(game.id) }
                                    }
                                    // The add tile lives in the last installed
                                    // section so the grid always ends with a way in.
                                    if section.id == (sections.last { $0.id != "steam-owned" }?.id ?? "all") {
                                        AddGameTile(
                                            hasNativeSteam: hasNativeSteam,
                                            importSteam: { isShowingSteamImport = true },
                                            importHeroic: { isShowingHeroicImport = true },
                                            addSteamBridge: { isShowingSteamBridgeAdd = true },
                                            addApp: { pickApp() },
                                            openBottles: openBottles
                                        )
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .padding(.horizontal, 20)

            // Compresses instead of clipping. A fixed width here is what
            // pushed the pane past the window's own minimum, so values like
            // "Last played" rendered as "19 ho". Hiding it outright isn't an
            // option: Tune is only reachable from this panel.
            if let selectedOwned {
                OwnedInspector(
                    game: selectedOwned,
                    ownerNames: selectedOwned.ownerIDs.map(steamOwned.displayName(of:)),
                    isElsewhere: elsewhereSteamAppIDs.contains(selectedOwned.appID),
                    steamBottles: SteamOwnedGames.preferring(
                        bottleManager.steamBottleAccounts(), owners: selectedOwned.ownerIDs),
                    install: { installThroughSteam(selectedOwned, in: $0) }
                )
                .frame(minWidth: Self.inspectorMinimumWidth, idealWidth: Self.inspectorIdealWidth,
                       maxWidth: Self.inspectorIdealWidth)
                .padding([.trailing, .vertical], 14)
            } else if let selectedNative {
                NativeInspector(game: selectedNative, isRunning: nativeGames.isRunning(selectedNative))
                    .frame(minWidth: Self.inspectorMinimumWidth, idealWidth: Self.inspectorIdealWidth,
                           maxWidth: Self.inspectorIdealWidth)
                    .padding([.trailing, .vertical], 14)
            } else if let selectedWine {
                GameInspector(
                    entry: selectedWine,
                    isRunning: isRunning(selectedWine),
                    copies: copies(of: selectedWine),
                    choose: choose
                )
                    .frame(minWidth: Self.inspectorMinimumWidth, idealWidth: Self.inspectorIdealWidth,
                           maxWidth: Self.inspectorIdealWidth)
                    .padding([.trailing, .vertical], 14)
            }
        }
        .sheet(isPresented: $isShowingSteamImport) {
            NativeSteamImportView()
        }
        .sheet(isPresented: $isShowingHeroicImport) {
            HeroicImportView()
        }
        .sheet(isPresented: $isShowingSteamBridgeAdd) {
            SteamBridgeAddView()
        }
        .sheet(isPresented: $isShowingOwnedSetup) {
            SteamOwnedSetupView()
        }
        // Re-read what Steam has installed whenever the bottles change (a sync
        // adds a game, a bottle appears) — manifests only, off the main thread.
        .task(id: installedScanKey) {
            let roots = bottleManager.knownSteamRoots()
            installedSteamAppIDs = await Task.detached(priority: .utility) {
                roots.reduce(into: Set<Int>()) { $0.formUnion(SteamOwnedGames.installedAppIDs(steamRoot: $1)) }
            }.value
        }
        // Watches which Steam accounts are signed in on this Mac (their
        // sign-in lists only, off the main thread). A new account, or a
        // switch of the active one, fetches that account's owned games —
        // no Refresh press needed.
        .task(id: settingsManager.settings.steamOwnedEnabled) {
            while !Task.isCancelled {
                // Here too, because such a game never joins the wall, so
                // nothing else would say its install has finished.
                if settingsManager.settings.steamOwnedEnabled {
                    let elsewhere = await bottleManager.steamGamesInOtherLibraries()
                    if elsewhere != elsewhereSteamAppIDs { elsewhereSteamAppIDs = elsewhere }
                }
                let current = await bottleManager.signedInSteamAccounts()
                await steamOwned.accountsDidChange(current, autoRefresh: settingsManager.settings.steamOwnedEnabled)
                try? await Task.sleep(for: .seconds(Self.accountPollInterval))
            }
        }
    }

    /// How often the wall re-reads Steam's sign-in lists.
    static let accountPollInterval: Double = 15

    /// Changes when a bottle or a game on the wall changes, or the owned list does.
    private var installedScanKey: String {
        let games = bottleManager.bottles.map { "\($0.id):\($0.games.count)" }.joined(separator: ",")
        return "\(games)|\(steamOwned.lastFetched?.timeIntervalSince1970 ?? 0)|\(settingsManager.settings.steamOwnedEnabled)"
    }

    @ViewBuilder
    private var ownedEmptyState: some View {
        if !settingsManager.settings.steamOwnedEnabled || steamOwned.lastFetched == nil {
            ContentUnavailableView {
                Label("See every game you own on Steam", systemImage: "icloud.and.arrow.down")
            } description: {
                Text("Optional. Uses your own Steam Web API key, stored in your Keychain. Fable contacts Steam when you ask, and when a Steam account it hasn’t listed yet signs in on this Mac.")
            } actions: {
                Button("Set Up…") { isShowingOwnedSetup = true }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView(
                "Everything you own is installed",
                systemImage: "checkmark.circle",
                description: Text(shownOwnedAccountIDs.count > 1
                    ? L10n.string("steam_owned.all_installed_accounts")
                    : L10n.string("steam_owned.all_installed_account"))
            )
        }
    }

    /// Hands `steam://install/<appid>` to the Steam in `bottle`: a running
    /// Steam opens its install dialog, a stopped one starts and then opens it.
    /// The game joins the wall through the usual Steam sync once installed.
    private func installThroughSteam(_ game: SteamOwnedTitle, in bottle: Bottle) {
        let steamEntry = bottle.games.first {
            $0.executablePath.caseInsensitiveCompare(SteamPaths.exeRelative) == .orderedSame
        }
        let defaultArguments = BottleTemplateCatalog.all.first(where: \.installsSteam)?
            .gamesToRegister.first?.arguments ?? "-no-cef-sandbox"
        let handoff = Game(
            name: "Steam",
            executablePath: SteamPaths.exeRelative,
            arguments: "\(steamEntry?.arguments ?? defaultArguments) steam://install/\(game.appID)"
        )
        Task {
            do {
                guard let onOtherEngine = try await gameLauncher.agreeOnEngine(for: handoff, in: bottle) else { return }
                try gameLauncher.launch(handoff, in: bottle, onOtherEngine: onOtherEngine)
                toastCenter.success(L10n.string("steam_owned.install_started", game.name, bottle.name))
            } catch {
                toastCenter.error(error.localizedDescription)
            }
        }
    }

    /// Native launches hand off to the platform, so only the moment is known.
    private func launchNative(_ game: NativeGame) {
        gameStats.touch(game.id)
        nativeGames.launch(game)
    }

    private func pickApp() {
        for url in FilePicker.chooseApplications() { nativeGames.addApp(at: url) }
    }
}

// MARK: - Cover card

/// One game on the wall — the shared CoverCard fed with wine-world facts.
private struct GameCoverCard: View {
    let entry: LibraryEntry
    let isSelected: Bool
    let isRunning: Bool
    /// How many bottles this game is in (it shows once on the wall).
    var bottleCount: Int = 1

    @EnvironmentObject private var quirkService: QuirkService
    @EnvironmentObject private var userRecipeStore: UserRecipeStore
    @EnvironmentObject private var artworkStore: ArtworkStore
    @EnvironmentObject private var bottleManager: BottleManager
    @EnvironmentObject private var settingsManager: SettingsManager
    @EnvironmentObject private var gameStats: GameStatsStore

    var body: some View {
        let stats = gameStats.stats[entry.game.id]
        let confidence = GameConfidence.assessment(
            entry.game, in: entry.bottle, recipes: userRecipeStore, quirks: quirkService,
            stats: stats).confidence
        let health = Health.resolve(
            confidence: confidence,
            crashedLastRun: stats?.crashed(on: entry.effectiveBackend) ?? false)
        CoverCard(
            artwork: artworkStore.image(for: entry.game),
            name: entry.game.name,
            health: health,
            isSelected: isSelected,
            isRunning: isRunning
        ) {
            ExeIconView(bottle: entry.bottle, game: entry.game,
                        size: 64, fallbackSymbol: "gamecontroller.fill")
        } menu: {
            Button("Set Custom Cover…") {
                guard let url = FilePicker.chooseImage() else { return }
                artworkStore.setCustomArt(for: entry.game, from: url)
            }
            Button("Refresh Cover") {
                Task {
                    await artworkStore.refreshArt(
                        for: entry.game, bottle: entry.bottle,
                        bottleManager: bottleManager, settings: settingsManager.settings
                    )
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if bottleCount > 1 {
                Label(L10n.string("wall.bottle_count", String(bottleCount)), systemImage: "wineglass")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.55), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(10)
                    .help("In more than one bottle. Pick which one it plays from in the panel on the right.")
            }
        }
        .task(id: entry.id) {
            await artworkStore.fetchIfNeeded(
                game: entry.game, bottle: entry.bottle,
                bottleManager: bottleManager, settings: settingsManager.settings
            )
        }
    }
}

// MARK: - Inspector

/// How the selected game runs: Play and Tune sit up top, then health, backend,
/// performance, and triggers.
private struct GameInspector: View {
    let entry: LibraryEntry
    let isRunning: Bool
    /// Every bottle this game is in, the shown one included.
    var copies: [LibraryEntry] = []
    /// Makes another copy the one Play uses.
    var choose: (LibraryEntry) -> Void = { _ in }

    @EnvironmentObject private var quirkService: QuirkService
    @EnvironmentObject private var userRecipeStore: UserRecipeStore
    @EnvironmentObject private var gameStats: GameStatsStore
    /// The game Tune was opened for. Captured on open, so the sheet keeps
    /// editing that game even if the inspector moves on to another entry
    /// while it's open: the sheet loads its fields once, and saving them
    /// onto whatever `entry` had become wrote one game's name, arguments
    /// and environment onto another (scan 2026-12-04, High 2).
    @State private var tuneEntry: LibraryEntry?

    /// The same assessment the cover badge uses, stats included — this
    /// used to leave them out, so a game could read "Played on this Mac" on
    /// its cover and "untested" here.
    private var assessment: GameConfidence.Assessment {
        GameConfidence.assessment(
            entry.game, in: entry.bottle, recipes: userRecipeStore, quirks: quirkService,
            stats: gameStats.stats[entry.game.id])
    }

    private var confidence: GameConfidence { assessment.confidence }

    private var triggers: TriggerProfile {
        entry.game.effectiveTriggerProfile(bottleDefault: entry.bottle.triggerProfile)
    }

    var body: some View {
        InspectorPanel(resetsScrollWith: entry.game.name) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.game.name)
                    .font(.headline)
                    .lineLimit(2)
                Label(entry.bottle.name, systemImage: "wineglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                GamePlayButton(game: entry.game, bottle: entry.bottle, size: 42)
                Button {
                    tuneEntry = entry
                } label: {
                    Label("Tune", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
            }

            if copies.count > 1 {
                Divider()
                Text("Plays from")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.tertiary)
                VStack(spacing: 6) {
                    ForEach(copies) { copy in
                        BottleChoiceRow(copy: copy, isChosen: copy.id == entry.id) { choose(copy) }
                    }
                }
                Text("Fable remembers your pick. Each bottle keeps its own engine, settings, playtime and health.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Text("How it runs")
                .font(.caption.weight(.medium))
                .foregroundStyle(.tertiary)

            VStack(alignment: .leading, spacing: 9) {
                fact("Health") {
                    HStack(spacing: 5) {
                        Circle().fill(confidence.tint).frame(width: 7, height: 7)
                        Text(confidence.label).foregroundStyle(confidence.tint)
                    }
                }
                // The reason for the verdict, so it can be checked rather
                // than taken on trust.
                Text(assessment.evidence.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                fact("Backend") { BackendBadge(backend: entry.effectiveBackend) }
                fact("Frame cap") {
                    Text(entry.bottle.performance.frameRateCap.map { "\($0) fps" } ?? L10n.string("Uncapped"))
                }
                fact("MetalFX") {
                    Image(systemName: entry.bottle.performance.metalFXUpscaling ? "checkmark" : "minus")
                        .foregroundStyle(entry.bottle.performance.metalFXUpscaling ? .green : .secondary)
                }
            }
            .font(.callout)

            if triggers.isActive {
                Divider()
                Text("Adaptive triggers")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.tertiary)
                HStack(spacing: 8) {
                    triggerChip("L2", mode: triggers.left.mode)
                    triggerChip("R2", mode: triggers.right.mode)
                }
            }

            let stat = gameStats.stats[entry.game.id]
            if let stat, stat.lastPlayedAt != nil || stat.totalSeconds >= 60 {
                Divider()
                Text("History")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.tertiary)
                VStack(alignment: .leading, spacing: 9) {
                    if let playtime = GameStatsStore.formattedPlaytime(seconds: stat.totalSeconds) {
                        fact("Playtime") { Text(playtime) }
                    }
                    if let last = stat.lastPlayedAt {
                        fact("Last played") {
                            Text(last, format: .relative(presentation: .named))
                        }
                    }
                }
                .font(.callout)
            }

            if let stat, !stat.notes.isEmpty {
                Divider()
                Text("Notes")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.tertiary)
                Text(stat.notes)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
        }
        .sheet(item: $tuneEntry) { tuned in
            GameSettingsView(game: tuned.game, bottle: tuned.bottle)
        }
    }

    private func fact(_ label: LocalizedStringKey, @ViewBuilder value: () -> some View) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            value()
        }
        .font(.callout)
    }

    private func triggerChip(_ name: LocalizedStringKey, mode: TriggerMode) -> some View {
        VStack(spacing: 2) {
            Text(name).font(.caption.weight(.semibold))
            Text(mode.label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(FableTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: FableTheme.innerRadius))
    }
}

/// The panel beside the wall. It scrolls when it doesn't fit: as a plain
/// stack, a long one made the page taller than a small window, and that pushed
/// the top bar and this panel's own Play button out of sight.
private struct InspectorPanel<Key: Hashable, Content: View>: View {
    /// Another game starts at the top again.
    let resetsScrollWith: Key
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
        .scrollBounceBehavior(.basedOnSize)
        .id(resetsScrollWith)
        .background(FableTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: FableTheme.cardRadius))
    }
}

/// One bottle a game is in, as a choice: its engine, its own verdict and its
/// own playtime, because those can differ bottle to bottle.
private struct BottleChoiceRow: View {
    let copy: LibraryEntry
    let isChosen: Bool
    let action: () -> Void

    @EnvironmentObject private var quirkService: QuirkService
    @EnvironmentObject private var userRecipeStore: UserRecipeStore
    @EnvironmentObject private var gameStats: GameStatsStore

    var body: some View {
        let stats = gameStats.stats[copy.game.id]
        let confidence = GameConfidence.assessment(
            copy.game, in: copy.bottle, recipes: userRecipeStore, quirks: quirkService,
            stats: stats).confidence
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: isChosen ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isChosen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 4) {
                    Text(copy.bottle.name)
                        .font(.callout.weight(isChosen ? .semibold : .regular))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        BackendBadge(backend: copy.effectiveBackend)
                        HStack(spacing: 4) {
                            Circle().fill(confidence.tint).frame(width: 6, height: 6)
                            Text(confidence.label).foregroundStyle(confidence.tint)
                        }
                        .font(.caption2)
                        .lineLimit(1)
                    }
                    if let playtime = GameStatsStore.playedHere(
                        stats, engineKey: copy.bottle.runtime?.engineKey(for: copy.effectiveBackend), backend: copy.effectiveBackend) {
                        Text(playtime)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(isChosen ? AnyShapeStyle(FableTheme.surfaceSelected) : AnyShapeStyle(FableTheme.surfaceRaised),
                        in: RoundedRectangle(cornerRadius: FableTheme.innerRadius))
            .contentShape(RoundedRectangle(cornerRadius: FableTheme.innerRadius))
        }
        .buttonStyle(.plain)
        .help(L10n.string(isChosen ? "wall.bottle_choice.chosen" : "wall.bottle_choice.other"))
    }
}

// MARK: - Native games

/// A native macOS game on the wall — the shared CoverCard, no health dot
/// (platform is not a verdict), the  glyph by the name instead.
private struct NativeCoverCard: View {
    let game: NativeGame
    let isSelected: Bool
    let isRunning: Bool

    @EnvironmentObject private var artworkStore: ArtworkStore
    @EnvironmentObject private var nativeGames: NativeGamesStore
    @EnvironmentObject private var settingsManager: SettingsManager

    var body: some View {
        CoverCard(
            artwork: artworkStore.image(named: game.name),
            name: game.name,
            health: .native,
            isSelected: isSelected,
            isRunning: isRunning
        ) {
            if let path = game.appPath {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
            } else {
                Image(systemName: "applelogo")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
            }
        } menu: {
            Button("Set Custom Cover…") {
                guard let url = FilePicker.chooseImage() else { return }
                artworkStore.setCustomArt(named: game.name, from: url)
            }
            Button("Remove from Library", role: .destructive) { nativeGames.remove(game) }
        }
        .task(id: game.id) {
            await artworkStore.fetchIfNeeded(native: game, settings: settingsManager.settings)
        }
    }
}

/// Inspector for a native game — honest and short: it runs natively, no
/// backend, no bottle, no tuning.
private struct NativeInspector: View {
    let game: NativeGame
    let isRunning: Bool

    @EnvironmentObject private var nativeGames: NativeGamesStore
    @EnvironmentObject private var gameStats: GameStatsStore

    var body: some View {
        InspectorPanel(resetsScrollWith: game.id) {
            VStack(alignment: .leading, spacing: 3) {
                Text(game.name)
                    .font(.headline)
                    .lineLimit(2)
                Label(game.sourceLabel, systemImage: "applelogo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                gameStats.touch(game.id)
                nativeGames.launch(game)
            } label: {
                Label(isRunning ? "Running" : "Play", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)

            Divider()

            Text("How it runs")
                .font(.caption.weight(.medium))
                .foregroundStyle(.tertiary)

            HStack {
                Text("Runtime").foregroundStyle(.secondary)
                Spacer()
                StatusBadge(text: "Native macOS", color: .blue)
            }
            .font(.callout)

            Text(L10n.string(game.steamAppID != nil
                 ? "native.runtime.steam"
                 : "native.runtime.app"))
                .font(.caption)
                .foregroundStyle(.secondary)

            if let last = gameStats.stats[game.id]?.lastPlayedAt {
                HStack {
                    Text("Last played").foregroundStyle(.secondary)
                    Spacer()
                    Text(last, format: .relative(presentation: .named))
                }
                .font(.callout)
            }
        }
    }
}

/// The wall's ONE add flow — every way a game can enter the library, in a
/// single menu: native Steam import, Heroic import, a plain Mac app, a Steam
/// game through the native Steam bridge, or setting up a Windows game in a
/// bottle.
private struct AddGameTile: View {
    let hasNativeSteam: Bool
    let importSteam: () -> Void
    let importHeroic: () -> Void
    let addSteamBridge: () -> Void
    let addApp: () -> Void
    let openBottles: () -> Void
    @State private var isHovering = false

    var body: some View {
        Menu {
            Section("Import") {
                if hasNativeSteam {
                    Button("From native Steam…", systemImage: "arrow.down.circle") { importSteam() }
                }
                Button("From Heroic (Epic/GOG)…", systemImage: "square.and.arrow.down") { importHeroic() }
                Button("A Mac App…", systemImage: "applelogo") { addApp() }
            }
            Section("Windows games") {
                Button("From Steam (Native Bridge)…", systemImage: "link") { addSteamBridge() }
                Button("Set Up in a Bottle…", systemImage: "wineglass") { openBottles() }
            }
        } label: {
            VStack(spacing: 10) {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .medium))
                Text("Add game")
                    .font(.callout.weight(.medium))
            }
            .foregroundStyle(isHovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .frame(maxWidth: .infinity)
            .aspectRatio(3 / 4, contentMode: .fit)
            .background(
                RoundedRectangle(cornerRadius: FableTheme.cardRadius)
                    .strokeBorder(
                        isHovering ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.quaternary),
                        style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: FableTheme.cardRadius))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .onHover { isHovering = $0 }
        .help("Add a game to the wall")
    }
}

/// Multi-select import of installed native Steam games.
private struct NativeSteamImportView: View {
    @EnvironmentObject private var nativeGames: NativeGamesStore
    @Environment(\.dismiss) private var dismiss
    @State private var available: [(appID: Int, name: String)] = []
    @State private var selected: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import from native Steam").font(.headline)
                    Text("Installed games from the macOS Steam client — they launch through Steam.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Select All") { selected = Set(available.map(\.appID)) }
                    .controlSize(.small)
            }
            .padding(16)
            Divider()

            if available.isEmpty {
                ContentUnavailableView(
                    "Nothing to import",
                    systemImage: "checkmark.circle",
                    description: Text("Every installed native Steam game is already in the library.")
                )
                .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(available, id: \.appID) { app in
                        Toggle(isOn: Binding(
                            get: { selected.contains(app.appID) },
                            set: { on in
                                if on { selected.insert(app.appID) } else { selected.remove(app.appID) }
                            }
                        )) {
                            Text(app.name)
                        }
                    }
                }
                .listStyle(.inset)
            }

            Divider()
            SheetActionBar {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            } trailing: {
                Button("Import") {
                    nativeGames.importNativeSteamGames(available.filter { selected.contains($0.appID) })
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty)
            }
        }
        .frame(width: 440, height: 420)
        .onAppear { available = nativeGames.availableNativeSteamGames() }
    }
}

// MARK: - Owned on Steam (not installed)

/// A game the user owns on Steam but hasn't installed: dimmed, marked
/// "Owned", no Play. Double-click — or the menu — installs it through Steam.
private struct OwnedCoverCard: View {
    let game: SteamOwnedTitle
    let owners: OwnerBadge?
    let isSelected: Bool
    /// Installed already, in a Steam library Fable can't start games from.
    let isElsewhere: Bool
    let steamBottles: [Bottle]
    let install: (Bottle) -> Void

    @EnvironmentObject private var artworkStore: ArtworkStore
    @EnvironmentObject private var settingsManager: SettingsManager

    var body: some View {
        CoverCard(
            artwork: artworkStore.image(named: game.name),
            name: game.name,
            health: .owned,
            isSelected: isSelected,
            isRunning: false
        ) {
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 30))
                .foregroundStyle(.tertiary)
        } menu: {
            if !isElsewhere { installMenu }
            Button("Open Steam Store Page") { NSWorkspace.shared.open(game.storeURL) }
        }
        .saturation(isSelected ? 1 : 0.25)
        .opacity(isSelected ? 1 : 0.62)
        .overlay(alignment: .topTrailing) {
            if let owners { owners.padding(11) }
        }
        .onTapGesture(count: 2) {
            if !isElsewhere, let bottle = steamBottles.first { install(bottle) }
        }
        .task(id: game.id) {
            await artworkStore.fetchIfNeeded(owned: game.game, settings: settingsManager.settings)
        }
        .help(isElsewhere ? L10n.string("steam_owned.elsewhere") : owners?.helpText ?? L10n.string("steam_owned.tile_help"))
    }

    @ViewBuilder
    private var installMenu: some View {
        if steamBottles.count > 1 {
            Menu("Install with Steam In") {
                ForEach(steamBottles) { bottle in
                    Button(bottle.name) { install(bottle) }
                }
            }
        } else if let bottle = steamBottles.first {
            Button("Install with Steam") { install(bottle) }
        }
    }
}

/// Which accounts own a game, on its tile: one person and the account's
/// name, or two people and how many accounts — shown once, never as a
/// second tile.
private struct OwnerBadge: View {
    let title: SteamOwnedTitle
    let names: [String]

    var helpText: String {
        L10n.string("steam_owned.owned_by", ListFormatter.localizedString(byJoining: names))
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: title.isShared ? "person.2.fill" : "person.fill")
            Text(verbatim: title.isShared ? String(names.count) : (names.first ?? ""))
                .lineLimit(1)
        }
        .font(.caption2.weight(.medium))
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .frame(maxWidth: 110, alignment: .trailing)
        .background(.black.opacity(0.55), in: Capsule())
        .foregroundStyle(.white)
        .accessibilityLabel(helpText)
    }
}

/// What's known about an owned game, and the way to get it on the wall.
private struct OwnedInspector: View {
    let game: SteamOwnedTitle
    /// Every account that owns it, by name.
    let ownerNames: [String]
    /// Installed already, in a Steam library Fable can't start games from.
    let isElsewhere: Bool
    let steamBottles: [Bottle]
    let install: (Bottle) -> Void

    @EnvironmentObject private var quirkService: QuirkService
    @State private var target: Bottle.ID?

    private var chosenBottle: Bottle? {
        steamBottles.first { $0.id == target } ?? steamBottles.first
    }

    var body: some View {
        InspectorPanel(resetsScrollWith: game.id) {
            VStack(alignment: .leading, spacing: 3) {
                Text(game.name)
                    .font(.headline)
                    .lineLimit(2)
                Group {
                    if isElsewhere {
                        Label(L10n.string("steam_owned.elsewhere"), systemImage: "externaldrive")
                    } else {
                        Label("Owned on Steam · not installed", systemImage: "icloud.and.arrow.down")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if isElsewhere {
                Text(L10n.string("steam_owned.elsewhere_help"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let bottle = chosenBottle {
                Button {
                    install(bottle)
                } label: {
                    Label("Install with Steam", systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                if steamBottles.count > 1 {
                    Picker("Bottle", selection: Binding(get: { chosenBottle?.id }, set: { target = $0 })) {
                        ForEach(steamBottles) { bottle in
                            Text(bottle.name).tag(Optional(bottle.id))
                        }
                    }
                    .font(.callout)
                }
                Text("Steam opens its install dialog in this bottle. Once it finishes, the game joins your wall automatically if “Add Steam Games Automatically” is on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("No bottle has Steam yet. Create a Steam Ready bottle in Bottles, sign in, then install from here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button("Open Steam Store Page", systemImage: "safari") {
                NSWorkspace.shared.open(game.storeURL)
            }
            .controlSize(.small)

            Divider()

            VStack(alignment: .leading, spacing: 9) {
                if !ownerNames.isEmpty {
                    fact("Owned by") {
                        Text(verbatim: ListFormatter.localizedString(byJoining: ownerNames))
                            .multilineTextAlignment(.trailing)
                            .lineLimit(3)
                    }
                }
                if let playtime = GameStatsStore.formattedPlaytime(seconds: TimeInterval(game.playtimeMinutes * 60)) {
                    fact("Playtime on Steam") { Text(playtime) }
                }
                if let last = game.lastPlayed {
                    fact("Last played") { Text(last, format: .relative(presentation: .named)) }
                }
            }
            .font(.callout)
        }
    }

    private func fact(_ label: LocalizedStringKey, @ViewBuilder value: () -> some View) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            value()
        }
    }
}

// MARK: - Filter column

/// The wall's side filters: installed vs owned, Windows vs Mac, plus the
/// owned-games status and its one button.
private struct LibraryFilterColumn: View {
    @Binding var filter: LibraryFilter
    let installedCount: Int
    let ownedCount: Int
    let windowsCount: Int
    let macCount: Int
    let setUpOwned: () -> Void

    @EnvironmentObject private var settingsManager: SettingsManager
    @EnvironmentObject private var steamOwned: SteamOwnedStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("Show")
            ForEach(LibraryFilter.Availability.allCases) { option in
                row(L10n.string(option.labelKey), symbol: option.symbol,
                    count: count(for: option), isOn: filter.availability == option) {
                    filter.availability = option
                }
            }

            heading("Platform").padding(.top, 10)
            ForEach(LibraryFilter.Platform.allCases) { option in
                row(L10n.string(option.labelKey), symbol: option.symbol,
                    count: count(for: option), isOn: filter.platform == option) {
                    filter.platform = option
                }
            }

            Spacer(minLength: 12)
            ownedStatus
        }
        .padding(12)
        .background(FableTheme.surface, in: RoundedRectangle(cornerRadius: FableTheme.cardRadius))
    }

    private func count(for option: LibraryFilter.Availability) -> Int? {
        switch option {
        case .all: installedCount + ownedCount
        case .installed: installedCount
        case .owned: settingsManager.settings.steamOwnedEnabled ? ownedCount : nil
        }
    }

    private func count(for option: LibraryFilter.Platform) -> Int? {
        switch option {
        case .all: nil
        case .windows: windowsCount
        case .mac: macCount
        }
    }

    @ViewBuilder
    private var ownedStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Steam Library", systemImage: "icloud.and.arrow.down")
                .font(.caption.weight(.semibold))
            if settingsManager.settings.steamOwnedEnabled, let fetched = steamOwned.lastFetched {
                Text(L10n.string("steam_owned.fetched_short", fetched.formatted(.relative(presentation: .named))))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if case .failed(let message) = steamOwned.phase {
                    Text(message).font(.caption2).foregroundStyle(.orange).lineLimit(4)
                }
                if accountIDs.count > 1 {
                    accountPicker
                }
                HStack(spacing: 6) {
                    Button {
                        Task { await steamOwned.refresh(steamIDs: accountIDs) }
                    } label: {
                        if steamOwned.isFetching {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .help("Fetch the owned games of every Steam account again")
                    .disabled(steamOwned.isFetching)
                    Button("Manage…") { setUpOwned() }
                }
                .controlSize(.small)
            } else {
                Text("Show games you own but haven’t installed.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Set Up…") { setUpOwned() }
                    .controlSize(.small)
            }
        }
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(.tertiary)
    }

    /// Every Steam account the wall can show, most recently used first.
    private var accountIDs: [String] {
        steamOwned.knownAccountIDs(saved: settingsManager.settings.steamOwnedSteamID)
    }

    /// All accounts, or one. Picking an account that has no list yet fetches it.
    private var accountPicker: some View {
        Picker("Accounts", selection: Binding(
            get: {
                SteamOwnedGames.steamIDs(for: settingsManager.settings.steamOwnedView, known: accountIDs).count == 1
                    ? settingsManager.settings.steamOwnedView : .all
            },
            set: { view in
                settingsManager.settings.steamOwnedView = view
                if case .account(let id) = view, steamOwned.fetchedAt(for: id) == nil {
                    Task { await steamOwned.refresh(steamID: id) }
                }
            }
        )) {
            Text("All Accounts").tag(SteamOwnedView.all)
            ForEach(accountIDs, id: \.self) { id in
                Text(verbatim: steamOwned.displayName(of: id)).tag(SteamOwnedView.account(id))
            }
        }
        .labelsHidden()
        .controlSize(.small)
        .help("Show owned games from every Steam account on this Mac, or from one")
    }

    private func row(_ title: String, symbol: String, count: Int?, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 16)
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                if let count {
                    Text(count, format: .number)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(isOn ? AnyShapeStyle(FableTheme.surfaceSelected) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: FableTheme.innerRadius))
            .contentShape(RoundedRectangle(cornerRadius: FableTheme.innerRadius))
        }
        .buttonStyle(.plain)
        .foregroundStyle(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
    }
}

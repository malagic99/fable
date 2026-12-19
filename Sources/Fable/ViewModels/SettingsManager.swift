import Foundation

/// Which face Fable wears. Classic is the utility (bottles + settings first);
/// Gamer is the cover wall (games first, tools one level down). Chosen on
/// first launch, switchable in Settings → Interface.
enum InterfaceStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case classic
    case gamer

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classic: "Classic"
        case .gamer: "Gamer"
        }
    }

    var blurb: String {
        switch self {
        case .classic: "Bottles and tools up front — the workshop."
        case .gamer: "Your games as a cover wall — play first, tools one click away."
        }
    }
}

/// Global app configuration, persisted to Application Support/config.json.
struct AppSettings: Codable, Equatable, Sendable {
    /// Defaults applied to newly created bottles.
    var defaultWindowsVersion: WindowsVersion = .win10
    var defaultDXMTEnabled: Bool = false
    var defaultDXMTConfig: DXMTConfig = DXMTConfig()
    /// When off (default), bottles show a streamlined click-and-play view;
    /// when on, the full backend/performance/storage/troubleshooting panels.
    var advancedMode: Bool = false

    /// Opt-in: look up per-game compatibility online (ProtonDB). Off by default
    /// because a lookup sends the game's Steam appid to a third party. The
    /// offline anti-cheat database always works regardless.
    var onlineCompatibilityLookups: Bool = false

    /// The app's face — classic utility or games-first cover wall. Picked in
    /// onboarding; existing configs decode to .classic (no surprise change).
    var interfaceStyle: InterfaceStyle = .classic

    /// How large the library/bottle tiles render — so covers fit anything from
    /// a laptop to a couch-distance TV. 1.0 = default; clamped on read.
    var tileScale: Double = 1.0

    /// Fetch cover art online (Steam's public CDN, and SteamGridDB when a key
    /// is set). On by default — it's what makes the cover wall a cover wall —
    /// with an off switch for the network-averse.
    var onlineArtwork: Bool = true

    /// Optional SteamGridDB API key — fills in art for titles Steam's CDN
    /// doesn't carry. Empty = skip SteamGridDB.
    var steamGridDBKey: String = ""

    /// Light/dark/system — independent of theme (a theme suggests one on apply).
    var appearance: AppAppearance = .system

    /// The active theme's id (built-in or imported `.fableskin`).
    var activeThemeID: String = FableSkin.standard.id

    /// A user-picked window background image (stored copy); overrides the
    /// active theme's own background.
    var customBackgroundPath: String?

    /// How the game wall is sectioned: one flat grid, or grouped by platform
    /// (Wine vs native), health verdict, or bottle (which doubles as the
    /// account boundary when two Steam accounts live in separate bottles).
    var libraryGrouping: LibraryGrouping = .none

    /// Display language (.system follows macOS; fixed choices apply on next
    /// launch via AppleLanguages).
    var language: AppLanguage = .system

    /// EXPERIMENTAL: run the Sikarugir backend against the D3DMetal framework
    /// from an installed Game Porting Toolkit 4 instead of the one Sikarugir
    /// ships.
    ///
    /// Apple's GPTK 4 carries a much newer D3DMetal than Sikarugir's bundled
    /// copy, but binds it to wine-7.7, whose SEH can't unwind modern MSVC C++
    /// exceptions — so GPTK can't use its own framework for modern titles.
    /// Sikarugir has the opposite halves: modern Wine, older framework. Pairing
    /// Sikarugir's Wine with GPTK 4's framework is the matched set neither
    /// ships, and the exported `GFXT` ABI is a superset, so the dispatch links.
    ///
    /// Off by default and honestly experimental: matching symbol *names* is not
    /// matching struct layouts, and a mismatch there would surface as
    /// corruption or a late crash rather than a clean failure. Reversible —
    /// turning it off restores Sikarugir's own framework from a backup taken
    /// before the first swap.
    var sikarugirUsesGPTK4D3DMetal: Bool = false

    /// Ask GitHub for a newer Fable release when the app starts (at most once
    /// an hour). The only network call Fable makes on its own; off keeps it
    /// silent until you press Check for Updates.
    var checkForUpdatesAutomatically: Bool = true
    /// Put games on the wall as Steam finishes installing them in a bottle.
    /// Reads Steam's own files on this Mac; no network.
    var autoAddSteamGames: Bool = true
    /// Set up the Wine 10 engine the pre-v1.3.5 way. Off by default; kept
    /// for a few releases as a way back.
    var legacyWine10EngineSetup: Bool = false

    /// Opt-in: show the games the user owns on Steam (fetched with their own
    /// Web API key, which lives in the Keychain — never here). Off by default.
    var steamOwnedEnabled: Bool = false
    /// The SteamID64 whose owned games are shown. A public identifier, not a
    /// secret; empty until the user picks one.
    var steamOwnedSteamID: String = ""
    /// Whose owned games the wall shows: every Steam account on this Mac, or
    /// one of them.
    var steamOwnedView: SteamOwnedView = .all
    /// The wall's side filters.
    var libraryFilter: LibraryFilter = LibraryFilter()
    /// Whether the wall's filter column is open.
    var libraryFiltersVisible: Bool = true
    /// For a game installed in several bottles: the bottle the user chose to
    /// play it from, keyed by ``LibraryTitles/identity(of:)`` (bottle id as a
    /// string). Absent = Fable's default choice.
    var preferredBottleByTitle: [String: String] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Each field decodes on its own: one value this version doesn't know
        // (a newer Fable's option, say) used to fail the whole decode, load
        // every default and overwrite config.json on the next save — the
        // SteamGridDB key and all preferences with it (scan 2026-12-04,
        // Medium 7). Now only that field falls back to its default.
        defaultWindowsVersion = (try? container.decodeIfPresent(WindowsVersion.self, forKey: .defaultWindowsVersion)) ?? .win10
        defaultDXMTEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .defaultDXMTEnabled)) ?? false
        defaultDXMTConfig = (try? container.decodeIfPresent(DXMTConfig.self, forKey: .defaultDXMTConfig)) ?? DXMTConfig()
        advancedMode = (try? container.decodeIfPresent(Bool.self, forKey: .advancedMode)) ?? false
        onlineCompatibilityLookups = (try? container.decodeIfPresent(Bool.self, forKey: .onlineCompatibilityLookups)) ?? false
        interfaceStyle = (try? container.decodeIfPresent(InterfaceStyle.self, forKey: .interfaceStyle)) ?? .classic
        tileScale = TileMetrics.clamp(
            (try? container.decodeIfPresent(Double.self, forKey: .tileScale)) ?? 1.0
        )
        onlineArtwork = (try? container.decodeIfPresent(Bool.self, forKey: .onlineArtwork)) ?? true
        steamGridDBKey = (try? container.decodeIfPresent(String.self, forKey: .steamGridDBKey)) ?? ""
        appearance = (try? container.decodeIfPresent(AppAppearance.self, forKey: .appearance)) ?? .system
        activeThemeID = (try? container.decodeIfPresent(String.self, forKey: .activeThemeID)) ?? FableSkin.standard.id
        customBackgroundPath = (try? container.decodeIfPresent(String.self, forKey: .customBackgroundPath))
        libraryGrouping = (try? container.decodeIfPresent(LibraryGrouping.self, forKey: .libraryGrouping)) ?? .none
        language = (try? container.decodeIfPresent(AppLanguage.self, forKey: .language)) ?? .system
        // Absent in configs written before the pairing existed — decode to the
        // tested pairing rather than silently enabling an experiment.
        sikarugirUsesGPTK4D3DMetal = (try? container.decodeIfPresent(Bool.self, forKey: .sikarugirUsesGPTK4D3DMetal)) ?? false
        checkForUpdatesAutomatically = (try? container.decodeIfPresent(Bool.self, forKey: .checkForUpdatesAutomatically)) ?? true
        autoAddSteamGames = (try? container.decodeIfPresent(Bool.self, forKey: .autoAddSteamGames)) ?? true
        legacyWine10EngineSetup = (try? container.decodeIfPresent(Bool.self, forKey: .legacyWine10EngineSetup)) ?? false
        steamOwnedEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .steamOwnedEnabled)) ?? false
        steamOwnedSteamID = (try? container.decodeIfPresent(String.self, forKey: .steamOwnedSteamID)) ?? ""
        steamOwnedView = (try? container.decodeIfPresent(SteamOwnedView.self, forKey: .steamOwnedView)) ?? .all
        libraryFilter = (try? container.decodeIfPresent(LibraryFilter.self, forKey: .libraryFilter)) ?? LibraryFilter()
        libraryFiltersVisible = (try? container.decodeIfPresent(Bool.self, forKey: .libraryFiltersVisible)) ?? true
        preferredBottleByTitle = (try? container.decodeIfPresent([String: String].self, forKey: .preferredBottleByTitle)) ?? [:]
    }
}

/// Owns AppSettings: loads at launch, saves on every change.
@MainActor
final class SettingsManager: ObservableObject {
    @Published var settings: AppSettings {
        didSet { save() }
    }

    let configURL: URL

    init(configURL: URL = AppPaths.applicationSupport.appending(path: "config.json")) {
        self.configURL = configURL
        // Configs written before v1.3.9 are world-readable and only tighten
        // on the next save, which may never come — so tighten at launch too.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        let data = try? Data(contentsOf: configURL)
        if let data, let loaded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = loaded
        } else {
            // Missing or unreadable config: start fresh with defaults. An
            // unreadable one is kept aside first (private, like the config),
            // since the first save overwrites it.
            if data != nil {
                let aside = configURL.appendingPathExtension("unreadable")
                try? FileManager.default.removeItem(at: aside)
                try? FileManager.default.copyItem(at: configURL, to: aside)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: aside.path)
            }
            settings = AppSettings()
        }
    }

    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try FileManager.default.createDirectory(
                at: configURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try encoder.encode(settings).write(to: configURL, options: .atomic)
            // It can hold the SteamGridDB API key: readable by this user only.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        } catch {
            NSLog("Fable: failed to save settings: \(error)")
        }
    }
}

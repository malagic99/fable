import Foundation

/// One game (typically a launcher: Steam, Epic, Battle.net) that a
/// template auto-registers after provisioning, if the executable lands
/// in drive_c.
struct GameRegistration: Hashable, Sendable {
    let name: String
    /// Path relative to the bottle's drive_c.
    let executablePath: String
    /// Default per-game launch arguments (shell-tokenized at launch).
    let arguments: String
}

/// A preset that picks a graphics backend and a starter pack of
/// dependencies + winetricks verbs for a freshly-created bottle.
/// Provisioning runs them sequentially after the prefix is initialized.
struct BottleTemplate: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let summary: String
    let graphicsBackend: GraphicsBackend
    /// Dependency ids from `DependencyCatalog.all` to install.
    let dependencyIDs: [String]
    /// Winetricks verb slugs to install after dependencies.
    let winetricksVerbs: [String]
    /// Games auto-added to the bottle after deps + verbs run.
    /// A registration is skipped silently if its executable didn't land.
    let gamesToRegister: [GameRegistration]

    init(
        id: String,
        name: String,
        summary: String,
        graphicsBackend: GraphicsBackend,
        dependencyIDs: [String],
        winetricksVerbs: [String],
        gamesToRegister: [GameRegistration] = []
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.graphicsBackend = graphicsBackend
        self.dependencyIDs = dependencyIDs
        self.winetricksVerbs = winetricksVerbs
        self.gamesToRegister = gamesToRegister
    }

    var isVanilla: Bool {
        dependencyIDs.isEmpty && winetricksVerbs.isEmpty && gamesToRegister.isEmpty
    }

    /// Installs the Steam client — eligible for the clone-from-donor fast
    /// path that skips the slow download/install chain.
    var installsSteam: Bool {
        winetricksVerbs.contains("steam")
    }
}

enum BottleTemplateCatalog {
    /// Curated presets, ordered from "do nothing extra" to "most loaded".
    /// Indices used as the picker's stable identity.
    static let all: [BottleTemplate] = [
        BottleTemplate(
            id: "vanilla",
            name: "Vanilla",
            summary: "Bare prefix. Add dependencies later from the bottle's page.",
            graphicsBackend: .off,
            dependencyIDs: [],
            winetricksVerbs: []
        ),
        BottleTemplate(
            id: "classic-d3d9",
            name: "Classic Games (D3D9)",
            summary: "DirectX 9 runtime for 2000s-era games. Wine's built-in graphics.",
            graphicsBackend: .off,
            dependencyIDs: ["directx-jun2010", "openal"],
            winetricksVerbs: []
        ),
        BottleTemplate(
            id: "modern-dxmt",
            name: "Modern Games (DXMT)",
            summary: "DirectX 11 via DXMT. Visual C++ + OpenAL pre-installed.",
            graphicsBackend: .dxmt,
            dependencyIDs: ["vcredist-x64", "vcredist-x86", "openal"],
            winetricksVerbs: []
        ),
        BottleTemplate(
            id: "steam-ready",
            name: "Steam Ready",
            summary: "Steam client + Visual C++ + corefonts on Sikarugir (renders Steam's CEF, free).",
            // Sikarugir (Wine 10) renders Steam's CEF login; Sikarugir 11 and
            // DXMT draw it black.
            // The clone fast-path already inherits it; this fixes a from-scratch
            // Steam install landing on the wrong (DXMT) backend.
            graphicsBackend: .sikarugir,
            dependencyIDs: ["vcredist-x64", "vcredist-x86"],
            winetricksVerbs: ["corefonts", "steam"],
            // Steam installs to "Program Files (x86)/Steam/Steam.exe" by
            // default. The flags:
            // - `-no-cef-sandbox` — required on macOS Wine; the CEF
            //   sandbox can't enter on a non-Linux/Windows host.
            // - `-cef-disable-gpu-compositing` — Steam's embedded
            //   Chromium can't drive the GPU compositor against Wine on
            //   macOS, so the login window paints as a black square
            //   without it. Disabling only the compositor (not GPU
            //   raster or D3D11) keeps CEF's text and QR-code rendering
            //   working — disabling GPU/D3D11 wholesale starves Skia
            //   and leaves the login frozen with no text + a stale QR.
            // - `-language english` — Wine's reported locale doesn't
            //   always map to a Steam language code, leaving the login
            //   form with empty input placeholders and a blank button.
            //   Forcing english loads the strings catalog deterministically.
            gamesToRegister: [
                GameRegistration(
                    name: "Steam",
                    executablePath: SteamPaths.exeRelative,
                    arguments: "-no-cef-sandbox -cef-disable-gpu-compositing -language english"
                )
            ]
        ),
        BottleTemplate(
            id: "modern-sikarugir",
            name: "Modern Games (DirectX 12)",
            summary: "DirectX 11 and 12 via Sikarugir, Fable's default engine. Visual C++ pre-installed.",
            graphicsBackend: .sikarugir,
            dependencyIDs: ["vcredist-x64", "vcredist-x86"],
            winetricksVerbs: []
        ),
    ]

    static let `default` = all[0]
}

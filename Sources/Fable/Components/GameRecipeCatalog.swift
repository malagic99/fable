import Foundation

/// A setup for a specific game: the backend + performance + a human note.
/// Fable's own are validated, unless `isConfirmed` says otherwise. The seed of Fable's compatibility knowledge
/// base — a recipe beats heuristics, and *adding a game is adding a line of
/// data*, not writing code, so the catalog can grow from community/agent
/// reports without touching logic.
struct GameRecipe: Codable, Hashable, Sendable {
    let name: String
    /// Lowercased executable basenames that identify this game.
    let executables: [String]
    let backend: GraphicsBackend
    let metalFX: Bool
    let frameRateCap: Int?
    let note: String
    /// Dependency ids from `DependencyCatalog` the game needs installed.
    let dependencies: [String]
    /// How PlayStation pads should reach the game, when testing showed it
    /// matters. nil = let Fable decide from the executable.
    let controllerMode: ControllerMode?
    /// Whether Fable has a tested session behind it. A file can't vouch for
    /// itself, so one that was read never is, and nothing is written about it.
    let isConfirmed: Bool

    private enum CodingKeys: String, CodingKey {
        case name, executables, backend, metalFX, frameRateCap, note, dependencies, controllerMode
    }

    init(
        name: String, executables: [String], backend: GraphicsBackend,
        metalFX: Bool, frameRateCap: Int?, note: String,
        dependencies: [String] = [], controllerMode: ControllerMode? = nil, isConfirmed: Bool = true
    ) {
        self.name = name
        self.executables = executables
        self.backend = backend
        self.metalFX = metalFX
        self.frameRateCap = frameRateCap
        self.note = note
        self.dependencies = dependencies
        self.controllerMode = controllerMode
        self.isConfirmed = isConfirmed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        executables = try container.decode([String].self, forKey: .executables)
        backend = try container.decode(GraphicsBackend.self, forKey: .backend)
        metalFX = try container.decode(Bool.self, forKey: .metalFX)
        frameRateCap = try container.decodeIfPresent(Int.self, forKey: .frameRateCap)
        note = try container.decode(String.self, forKey: .note)
        dependencies = try container.decodeIfPresent([String].self, forKey: .dependencies) ?? []
        controllerMode = try? container.decodeIfPresent(ControllerMode.self, forKey: .controllerMode)
        isConfirmed = false
    }

    /// The performance preset this recipe prescribes.
    var performance: PerformanceOptions {
        PerformanceOptions(metalHUD: false, metalFXUpscaling: metalFX, frameRateCap: frameRateCap)
    }

    /// A one-line summary of the prescribed config (for the banner).
    var configSummary: String {
        var parts = [backend.shortName]
        if let frameRateCap { parts.append("\(frameRateCap) fps cap") }
        if metalFX { parts.append("MetalFX") }
        let prefix = isConfirmed ? "Tested:" : L10n.string("recipe.suggested")
        var summary = prefix + " " + parts.joined(separator: " + ") + "."
        let depNames = dependencies.compactMap { id in
            DependencyCatalog.all.first { $0.id == id }?.name
        }
        if !depNames.isEmpty {
            summary += " Needs: " + depNames.joined(separator: ", ") + "."
        }
        return summary
    }

    /// Surfaced through the existing compatibility banner as an info note.
    var finding: CompatibilityFinding {
        CompatibilityFinding(
            id: "recipe", severity: .info,
            title: isConfirmed ? "Known setup: \(name)" : L10n.string("recipe.unconfirmed", name), detail: note, suggestion: configSummary
        )
    }
}

enum GameRecipeCatalog {
    /// Curated setups validated on real hardware. Keyed by executable
    /// basename (lowercased). Grow this freely — it's pure data.
    static let all: [GameRecipe] = [
        GameRecipe(
            name: "Balatro", executables: ["balatro.exe"],
            backend: .sikarugir, metalFX: false, frameRateCap: nil,
            note: "LÖVE2D/SDL2 game, runs on the Sikarugir D3DMetal path inside a Steam bottle. Keep Retina mode OFF — SDL games render into a corner with it on."
        ),
        GameRecipe(
            name: "DEATHLOOP", executables: ["deathloop.exe"],
            backend: .sikarugir, metalFX: true, frameRateCap: 60,
            note: "D3D12 AAA. Cap to 60 + MetalFX to hold steady FPS against unified-memory creep over a long session; drop in-game texture quality a notch if it still decays."
        ),
        GameRecipe(
            name: "Ready or Not", executables: ["readyornot.exe", "readyornot-win64-shipping.exe"],
            backend: .sikarugir, metalFX: true, frameRateCap: 120,
            note: "UE4, launched through Steam in the bottle. Validated ~4 h on an M4 Pro (24 GB) at a 120 fps cap with MetalFX. If a long session starts to slip, drop the cap to 60 — same fix as DEATHLOOP."
        ),
        GameRecipe(
            name: "S.T.A.L.K.E.R. 2", executables: ["stalker2.exe", "stalker2-win64-shipping.exe"],
            backend: .sikarugir, metalFX: true, frameRateCap: 60,
            note: "UE5 D3D12. Must use Sikarugir: DXVK has no DirectX 12, and vkd3d-proton, which adds it elsewhere, has no production macOS support. Cap to 60 + MetalFX on unified-memory machines; drop textures a notch if pressure climbs.",
            dependencies: ["vcredist-x64", "vcredist-x86"]
        ),
        // Placeholder entry, on the developer's word that it runs well: only
        // the backend is stated (the Steam bottle it ran in is Sikarugir).
        // Cap, MetalFX and playtime get added once they're recorded; until
        // then it is a suggestion and earns no label.
        GameRecipe(
            name: "ACE COMBAT 7: SKIES UNKNOWN", executables: ["ace7game.exe"],
            backend: .sikarugir, metalFX: false, frameRateCap: nil,
            note: "UE4, launched through Steam in a Sikarugir bottle. Reported running well on Apple Silicon (Oct 2026); recommended frame cap and MetalFX not recorded yet.",
            isConfirmed: false
        ),
        // Validated by hand on the same runtime (Nov 2026, M4 Pro): menus,
        // movies and the first mission's intro cutscene. Cap and MetalFX
        // aren't recorded yet — fill them in from a real session.
        GameRecipe(
            name: "ACE COMBAT 8: WINGS OF THEVE", executables: ["acecombat8.exe"],
            backend: .sikarugir11, metalFX: false, frameRateCap: nil,
            note: "Tested up to the first mission. UE5 D3D12 with Denuvo — needs Sikarugir 11: on Wine 10 it crashes at Denuvo's first check (page fault at 0x27F0…). Start Steam in the bottle first; the game relaunches itself through Steam and Easy Anti-Cheat, which runs in its offline mode on Wine, so single-player works and online play doesn't. The first launch compiles shaders for a few minutes."
        ),
        GameRecipe(
            name: "Ace Combat 3 Remix", executables: ["ac3r.exe"],
            backend: .sikarugir, metalFX: true, frameRateCap: 60,
            note: "D3D12 PC port (development build). Validated ~3 h on an M4 Pro (24 GB). In settings.exe turn OFF ray tracing and DLSS — DLSS isn't available on a Mac GPU, and with them on the game crashes 1–3 minutes into a mission. It reads controllers through XInput only, so Fable presents PlayStation pads to it as an Xbox controller.",
            controllerMode: .xbox
        ),
    ]

    // Adding an entry: only from a REAL tested setup — read the bottle's
    // bottle.json (backend/override + performance) and game-stats.json
    // (tracked playtime), don't work from memory; configSummary literally
    // prints "Tested:". One you can't defend with playtime is not confirmed.

    /// The recipe matching a game's executable path (by basename), if any.
    /// Robust to both `/` (Fable's stored form) and `\` (Windows) separators.
    static func recipe(forExecutablePath path: String) -> GameRecipe? {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let exe = (normalized as NSString).lastPathComponent.lowercased()
        guard !exe.isEmpty else { return nil }
        return all.first { $0.executables.contains(exe) }
    }
}

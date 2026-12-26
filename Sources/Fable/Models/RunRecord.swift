import Foundation

/// One time a game was started, from Fable or from Steam: what ran, on what,
/// and how it ended. Facts only; nothing here says whether the game works.
///
/// It uses the words of ``CheckResult`` where they mean the same. Described in
/// docs/RESULTS.md. Fields added later have to be optional, or older files
/// stop loading.
struct RunRecord: Codable, Equatable, Sendable {
    static let formatName = "fable.run", currentSchemaVersion = 1

    /// How it ended, which isn't a verdict.
    enum Ending: String, Codable, Sendable {
        /// The program Fable started ended by itself. `exitCode` says how.
        case exited
        /// The user pressed Stop.
        case interrupted
        /// That program ended and another one went on with the game: Steam
        /// started it again, or a launcher its real program. Fable doesn't
        /// know how that one ended.
        case handedOver
        /// Fable quit or died first.
        case notWatched
    }

    struct Game: Codable, Equatable, Sendable {
        var id: UUID
        var name: String
        /// "Steam build 25767184". Left out when only a guess was possible.
        var version: String?
    }

    var format = Self.formatName
    var schemaVersion = Self.currentSchemaVersion
    var runID: UUID
    /// ``steam`` when it was started inside Steam, and is known from Steam's
    /// own log. `environment` and `log` are then those of that Steam, which
    /// the game shared. nil: Fable started it.
    var startedBy: String?
    var game: Game
    var startedAt: Date
    /// How long the program Fable started ran, without the time the Mac was
    /// asleep. Never a guess.
    var durationSeconds: Double?
    /// nil while it runs.
    var ending: Ending?
    /// The program's, or the signal that ended Wine: the number the game's
    /// page shows.
    var exitCode: Int32?
    /// Wine's own line about a crash.
    var crash: String?
    /// ``GameDoctor`` ids. nil: it hasn't looked.
    var findings: [String]?
    /// What drew the picture, if the log says so. See ``RendererLine``.
    var renderer = Self.unknown
    /// "playStation" or "xbox", a ``ControllerMode``: how the bottle handed on
    /// PlayStation pads. Nothing about whether the game used one.
    var controllerMode = Self.unknown
    /// Component id to the version the bottle is pinned to, which wasn't
    /// there. `environment.engines` has the one used instead.
    var missingPins: [String: String] = [:]
    /// Whether the game was given any. Never which.
    var hasLaunchArguments: Bool
    /// The log's file name, cleaned like every other name here.
    var log: String
    /// `variables` stays empty: `variableNames` has the names.
    var environment: CheckResult.Environment

    static let unknown = "unknown", steam = "steam"

    /// From here on a run says that the game's version works on the engine.
    static let longEnough: Double = 5 * 60

    /// The engine and the game's version, if it ran well there: long enough,
    /// and it ended without a crash. That it looked right, nobody checked.
    var ranWellOn: (engineKey: String, version: String)? {
        guard ending == .exited || ending == .interrupted, (durationSeconds ?? 0) >= Self.longEnough, crash == nil,
              exitCode.map({ !GameLauncher.endedAbnormally($0) }) ?? (ending == .interrupted), let version = game.version,
              let backend = environment.backend,
              let key = BottleRuntime(pins: environment.engines.mapValues(\.version)).engineKey(for: backend) else { return nil }
        return (key, version)
    }

    /// Longest name kept, and most names of variables.
    static let longestName = 200, mostNames = 50
}

/// Reads from a log which renderer drew the picture.
///
/// Only DXVK and Wine's own Direct3D print a line about themselves. D3DMetal
/// and DXMT print nothing (engine tests of Sikarugir 10, 11 and DXMT,
/// 2026-12-25), so on their backends a line of another renderer can be a
/// launcher's or Steam's, and what the game used stays unknown.
enum RendererLine {
    static let bytesRead = 4 * 1024 * 1024

    static func renderer(inLog text: String, backend: GraphicsBackend) -> String {
        guard backend == .off || backend == .dxvk else { return RunRecord.unknown }
        var found = Set<String>()
        for line in GameDoctor.withoutFableLines(text).split(whereSeparator: \.isNewline) {
            if line.contains("wined3d") {
                if line.contains("Using the Vulkan renderer") { found.insert("wined3d-vulkan") }
                if line.contains("Using the OpenGL renderer") { found.insert("wined3d-opengl") }
            } else if line.hasPrefix("info:"), line.contains(" DXVK: ") {
                found.insert("dxvk")
            }
        }
        // Two of them, and it can't be told which was the game's.
        return found.count == 1 ? found.first! : RunRecord.unknown
    }

    static func renderer(inLogAt url: URL, backend: GraphicsBackend) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return RunRecord.unknown }
        defer { try? handle.close() }
        // A longer log could name another one further on.
        guard let data = try? handle.read(upToCount: bytesRead + 1), data.count <= bytesRead else { return RunRecord.unknown }
        return renderer(inLog: String(decoding: data, as: UTF8.self), backend: backend)
    }
}

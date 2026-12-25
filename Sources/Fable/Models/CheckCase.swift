import Foundation

/// A run that can be repeated: which engine, which program, with what. Every
/// run writes its own as `case.json`; the ones in cases/ are written by hand.
/// It has no field for a URL, a path on this Mac or a shell command.
struct CheckCase: Codable, Equatable, Sendable {
    enum ProgramKind: String, Codable, Sendable { case engineTest, benchmark, file, game }

    struct Program: Codable, Equatable, Sendable {
        var kind: ProgramKind
        /// A bare file name, for `file` and `game`.
        var name: String?
        var sha256: String?
        var arguments: [String]?
        var expectedExitCode: Int32?
    }

    /// A game in one of the lab's bottles, for `game`. The rest of what starts
    /// it is `backend` and `environment`: all of its variables. They and the
    /// arguments can hold a password, and no answer or result repeats them.
    struct GameReference: Codable, Equatable, Sendable {
        var bottleID: UUID
        var gameID: UUID
        /// For people.
        var name: String?
        /// In the bottle's drive_c.
        var programPath: String
        /// Written as in Fable's settings: "-windowed \"two words\"".
        var arguments: String?
        /// ``LabGame/stateID()`` of the bottle before the run. Left out:
        /// whatever it is now.
        var stateID: String?
        /// Runs in the bottle itself, not in a copy, so that changes stay.
        var inBottle: Bool?
        /// How long the game has to stay once it has a window.
        var watchSeconds: Double?
    }

    struct Outcome: Codable, Equatable, Sendable {
        var id: String
        var status: CanaryStatus
        var code: String?
    }

    var format = "fable.case"
    var schemaVersion = 1
    var id: String
    var title: String
    var backend: GraphicsBackend
    /// By component id. Left out, or without a `filesID`: the installed one.
    var engines: [String: CheckResult.Engine]?
    var program: Program
    var game: GameReference?
    var environment: [String: String]?
    /// For `game`: how long it may take until there is a window.
    var timeoutSeconds: Double?
    /// Every step of the run this was written by.
    var observed: [Outcome]?
}

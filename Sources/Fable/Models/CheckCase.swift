import Foundation

/// A run that can be repeated: which engine, which program, with what. Every
/// run writes its own as `case.json`; the ones in cases/ are written by hand.
/// It has no field for a URL, a path on this Mac or a shell command.
struct CheckCase: Codable, Equatable, Sendable {
    enum ProgramKind: String, Codable, Sendable { case engineTest, benchmark, file }

    struct Program: Codable, Equatable, Sendable {
        var kind: ProgramKind
        /// A bare file name, for `file`.
        var name: String?
        var sha256: String?
        var arguments: [String]?
        var expectedExitCode: Int32?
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
    var environment: [String: String]?
    var timeoutSeconds: Double?
    /// Every step of the run this was written by.
    var observed: [Outcome]?
}

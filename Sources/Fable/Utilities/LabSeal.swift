import Foundation

/// Limits a command to its lab, by macOS itself: no writing elsewhere, no
/// access to the real data folder, no connections to other computers, no
/// opening of apps or web pages. Wine and everything else the command starts
/// inherit them, but for `ps`.
///
/// They stop mistakes, not a hostile program. It can still
/// - read every other file of the user's, and leave it in the lab
/// - change files of other programs in the temporary folders
/// - end the user's other programs
/// - have macOS do something for it: a service, such as the one that looks up
///   names on the internet, runs outside the limits
/// - take connections from other computers
///
/// docs/CLI.md says the same: keep them together.
enum LabSeal {
    /// Says that the limits were asked for. Never taken as proof of them.
    private static let marker = "FABLE_LAB_SEALED"
    private static let sandbox = URL(filePath: "/usr/bin/sandbox-exec")

    /// The account's own data folder, and the spare one that CFFIXED_USER_HOME
    /// puts in its place.
    private static var protected: [URL] { [AppPaths.realApplicationSupport, AppPaths.usualApplicationSupport] }

    /// Starts this program again under the limits, in the same process, and
    /// returns only once they hold. Throws a `LabError` otherwise. Call it
    /// before any thread or task starts.
    /// - `isNew`: the lab is still to be made.
    /// - `readsRealData`: for the commands that copy something out of the real
    ///   data folder. Nothing they start can write there either.
    /// - `arguments`: all of the program's, its own name first.
    static func enter(lab: URL, isNew: Bool, readsRealData: Bool, arguments: [String]) throws {
        if getenv(marker) != nil {
            // Not for the programs this one starts.
            unsetenv(marker)
            guard protected.allSatisfy({ isHolding(realData: $0) && (readsRealData || refuses(R_OK, to: $0)) })
            else { throw LabError.sealUnavailable }
            return
        }
        // A lab that is the home folder would leave everything in it open.
        try Lab.checkAllowed(lab)
        let root = isNew ? lab.asOnDisk : try Lab(existing: lab).root
        guard let root, let program = Bundle.main.executablePath,
              let limits = limits(lab: root, protected: protected, readsRealData: readsRealData),
              // Once this program is replaced, it can't report a failure.
              canApply(limits)
        else { throw LabError.sealUnavailable }
        setenv(marker, "1", 1)
        let all = [sandbox.path] + limits + [program] + arguments.dropFirst()
        execv(sandbox.path, all.map { strdup($0) } + [nil])
        unsetenv(marker)
        throw LabError.sealUnavailable
    }

    /// Whether macOS refuses to write to the real data folder, or to the home
    /// folder when there is no such folder.
    static func isHolding(realData: URL) -> Bool { refuses(W_OK, to: realData) }

    private static func refuses(_ use: Int32, to folder: URL) -> Bool {
        if access(folder.path, use) == 0 { return false }
        // Only the limits give this error. A plain lack of permission is EACCES.
        if errno == EPERM { return true }
        return errno == ENOENT && access(AppPaths.accountHome.path, W_OK) != 0 && errno == EPERM
    }

    /// What sandbox-exec wants before the program to run; nil when it can't be
    /// said where one of the folders really is. Paths are handed over beside
    /// the rules, so no character in them can change a rule.
    static func limits(lab: URL, protected: [URL], readsRealData: Bool) -> [String]? {
        let real = protected.compactMap(\.asOnDisk)
        guard real.count == protected.count else { return nil }
        let names = real.indices.map { "REAL\($0)" }
        // The last rule that fits decides. `ps` runs as root, which macOS
        // refuses under any limits, and without it Fable sees no program
        // running. It only lists them. What macOS opens for a program, or does
        // when asked by an Apple event, happens outside the program's limits.
        let rules = """
            (version 1)
            (allow default)
            (deny file-write*)
            (allow file-write* (subpath (param "LAB")) (subpath "/private/tmp") (subpath "/private/var/folders") (subpath "/dev"))
            (deny \(readsRealData ? "" : "file-read* ")file-write* \(names.map { "(subpath (param \"\($0)\"))" }.joined(separator: " ")))
            (deny network-outbound (remote ip))
            (deny lsopen)
            (deny appleevent-send)
            (allow process-exec* (literal "/bin/ps") (with no-sandbox))
            """
        let folders = [("LAB", lab)] + zip(names, real)
        return folders.flatMap { ["-D", "\($0.0)=\($0.1.path)"] } + ["-p", rules]
    }

    /// False inside another sandbox, for one.
    private static func canApply(_ limits: [String]) -> Bool {
        let trial = Process()
        trial.executableURL = sandbox
        trial.arguments = limits + ["/usr/bin/true"]
        trial.standardOutput = FileHandle.nullDevice
        trial.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        trial.terminationHandler = { _ in ended.signal() }
        guard (try? trial.run()) != nil else { return false }
        guard ended.wait(timeout: .now() + 10) == .success else {
            trial.terminate()
            return false
        }
        return trial.terminationStatus == 0
    }
}

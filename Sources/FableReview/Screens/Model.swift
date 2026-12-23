import Foundation

/// Whether a game will run, in the words the list uses.
enum Runs: String, CaseIterable, Codable {
    case likely = "Likely to run", mac = "Has a Mac version", might = "Might run"
    case unknown = "No answer yet", no = "Won’t run"
}

struct Game: Identifiable, Codable, Hashable {
    let id: Int
    var name: String
    var runs: Runs
    var why: String
    var owners: [Int] = [0]
    var steamMinutes = 0
    var sizeGB = 10.0
    var hasArt = true

    var installed = false
    var minutes = 0
    var lastPlayed: Date?
    var usualStart: Int?
    var crashed = false
    /// What the log said about the crash, or nil when Fable recognised nothing.
    var clue: String?
    /// The player's own answer after playing. Only they can know.
    var played: String?
    static let answers = ["Properly", "Not quite"]

    var bottle = "Steam Ready"
    var cap = "60 fps, steady"
    var pad = "Automatic"
    var graphics = "Chosen by Fable"
    var metalFX = "Same as the bottle"
    var lowMemory = false
    var options = ""
    var environment = ""

    var section: String { !installed ? runs.rawValue : lastPlayed == nil ? "Installed" : "Played" }
    static let sections = ["Played", "Installed"] + Runs.allCases.map(\.rawValue)
}

struct Bottle: Identifiable, Codable, Hashable {
    var id: String { name }
    var name: String
    var engine = "Wine 10"
    var cap = "60 fps, steady"
    var graphics = "D3DMetal"
    var pads = "Act as Xbox"
    var windows = "Windows 10"
    var retina = false, overlay = false, metalFX = false, newest = true
    var undo: String?
    /// Just the day of the undo point, for a button.
    var undoDay: String { undo.flatMap { $0.split(separator: ",").first.map(String.init) } ?? "before" }
}

enum LaunchStep: String, CaseIterable {
    case steam = "Starting Steam", signIn = "Signing in", game = "Opening the game"
}

struct Launch {
    enum State: Equatable { case starting, open, quit(minutes: Int), cancelled, crashed }
    let game: Int
    let began = Date()
    var stepBegan = Date()
    var times: [Int] = []
    var state = State.starting
    var needsSignIn = false
    var live: Bool { state == .starting || state == .open }
}

struct Install {
    var fraction = 0.0
    var speed = 0.0
    var secondsLeft = 0
    var phase = "Downloading"
    var problem: String?
}

/// What Fable found out about a game that misbehaves. `fix` is a graphics
/// setting to try, and is nil when Fable doesn't know: it never guesses.
struct Diagnosis {
    var checks: [Check], answer: String, fix: String?
}
struct Check: Identifiable {
    let id = UUID()
    var title: String, detail: String, ok = true
}

enum InstallEvent { case progress(Install), done, failed(String) }
enum LaunchEvent { case began(LaunchStep), needsSignIn, finished(LaunchStep), open, crashed(clue: String?) }
enum SetupEvent { case began(Int), progress(Double), finished(Int), failed(Int, String) }

/// Everything the screens need from whatever runs the games. The review app
/// passes a pretend one; Fable passes its real managers.
@MainActor protocol PlayEngine: AnyObject {
    /// Well-known games and whether they run, for someone with no library yet.
    var known: [Game] { get }
    func install(_ game: Game) -> AsyncStream<InstallEvent>
    func launch(_ game: Game, signedIn: @escaping @MainActor () -> Bool) -> AsyncStream<LaunchEvent>
    func setUp(steps: Int, download: Int) -> AsyncStream<SetupEvent>
    func diagnose(_ game: Game) -> Diagnosis
    func pause(_ seconds: Double) async
}

func playTime(_ m: Int) -> String {
    if m < 2 { return "under a minute" }
    if m < 60 { return "\(m) minutes" }
    let h = Double(m) / 60
    return h >= 20 ? "\(Int(h.rounded())) hours" : (h.rounded() == h ? "\(Int(h))" : String(format: "%.1f", h)) + (m == 60 ? " hour" : " hours")
}
func dayName(_ d: Date) -> String {
    let c = Calendar.current
    if c.isDateInToday(d) { return "today" }
    if c.isDateInYesterday(d) { return "yesterday" }
    return d.formatted(.dateTime.day().month(.wide))
}
func sizeName(_ gb: Double) -> String { gb < 1 ? "\(Int(gb * 1000)) MB" : "\(Int(gb.rounded())) GB" }

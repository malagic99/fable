import Foundation

/// The new interface's own types. They hold what a screen shows, worked out
/// from Fable's managers; nothing here is saved or edited directly.

/// Whether a game will run, in the words the list uses.
enum Runs: String, CaseIterable, Codable {
    case likely = "Likely to run", might = "Might run", unknown = "No answer yet", no = "Won’t run"
}

/// One line in the list: a game in a bottle, a Mac game, or one the player
/// owns on Steam and hasn't installed.
struct Item: Identifiable, Hashable {
    enum Place: Hashable {
        case bottle(Bottle.ID, Game.ID)
        case mac(NativeGame.ID)
        case steam
    }
    /// A bottle the same game is installed in.
    struct Copy: Hashable { let bottle: Bottle.ID, name: String }

    let id: String
    var name: String
    /// What Fable files its pictures under, when the list calls it something else.
    var filedAs: String?
    var pictureName: String { filedAs ?? name }
    var place: Place
    var steamID: Int?
    var runs = Runs.unknown
    var why = ""
    var owners: [String] = []
    var steamMinutes = 0
    var seconds = 0.0
    var lastPlayed: Date?
    var running = false
    /// What went wrong last time, in a few words. Empty when Fable recognised nothing.
    var crash: String?
    /// Steam, Epic and the like: programs that hold games.
    var isStore = false
    var copies: [Copy] = []
    /// Installed by the Steam in its bottle, so Steam is what removes it.
    var fromSteam = false

    var installed: Bool { place != .steam }
    var isMac: Bool { if case .mac = place { true } else { false } }
    var section: String {
        if isStore { return "Game stores" }
        return !installed ? runs.rawValue : lastPlayed == nil ? "Installed" : "Played"
    }
    static let sections = ["Played", "Installed", "Game stores"] + Runs.allCases.map(\.rawValue)
    static let answers = ["Properly", "Not quite"]
}

enum LaunchStep: String, CaseIterable {
    case ready = "Getting it ready", steam = "Signing in to Steam", game = "Opening the game"
}

struct Launch {
    enum State: Equatable { case starting, open, ended(minutes: Int), cancelled, crashed, failed(String) }
    let game: String
    let steps: [LaunchStep]
    let began = Date()
    var step = LaunchStep.ready
    var stepBegan = Date()
    /// Seconds each finished step took.
    var times: [LaunchStep: Int] = [:]
    var state = State.starting
    /// The game's window, once one appeared.
    var window: Int32?
    var live: Bool { state == .starting || state == .open }
}

/// Where Steam is with a download, read from its own files.
struct SteamInstall: Equatable {
    var done: Int64 = 0, total: Int64 = 0
    var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }

    /// From an `appmanifest_<id>.acf`; nil once the game is fully installed.
    static func parse(_ text: String) -> (id: Int, install: SteamInstall)? {
        func number(_ key: String) -> Int64? { SteamAppManifest.value(of: key, in: text).flatMap(Int64.init) }
        guard let id = number("appid"), let flags = number("StateFlags"),
              flags & Int64(SteamLibrarySync.fullyInstalledFlag) == 0 else { return nil }
        return (Int(id), SteamInstall(done: number("BytesDownloaded") ?? 0, total: number("BytesToDownload") ?? 0))
    }
}

/// What Fable found out about a game that misbehaves. `fix` is a graphics
/// choice to try, and is nil when Fable doesn't know: it never guesses.
struct Diagnosis {
    var checks: [Check], answer: String, fix: GraphicsBackend?
}
struct Check: Identifiable {
    let id = UUID()
    var title: String, detail: String, ok = true
}

func playTime(minutes m: Int) -> String {
    if m < 2 { return "under a minute" }
    if m < 60 { return "\(m) minutes" }
    let h = Double(m) / 60
    return h >= 20 ? "\(Int(h.rounded())) hours" : (h.rounded() == h ? "\(Int(h))" : String(format: "%.1f", h)) + (m == 60 ? " hour" : " hours")
}
func dayName(_ d: Date) -> String {
    let c = Calendar.current
    if c.isDateInToday(d) { return "today" }
    if c.isDateInYesterday(d) { return "yesterday" }
    return c.isDate(d, equalTo: .now, toGranularity: .year) ? d.formatted(.dateTime.day().month(.wide)) : d.formatted(.dateTime.day().month(.wide).year())
}
extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

import Foundation

/// Takes what is nobody else's business out of text that may leave this Mac:
/// names, the home folder, accounts, passwords and keys. For the run records
/// and problem reports (``RunRecord``, ``ProblemReport``).
///
/// It knows some values and guesses the rest by how they look, so it can miss
/// one. That is why a report is always shown before it is saved.
struct PrivateDetails: Sendable {
    /// The home folder's path.
    var home: String
    /// What the user and this Mac are called.
    var names: [String]
    /// What they are called too, but only where it stands as a word, written
    /// just like this: a first or last name can be part of an ordinary one.
    var words: [String] = []
    /// Launch arguments, environment values and account names that are known.
    var secrets: [String] = []

    static let person = "[name]", removed = "[removed]"

    /// The user's own.
    static let current: PrivateDetails = {
        var host = [CChar](repeating: 0, count: 256)
        gethostname(&host, host.count - 1)
        let mac = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return of(
            home: FileManager.default.homeDirectoryForCurrentUser, user: NSUserName(), fullName: NSFullUserName(),
            mac: mac.components(separatedBy: ".")[0])
    }()

    static func of(home: URL, user: String, fullName: String, mac: String) -> PrivateDetails {
        // Windows programs see only so much of the Mac's name, in capitals. A
        // name that isn't cut is known already, so what is left of a longer
        // one is always too long to be an ordinary word.
        let windowsLength = 15
        let cut = mac.count > windowsLength ? [String(mac.prefix(windowsLength))] : []
        let parts = fullName.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .letters.inverted) }
        var words: Set<String> = []
        if let first = parts.first, first.count >= 4 {
            words = [first.capitalized, first.uppercased()]
            if !namesThatAreWords.contains(first.lowercased()) { words.formUnion([first, first.lowercased()]) }
        }
        // Too many last names are ordinary words to look for small letters.
        if parts.count > 1, let last = parts.last, last.count >= 3 {
            words.formUnion([last.capitalized, last.uppercased()] + (last == last.lowercased() ? [] : [last]))
        }
        return PrivateDetails(
            home: home.path, names: [user, fullName, home.lastPathComponent, mac] + cut, words: words.sorted())
    }

    // MARK: Cleaning

    /// For a name somebody typed, and for text Fable wrote: takes out people,
    /// accounts and the home folder, and leaves everything else alone.
    func cleaned(_ text: String) -> String {
        var text = CommandMode.shorteningHome(home, in: text)
        for (pattern, replacement) in Self.people { text = Self.replace(pattern, in: text, with: replacement) }
        // The longest first; a first name is part of others.
        let known = names.map { ($0, false) } + words.map { ($0, true) }
        for (name, isWord) in known.sorted(by: { $0.0.count > $1.0.count }) {
            guard let pattern = Self.pattern(forName: name, isWord: isWord) else { continue }
            text = Self.replace(pattern, in: text, with: Self.person)
        }
        return text
    }

    /// For what a program printed: also takes out whatever may be a secret.
    func cleanedOutput(_ text: String) -> String {
        var text = text
        // The known ones first, while they still stand there in one piece.
        // Wine writes a program's text with its backslashes doubled.
        let known = secrets + secrets.map { $0.replacingOccurrences(of: #"\"#, with: #"\\"#) }
        for secret in Set(known).sorted(by: { ($0.count, $0) > ($1.count, $1) }) {
            text = text.replacingOccurrences(of: secret, with: Self.removed, options: .caseInsensitive)
        }
        for (pattern, replacement) in Self.keys { text = Self.replace(pattern, in: text, with: replacement) }
        return cleaned(text)
    }

    private static func replace(_ pattern: String, in text: String, with replacement: String) -> String {
        text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }

    /// nil for a name that says nothing about anyone, such as “wine”: taking
    /// that out would only spoil the text. A short name counts as a word of
    /// its own, a longer one wherever it stands.
    private static func pattern(forName name: String, isWord: Bool) -> String? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard name.count >= 2, !ordinaryNames.contains(name.lowercased()) else { return nil }
        let literal = NSRegularExpression.escapedPattern(for: name)
        if name.count >= 5 && !isWord { return "(?i)\(literal)" }
        // Wine writes a line break or tab as `\n`, `\r` or `\t`: that letter
        // isn't part of the name behind it.
        return (isWord ? "" : "(?i)") + #"(?:(?<![\p{L}\p{N}])|(?<=\\[nrt]))\#(literal)(?![\p{L}\p{N}])"#
    }

    /// First names that are ordinary words in small letters, in the languages
    /// Fable has. Those words stay; with a capital they are taken out.
    private static let namesThatAreWords: Set<String> = [
        "amber", "angel", "april", "august", "autumn", "basil", "bill", "blanca", "blaze", "bond", "buck", "cash",
        "chance", "chase", "christian", "clara", "clay", "cliff", "colt", "cooper", "crystal", "daisy", "dawn", "dean",
        "destiny", "domingo", "drew", "duke", "earl", "faith", "frank", "gene", "genesis", "ginger", "grace", "grant",
        "harmony", "heather", "herb", "holly", "honor", "hope", "hunter", "iris", "jack", "jade", "jewel", "journey",
        "julio", "junior", "justice", "king", "lance", "leon", "lily", "linda", "luna", "major", "marco", "marina",
        "mark", "mason", "melody", "mercy", "miles", "norm", "nova", "olive", "page", "parker", "patience", "pearl",
        "penny", "pilar", "prince", "rich", "river", "robin", "rocky", "rosa", "rose", "ruby", "rusty", "sage", "sandy",
        "serena", "skip", "stone", "summer", "trinity", "vera", "victor", "victoria", "viola", "violet", "ward", "will",
        "wolf",
    ]

    private static let ordinaryNames: Set<String> = [
        "wine", "steam", "fable", "windows", "game", "games", "gamer", "player", "user", "users", "admin", "apple",
        "mac", "macbook", "localhost", "drive", "program", "test", "guest", "root", "home", "crossover", "runner",
    ]

    private static let people: [(String, String)] = [
        // A profile or home folder of any name: a bottle can come from
        // another Mac. With one backslash or two.
        (#"(?i)((?:/|\\+)users(?:/|\\+))(?!(?:public|shared|crossover|steamuser)\b)(?:[^/\\"'<>|:\r\n]{1,64}(?=[/\\])|[^/\\"'<>|:\s]+)"#,
         "$1\(person)"),
        // Steam's number for an account, in its three forms and as a folder.
        (#"(?<!\d)7656119\d{10}(?!\d)"#, removed),
        (#"(?i)\[?U:1:\d+\]?"#, removed),
        (#"(?i)STEAM_[0-5]:[01]:\d+"#, removed),
        (#"(?i)(userdata(?:/|\\+))\d+"#, "$1\(removed)"),
        // E-mail addresses. Only tried where a word begins, like `token=…`
        // below: from every letter of a long line it took minutes.
        (#"(?<![\w.+-])[\w.+-]+@[\w-]+(?:\.[\w-]+)+"#, removed),
    ]

    private static let keys: [(String, String)] = {
        let word = #"[\w.-]*(?:token|passw(?:or)?d|passwd|passphrase|\bpwd|secret|api[_-]?key|access[_-]?key|private[_-]?key|licen[sc]e[_-]?key|credential|cookie|ticket|\bauth\b|auth[_-]?(?:key|code|ticket)|session[_-]?(?:id|key)|jwt|account(?:[_-]?(?:name|id))?|user[_-]?(?:name|id)|login|persona(?:[_-]?name)?|steam[_-]?id)[\w-]*"#
        let value = #"(?:"[^"\r\n]*"?|'[^'\r\n]*'?|[^\s"',;&]+)"#
        return [
            // An address that has a name and password in it.
            (#"(?i)(\b[a-z][a-z0-9+.-]*://)[^/\s@]+@"#, "$1\(removed)@"),
            (#"(?i)\b(bearer|basic)\s+[\w.~+/=-]{8,}"#, "$1 \(removed)"),
            // `token=…`, `"password": "…"`, `Authorization: …`
            (#"(?i)(\bauthorization"?\s*[:=]\s*)[^\r\n]+"#, "$1\(removed)"),
            (#"(?i)((?<![\w.-])\#(word)"?\s*[:=]\s*)\#(value)"#, "$1\(removed)"),
            // `"AccountName"   "…"`, as Steam's files have it, and `-login …`.
            (#"(?i)("\#(word)"\s+)"[^"\r\n]*""#, "$1\"\(removed)\""),
            (#"(?i)((?<!\S)[-/+]{1,2}\#(word)\s+)\#(value)"#, "$1\(removed)"),
            // Steam names the account it signs in: “Logging on 'name'”.
            (#"(?i)(\blog(?:ging|ged)?[ _-]?(?:on|in|into|off|out)\b[^'"\r\n]{0,24})(?:'[^'\r\n]*'|"[^"\r\n]*")"#, "$1\(removed)"),
            // What only a machine would write: a signed web token, and long
            // runs of letters and digits. DirectX's own names are long too.
            (#"\beyJ[\w-]{6,}(?:\.[\w-]+){0,2}"#, removed),
            (#"\b(?!I?D3D|I?DXGI|MTL|vk|NVSDK)(?=[A-Za-z]*\d)(?=\d*[A-Za-z])[A-Za-z0-9]{24,}\b={0,2}"#, removed),
        ]
    }()

    // MARK: Known secrets

    /// Knows the game's own launch arguments and variables too.
    func knowing(arguments: [String], environment: [String: String], accounts: [String] = []) -> PrivateDetails {
        var copy = self
        // Of `-key=value` the value alone may turn up elsewhere.
        let arguments = arguments.flatMap { argument in
            [argument] + argument.split(separator: "=", maxSplits: 1).dropFirst().map(String.init)
        }
        copy.secrets += (arguments + environment.values).filter(Self.mayBeSecret)
        copy.names += accounts
        return copy
    }

    /// Whether a value is worth hiding. Short ones and plain settings would
    /// only take words out of the log that matter there.
    private static func mayBeSecret(_ value: String) -> Bool {
        value.count >= 4 && !plainValues.contains(value.lowercased()) && !value.lowercased().hasSuffix(".exe")
    }

    private static let plainValues: Set<String> = [
        "true", "false", "none", "null", "auto", "info", "warn", "warning", "error", "debug", "trace", "enabled",
        "disabled", "default", "windowed", "-windowed", "fullscreen", "-fullscreen", "game", "wine", "steam",
    ]
}

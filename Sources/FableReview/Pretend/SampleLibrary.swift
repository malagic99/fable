import Foundation

/// A made-up player's library. The games are real and public; the hours,
/// owners and answers are invented for testing.
enum SampleLibrary {
    /// Games this made-up world has tested on a Mac.
    private static let onMac: Set<Int> = [620, 1091500, 292030, 220, 391540, 1593500, 550]
    private static func g(_ id: Int, _ n: String, _ r: Runs, _ gb: Double, _ hours: Int = 0, _ o: [Int] = [0]) -> Game {
        // Every answer says where it comes from, in words anyone can weigh.
        let why = switch r {
        case .likely: onMac.contains(id) ? "It was tested on a Mac, and Fable uses the same settings." : "It runs well on Linux, which plays Windows games in a similar way. Fable has no Mac test of it yet."
        case .mac: "Steam lists a Mac version, so that’s the one to get."
        case .might: "Players on Linux had to change settings to get it going. If it doesn’t work for you, uninstall it."
        case .unknown: "Fable found no tests or reports for this one. If it doesn’t work for you, uninstall it."
        case .no: "Its protection against cheaters only works on Windows, and no setting changes that."
        }
        return Game(id: id, name: n, runs: r, why: why, owners: o, steamMinutes: hours * 60, sizeGB: gb)
    }
    static let all: [Game] = [
        g(1174180, "Red Dead Redemption 2", .likely, 120, 64), g(620, "Portal 2", .likely, 12, 21, [0, 1]), g(1091500, "Cyberpunk 2077", .likely, 70, 48),
        g(292030, "The Witcher 3: Wild Hunt", .likely, 50, 112), g(220, "Half-Life 2", .likely, 6.5, 14), g(1245620, "ELDEN RING", .might, 60, 87),
        g(814380, "Sekiro: Shadows Die Twice", .likely, 13, 9), g(1145360, "Hades", .mac, 11, 55), g(413150, "Stardew Valley", .mac, 0.5, 140, [0, 1]),
        g(367520, "Hollow Knight", .mac, 9, 33), g(504230, "Celeste", .mac, 1.2, 18), g(105600, "Terraria", .mac, 0.5, 72, [1]),
        g(268910, "Cuphead", .mac, 4, 7, [1]), g(588650, "Dead Cells", .mac, 1.5, 26), g(391540, "UNDERTALE", .likely, 0.2, 8), g(2379780, "Balatro", .likely, 0.15, 41),
        g(264710, "Subnautica", .mac, 9, 30), g(550, "Left 4 Dead 2", .likely, 13, 19, [0, 1]), g(400, "Portal", .likely, 5, 6), g(379720, "DOOM", .likely, 55, 12),
        g(782330, "DOOM Eternal", .might, 80, 5), g(1172470, "Apex Legends", .no, 75, 22), g(578080, "PUBG: BATTLEGROUNDS", .no, 40, 11, [1]), g(271590, "Grand Theft Auto V Legacy", .might, 105, 58),
        g(1086940, "Baldur’s Gate 3", .mac, 150, 96), g(1593500, "God of War", .likely, 70, 24), g(753640, "Outer Wilds", .likely, 8, 17), g(646570, "Slay the Spire", .mac, 1, 60),
        g(632470, "Disco Elysium", .mac, 20, 28), g(435150, "Divinity: Original Sin 2", .mac, 60, 0), g(294100, "RimWorld", .mac, 0.5, 35), g(427520, "Factorio", .mac, 4, 0, [1]),
        g(1794680, "Vampire Survivors", .mac, 1, 16), g(253230, "A Hat in Time", .unknown, 8, 0), g(238960, "Path of Exile", .unknown, 35, 3), g(976730, "Halo: The Master Chief Collection", .unknown, 125, 0),
        g(1151640, "Horizon Zero Dawn", .likely, 67, 10), g(730, "Counter-Strike 2", .no, 35, 210), g(570, "Dota 2", .mac, 60, 0, [1]), g(440, "Team Fortress 2", .unknown, 25, 44),
    ]
    /// Someone who has used Fable for a while.
    static func lived() -> Saved {
        var s = Saved()
        s.games = all; s.setUp = true; s.signedIn = true; s.hasKey = true
        s.bottles = [Bottle(name: "Steam Ready", undo: "16 December, before switching graphics"), Bottle(name: "Trying Wine 11", engine: "Wine 11")]
        func played(_ id: Int, _ days: Int, _ min: Int, _ start: Int) {
            let i = s.games.firstIndex { $0.id == id }!
            s.games[i].installed = true; s.games[i].minutes = min; s.games[i].usualStart = start
            s.games[i].lastPlayed = Calendar.current.date(byAdding: .day, value: -days, to: Date())
        }
        played(620, 0, 312, 9); played(1091500, 1, 690, 14); played(292030, 6, 1260, 12); played(391540, 15, 42, 8)
        for id in [2379780, 220] { s.games[s.games.firstIndex { $0.id == id }!].installed = true }
        s.selected = 620
        return s
    }
}

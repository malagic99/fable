import SwiftUI

/// The wide picture on a game's page, from Steam's public picture server by
/// the game's number, kept on disk. Covers come from Fable's own store.
@MainActor @Observable final class Banners {
    static let shared = Banners()
    private(set) var images: [Int: NSImage] = [:]
    @ObservationIgnored private var asked: Set<Int> = []
    @ObservationIgnored private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Fable Beta/banners")
    @ObservationIgnored private let session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 15; return URLSession(configuration: c) }()

    func load(_ id: Int, online: Bool) async {
        guard id > 0, images[id] == nil, !asked.contains(id) else { return }
        let file = folder.appending(path: "\(id).jpg")
        if let i = NSImage(contentsOf: file) { images[id] = i; return }
        guard online, let url = URL(string: "https://cdn.cloudflare.steamstatic.com/steam/apps/\(id)/library_hero.jpg") else { return }
        asked.insert(id)
        // One that failed may work later: a page opened again asks again.
        guard let (data, r) = try? await session.data(from: url) else { asked.remove(id); return }
        guard (r as? HTTPURLResponse)?.statusCode == 200, let i = NSImage(data: data) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file)
        images[id] = i
    }
}
struct Cover: View {
    @Environment(\.look) private var look
    @Environment(AppModel.self) private var app
    @EnvironmentObject private var art: ArtworkStore
    let game: Item; var name = false
    var body: some View {
        Color.clear.aspectRatio(2 / 3, contentMode: .fit)
            .background(look.list.blend(look.ink, by: 0.08))
            .overlay {
                if let i = art.image(named: game.name) { Image(nsImage: i).resizable().scaledToFill() }
                else if name { Text(verbatim: game.name).font(.system(size: 14)).foregroundStyle(look.dim).multilineTextAlignment(.center).padding(10) }
            }
            .clipped().accessibilityHidden(true)
            .task(id: game.id) { await app.loadCover(game) }
    }
}
extension AppModel {
    func loadCover(_ g: Item) async {
        let settings = kit.settings.settings
        switch g.place {
        case .bottle: if let e = entry(g) { await kit.art.fetchIfNeeded(game: e.game, bottle: e.bottle, bottleManager: kit.bottles, settings: settings) }
        case .mac(let id): if let n = kit.mac.games.first(where: { $0.id == id }) { await kit.art.fetchIfNeeded(native: n, settings: settings) }
        case .steam: if let id = g.steamID { await kit.art.fetchIfNeeded(owned: SteamOwnedGame(appID: id, name: g.name, playtimeMinutes: 0, lastPlayed: nil), settings: settings) }
        }
    }
}

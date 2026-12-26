import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The wide picture on a game's page: the player's own, else Steam's, found by
/// the game's number or, for a game from anywhere else, by its name. Covers
/// come from Fable's own store, which looks names up the same way.
@MainActor @Observable final class Banners {
    private var images: [String: NSImage] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    /// The player's pictures are kept with Fable's covers; Steam's can be
    /// fetched again, so they are only cached.
    @ObservationIgnored private let own: URL
    @ObservationIgnored private let cache: URL
    @ObservationIgnored private let session: URLSession

    init(own: URL, cache: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Fable Beta/banners"),
         session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 15; return URLSession(configuration: c) }()) { self.own = own; self.cache = cache; self.session = session }

    static func key(_ g: Item) -> String { GameArtwork.cacheKey(for: g.name) }
    private func ownFile(_ g: Item) -> URL { own.appending(path: "\(Self.key(g)).jpg") }
    private func cached(_ g: Item) -> URL { cache.appending(path: g.steamID.map { "\($0).jpg" } ?? "name-\(Self.key(g)).jpg") }
    func image(_ g: Item) -> NSImage? { images[Self.key(g)] }
    func isOwn(_ g: Item) -> Bool { !Self.key(g).isEmpty && FileManager.default.fileExists(atPath: ownFile(g).path) }

    func load(_ g: Item, online: Bool) async {
        let key = Self.key(g)
        guard !key.isEmpty, images[key] == nil else { return }
        if let i = NSImage(contentsOf: ownFile(g)) ?? NSImage(contentsOf: cached(g)) { images[key] = i; return }
        // A store has no picture of its own; its name would find some game's.
        guard online, !g.isStore, !asked.contains(key) else { return }
        asked.insert(key)
        guard let data = await find(g), let i = NSImage(data: data) else { asked.remove(key); return }
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try? data.write(to: cached(g), options: .atomic)
        // The player may have chosen one while this was on its way.
        if images[key] == nil { images[key] = i }
    }
    func set(_ data: Data, for g: Item) throws {
        let key = Self.key(g)
        guard !key.isEmpty, let i = NSImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try data.write(to: ownFile(g), options: .atomic)
        images[key] = i
    }
    /// Back to Steam's picture. When looking online finds none, the one that
    /// was there comes back. Returns whether another was found.
    @discardableResult func reset(_ g: Item, online: Bool) async throws -> Bool {
        let key = Self.key(g), old = images[key], data = isOwn(g) ? try Data(contentsOf: ownFile(g)) : nil
        if data != nil { try FileManager.default.removeItem(at: ownFile(g)) }
        images[key] = nil; asked.remove(key)
        await load(g, online: online)
        if images[key] != nil { return true }
        if online { try data?.write(to: ownFile(g), options: .atomic); images[key] = old }
        return false
    }
    private func find(_ g: Item) async -> Data? {
        var id = g.steamID
        if id == nil { id = await get(GameArtwork.storeSearchURL(name: g.name)).flatMap { GameArtwork.appID(fromStoreSearch: $0, matching: g.name) } }
        guard let id, id > 0 else { return nil }
        if let url = URL(string: "https://cdn.cloudflare.steamstatic.com/steam/apps/\(id)/library_hero.jpg"), let d = await get(url) { return d }
        // Newer games keep it where only the store's own list says.
        guard let items = await get(GameArtwork.storeItemsURL(appID: id)), let url = GameArtwork.wideURL(fromStoreItems: items) else { return nil }
        return await get(url)
    }
    private func get(_ url: URL) async -> Data? {
        guard let (d, r) = try? await session.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }
}
/// The two pictures a game has here.
enum Picture: String, CaseIterable {
    case wide = "On its page", cover = "Cover"
    var longestSide: Int { self == .wide ? 2600 : 1200 }

    /// A picture file made ready to keep: turned upright, no bigger than it's
    /// ever drawn, as a JPEG. Nil when the file isn't a picture.
    nonisolated static func ready(_ url: URL, longestSide: Int) -> Data? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longestSide]
        let out = NSMutableData()
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let i = CGImageSourceCreateThumbnailAtIndex(s, 0, options as CFDictionary),
              let d = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, i, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(d) ? out as Data : nil
    }
    static func isPicture(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true }
}
struct Cover: View {
    @Environment(\.look) private var look
    @Environment(AppModel.self) private var app
    @EnvironmentObject private var art: ArtworkStore
    let game: Item; var name = false
    @State private var icon: NSImage?
    var body: some View {
        Color.clear.aspectRatio(2 / 3, contentMode: .fit)
            .background(look.list.blend(look.ink, by: 0.08))
            .overlay {
                if let i = art.image(named: game.name) { Image(nsImage: i).resizable().scaledToFill() }
                else if let icon { Image(nsImage: icon).resizable().scaledToFit().padding(.horizontal, name ? 24 : 0) }
                else if name { Text(verbatim: game.name).font(.system(size: 14)).foregroundStyle(look.dim).multilineTextAlignment(.center).padding(10) }
            }
            .clipped().accessibilityHidden(true)
            .task(id: "\(game.id) \(app.online)") { await app.loadCover(game); if game.isStore, art.image(named: game.name) == nil { icon = await app.programIcon(game) } }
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
    /// A store has no cover, but its program has an icon.
    func programIcon(_ g: Item) async -> NSImage? {
        guard let e = entry(g) else { return nil }
        let exe = kit.bottles.driveCDirectory(for: e.bottle).appending(path: e.game.executablePath.replacingOccurrences(of: "\\", with: "/"))
        return await Task.detached(priority: .utility) { (try? Data(contentsOf: exe, options: .alwaysMapped)).flatMap(ExeIconExtractor.icoData(from:)) }.value.flatMap(NSImage.init(data:))
    }
    var online: Bool { settings.onlineArtwork }
    /// Uses the player's own picture for a game.
    func setPicture(_ p: Picture, of g: Item, from url: URL) async {
        let side = p.longestSide
        guard let data = await Task.detached(operation: { Picture.ready(url, longestSide: side) }).value else { say("Fable can’t read that picture. Try a JPEG or PNG."); return }
        do {
            switch p {
            case .wide: try banners.set(data, for: g)
            case .cover:
                // Fable's store takes a file, and shows it in both interfaces.
                let file = FileManager.default.temporaryDirectory.appending(path: "cover-\(UUID().uuidString).jpg")
                defer { try? FileManager.default.removeItem(at: file) }
                try data.write(to: file)
                kit.art.setCustomArt(named: g.name, from: file)
            }
        } catch { problem(error) }
    }
    /// Lets Fable look for a picture again, in place of the one that's there.
    func lookUpPicture(_ p: Picture, of g: Item) async {
        guard online else { say("Turn on “Get covers online” in Settings first."); return }
        do {
            switch p {
            case .wide: if !(try await banners.reset(g, online: true)) { say("Fable found no other picture for \(g.name).") }
            case .cover: if !(await kit.art.lookUpAgain(named: g.name, fetch: { await loadCover(g) })) { say("Fable found no other cover for \(g.name).") }
            }
        } catch { problem(error) }
    }
}

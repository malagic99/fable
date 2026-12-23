import SwiftUI

/// Covers from Steam's public picture server, by game number, kept on disk.
@MainActor @Observable final class ArtStore {
    static let shared = ArtStore()
    enum Kind: String { case cover = "library_600x900", hero = "library_hero" }
    var allowed = true
    /// Shows everything as it looks before any picture has arrived.
    var empty = false
    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Fable Review/art")
    @ObservationIgnored private let session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 15; c.httpMaximumConnectionsPerHost = 6; return URLSession(configuration: c) }()

    func load(_ id: Int, _ kind: Kind) async {
        let key = "\(id)-\(kind.rawValue)"
        guard !empty, id > 0, images[key] == nil, !asked.contains(key) else { return }
        asked.insert(key)
        let file = folder.appending(path: key + ".jpg")
        if let i = NSImage(contentsOf: file) { images[key] = i; return }
        guard allowed, let url = URL(string: "https://cdn.cloudflare.steamstatic.com/steam/apps/\(id)/\(kind.rawValue).jpg"),
              let (data, r) = try? await session.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200, let i = NSImage(data: data)
        else { asked.remove(key); return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file)
        images[key] = i
    }
    func image(_ id: Int, _ kind: Kind) -> NSImage? { empty ? nil : images["\(id)-\(kind.rawValue)"] }
}
struct Cover: View {
    @Environment(\.look) private var look
    let game: Game; var name = false
    private var art: ArtStore { .shared }
    var body: some View {
        Color.clear.aspectRatio(2 / 3, contentMode: .fit)
            .background(look.list.blend(look.ink, by: 0.08))
            .overlay {
                if let i = art.image(game.id, .cover) { Image(nsImage: i).resizable().scaledToFill() }
                else if name { Text(game.name).font(.system(size: 14)).foregroundStyle(look.dim).multilineTextAlignment(.center).padding(10) }
            }
            .clipped().accessibilityHidden(true)
            .task(id: "\(game.id) \(art.allowed)") { if game.hasArt { await art.load(game.id, .cover) } }
    }
}

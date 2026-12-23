import SwiftUI
import CryptoKit

/// Covers from Steam's public picture server, by game number, kept on disk.
@MainActor @Observable final class ArtStore {
    static let shared = ArtStore()
    enum Kind: String { case cover = "library_600x900", hero = "library_hero" }
    var allowed = true
    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private var tones: [Int: Color] = [:]
    @ObservationIgnored private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Fable Review/art")
    @ObservationIgnored private let session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 15; c.httpMaximumConnectionsPerHost = 6; return URLSession(configuration: c) }()

    func load(_ id: Int, _ kind: Kind) async {
        let key = "\(id)-\(kind.rawValue)"
        guard id > 0, images[key] == nil, !asked.contains(key) else { return }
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
    func image(_ id: Int, _ kind: Kind) -> NSImage? { images["\(id)-\(kind.rawValue)"] }

    /// A dark version of the art's average colour, for the page while a game starts.
    func tone(_ id: Int) -> Color? {
        if let t = tones[id] { return t }
        guard let cg = image(id, .hero)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var p = [UInt8](repeating: 0, count: 4)
        guard let x = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        x.interpolationQuality = .medium
        x.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let v = p.prefix(3).map(Double.init), l = max(0.3 * v[0] + 0.59 * v[1] + 0.11 * v[2], 1), k = min(1, 40 / l)
        let t = Color(.sRGB, red: v[0] * k / 255, green: v[1] * k / 255, blue: v[2] * k / 255)
        tones[id] = t
        return t
    }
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

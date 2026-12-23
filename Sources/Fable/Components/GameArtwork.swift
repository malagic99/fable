import Foundation

/// The cover-art pipeline's pure parts: URL builders, response parsing, and
/// cache naming. Resolution order (cheapest, most-official first):
///
///   1. Steam appid from the bottle's appmanifest → Steam's keyless CDN portrait
///      (newer titles keep it at a hashed path the store API reports).
///   2. Keyless Steam store search by name (covers Epic/GOG copies of games
///      that are also on Steam — most of a real library).
///   3. SteamGridDB by name (optional API key) for everything else.
///   4. No artwork → the views keep the exe-icon fallback.
///
/// All fetched art is cached to disk; the network is hit at most once per title.
enum GameArtwork {

    /// Steam's public CDN portrait capsule (600×900) — keyless, official art.
    static func steamCoverURL(appID: Int) -> URL {
        URL(string: "https://cdn.cloudflare.steamstatic.com/steam/apps/\(appID)/library_600x900.jpg")!
    }

    /// Keyless store-item lookup with asset paths. Newer titles (app ids in
    /// the millions, e.g. 4199960) aren't at ``steamCoverURL(appID:)`` — their
    /// art sits under a content hash only this reports.
    static func storeItemsURL(appID: Int) -> URL {
        let input = #"{"ids":[{"appid":\#(appID)}],"context":{"language":"english","country_code":"US"},"data_request":{"include_assets":true}}"#
        var components = URLComponents(string: "https://api.steampowered.com/IStoreBrowseService/GetItems/v1")!
        components.queryItems = [URLQueryItem(name: "input_json", value: input)]
        return components.url!
    }

    /// Keyless Steam store search — resolves a name to an appid even when the
    /// user's copy came from Epic/GOG/Heroic.
    static func storeSearchURL(name: String) -> URL {
        var components = URLComponents(string: "https://store.steampowered.com/api/storesearch")!
        components.queryItems = [
            URLQueryItem(name: "term", value: name),
            URLQueryItem(name: "cc", value: "us"),
            URLQueryItem(name: "l", value: "english"),
        ]
        return components.url!
    }

    /// SteamGridDB endpoints (need an API key as a Bearer header).
    /// The name is one path segment, so everything but RFC 3986's unreserved
    /// characters is escaped. `.urlPathAllowed` let `/` and `..` through: a
    /// game named `../../grids/game/1` reached another endpoint, with the
    /// user's API key attached.
    static func sgdbSearchURL(name: String) -> URL {
        let escaped = name.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? ""
        return URL(string: "https://www.steamgriddb.com/api/v2/search/autocomplete/\(escaped)")!
    }

    static let segmentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_~")

    static func sgdbGridsURL(gameID: Int) -> URL {
        URL(string: "https://www.steamgriddb.com/api/v2/grids/game/\(gameID)?dimensions=600x900")!
    }

    // MARK: Parsing

    /// Store-search hit whose name matches the query (normalized) — first
    /// loose match wins; a result that shares no words with the query is
    /// rejected rather than risking wildly wrong art.
    static func appID(fromStoreSearch data: Data, matching name: String) -> Int? {
        struct Response: Decodable {
            struct Item: Decodable {
                let id: Int
                let name: String
            }
            let items: [Item]
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let wanted = normalize(name)
        // A name that's all punctuation normalizes to "" — a prefix of
        // everything, which would take the first result's art.
        guard !wanted.isEmpty else { return nil }
        // Exact normalized match first, then prefix/containment.
        if let exact = response.items.first(where: { normalize($0.name) == wanted }) { return exact.id }
        if let loose = response.items.first(where: {
            normalize($0.name).hasPrefix(wanted) || wanted.hasPrefix(normalize($0.name))
        }) { return loose.id }
        // Same two rules with spaces ignored: an exe-derived name like
        // "Stalker2" against "S.T.A.L.K.E.R. 2: Heart of Chornobyl" (whose
        // dots normalize to spaces) only agrees once spacing is dropped.
        let compact = wanted.replacingOccurrences(of: " ", with: "")
        func squeezed(_ s: String) -> String { normalize(s).replacingOccurrences(of: " ", with: "") }
        if let exact = response.items.first(where: { squeezed($0.name) == compact }) { return exact.id }
        return response.items.first(where: { squeezed($0.name).hasPrefix(compact) })?.id
    }

    /// The portrait cover from a store-items reply: the 2x library capsule
    /// (600×900, what the old CDN path served), else the 1x one.
    static func coverURL(fromStoreItems data: Data) -> URL? {
        assetURL(fromStoreItems: data) { $0.library_capsule_2x ?? $0.library_capsule }
    }

    /// The wide library picture, from the same reply.
    static func wideURL(fromStoreItems data: Data) -> URL? {
        assetURL(fromStoreItems: data) { $0.library_hero_2x ?? $0.library_hero }
    }

    private struct StoreAssets: Decodable {
        let asset_url_format: String?
        let library_capsule: String?
        let library_capsule_2x: String?
        let library_hero: String?
        let library_hero_2x: String?
    }

    private static func assetURL(fromStoreItems data: Data, _ pick: (StoreAssets) -> String?) -> URL? {
        struct Response: Decodable {
            struct Body: Decodable { let store_items: [Item] }
            struct Item: Decodable { let assets: StoreAssets? }
            let response: Body
        }
        guard let assets = (try? JSONDecoder().decode(Response.self, from: data))?.response.store_items.first?.assets,
              let format = assets.asset_url_format, format.contains("${FILENAME}"),
              let file = pick(assets)
        else { return nil }
        return URL(string: "https://shared.steamstatic.com/store_item_assets/"
                   + format.replacingOccurrences(of: "${FILENAME}", with: file))
    }

    static func gameID(fromSGDBSearch data: Data) -> Int? {
        struct Response: Decodable {
            struct Item: Decodable { let id: Int }
            let data: [Item]
        }
        return (try? JSONDecoder().decode(Response.self, from: data))?.data.first?.id
    }

    static func gridURL(fromSGDBGrids data: Data) -> URL? {
        struct Response: Decodable {
            struct Item: Decodable { let url: String }
            let data: [Item]
        }
        guard let first = (try? JSONDecoder().decode(Response.self, from: data))?.data.first else { return nil }
        return URL(string: first.url)
    }

    // MARK: Keys

    /// Art is per-title: the cache key is the normalized game name.
    static func cacheKey(for name: String) -> String {
        normalize(name).replacingOccurrences(of: " ", with: "-")
    }

    /// Steam itself gets no store art — a search for "Steam" would fetch some
    /// unrelated game's cover onto the client's tile.
    static func isSteamClient(_ game: Game) -> Bool {
        game.executablePath.lowercased().replacingOccurrences(of: "\\", with: "/")
            .hasSuffix("steam.exe")
    }

    /// Lowercase, strip ™/® and punctuation, collapse whitespace.
    static func normalize(_ name: String) -> String {
        let lowered = name.lowercased()
        let mapped = lowered.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }
}

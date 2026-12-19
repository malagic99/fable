import Foundation

/// How the game wall is sectioned.
enum LibraryGrouping: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    /// Windows (Wine) vs native macOS.
    case platform
    /// By confidence verdict (verified / tweaks / won't run / untested).
    case health
    /// By bottle — which is also the account boundary when two Steam accounts
    /// live in separate bottles.
    case bottle

    var id: String { rawValue }

    var displayName: String {
        L10n.string("grouping.\(rawValue)")
    }
}

/// One titled slice of the game wall under a grouping — pure data, so the
/// slicing logic is testable without a view in sight.
struct LibrarySection: Identifiable {
    let id: String
    let title: String?
    var wine: [LibraryEntry] = []
    var native: [NativeGame] = []
    /// Owned on Steam, not installed — only ever in the trailing "owned" section.
    var owned: [SteamOwnedTitle] = []

    var isEmpty: Bool { wine.isEmpty && native.isEmpty && owned.isEmpty }
}

extension LibraryGrouping {
    /// Slices the wall. `.none` = one untitled section. Native games always
    /// form their own section under health/bottle grouping (they have no
    /// verdict and no bottle).
    func sections(
        entries: [LibraryEntry],
        natives: [NativeGame],
        bottles: [Bottle],
        confidence: (LibraryEntry) -> GameConfidence
    ) -> [LibrarySection] {
        switch self {
        case .none:
            return [LibrarySection(id: "all", title: nil, wine: entries, native: natives)]
        case .platform:
            return [
                LibrarySection(id: "wine", title: L10n.string("wall.section.windows"), wine: entries),
                LibrarySection(id: "native", title: L10n.string("wall.section.native"), native: natives),
            ].filter { !$0.wine.isEmpty || !$0.native.isEmpty }
        case .health:
            var byVerdict: [GameConfidence: [LibraryEntry]] = [:]
            for entry in entries { byVerdict[confidence(entry), default: []].append(entry) }
            var result: [LibrarySection] = GameConfidence.allCases.compactMap { verdict in
                guard let games = byVerdict[verdict], !games.isEmpty else { return nil }
                // First letter only — .capitalized would title-case every
                // word ("Played On This Mac").
                let title = verdict.label.prefix(1).uppercased() + verdict.label.dropFirst()
                return LibrarySection(id: verdict.label, title: title, wine: games)
            }
            if !natives.isEmpty {
                result.append(LibrarySection(id: "native", title: L10n.string("wall.section.native"), native: natives))
            }
            return result
        case .bottle:
            // Bottle doubles as the account boundary (two Steam accounts =
            // two bottles), so this is also the "by account" view.
            var result: [LibrarySection] = bottles.compactMap { bottle in
                let games = entries.filter { $0.bottle.id == bottle.id }
                guard !games.isEmpty else { return nil }
                return LibrarySection(id: bottle.id.uuidString, title: bottle.name, wine: games)
            }
            if !natives.isEmpty {
                result.append(LibrarySection(id: "native", title: L10n.string("wall.section.native"), native: natives))
            }
            return result
        }
    }
}

// MARK: - Side filters

/// The wall's side filters: what's shown, before it's grouped.
struct LibraryFilter: Codable, Equatable, Sendable {
    enum Availability: String, Codable, CaseIterable, Identifiable, Sendable {
        case all
        /// Games that can be played now (on the wall).
        case installed
        /// Owned on Steam but not installed anywhere Fable knows of.
        case owned

        var id: String { rawValue }
        var labelKey: String { "filter.availability.\(rawValue)" }
        var symbol: String {
            switch self {
            case .all: "square.grid.2x2"
            case .installed: "internaldrive"
            case .owned: "icloud.and.arrow.down"
            }
        }
    }

    enum Platform: String, Codable, CaseIterable, Identifiable, Sendable {
        case all
        /// Windows games (bottles). Owned Steam games count as Windows: Fable
        /// installs them through a bottle's Steam.
        case windows
        case mac

        var id: String { rawValue }
        var labelKey: String { "filter.platform.\(rawValue)" }
        var symbol: String {
            switch self {
            case .all: "circle.grid.2x1"
            case .windows: "wineglass"
            case .mac: "applelogo"
            }
        }
    }

    var availability: Availability = .all
    var platform: Platform = .all

    init(availability: Availability = .all, platform: Platform = .all) {
        self.availability = availability
        self.platform = platform
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        availability = (try? container.decodeIfPresent(Availability.self, forKey: .availability)) ?? .all
        platform = (try? container.decodeIfPresent(Platform.self, forKey: .platform)) ?? .all
    }

    var isDefault: Bool { self == LibraryFilter() }

    /// What survives the filter. Pure.
    func apply(
        entries: [LibraryEntry], natives: [NativeGame], owned: [SteamOwnedTitle]
    ) -> (entries: [LibraryEntry], natives: [NativeGame], owned: [SteamOwnedTitle]) {
        let showInstalled = availability != .owned
        let showOwned = availability != .installed
        return (
            showInstalled && platform != .mac ? entries : [],
            showInstalled && platform != .windows ? natives : [],
            showOwned && platform != .mac ? owned : []
        )
    }
}

extension LibraryGrouping {
    /// The wall: filtered, grouped, and — when there are any — the owned,
    /// not-installed Steam games as their own last section, so they're never
    /// mistaken for something playable.
    func sections(
        filter: LibraryFilter,
        entries: [LibraryEntry],
        natives: [NativeGame],
        owned: [SteamOwnedTitle],
        bottles: [Bottle],
        confidence: (LibraryEntry) -> GameConfidence
    ) -> [LibrarySection] {
        let kept = filter.apply(entries: entries, natives: natives, owned: owned)
        var result = sections(entries: kept.entries, natives: kept.natives, bottles: bottles, confidence: confidence)
            .filter { !$0.isEmpty }
        if !kept.owned.isEmpty {
            result.append(LibrarySection(id: "steam-owned", title: L10n.string("wall.section.owned"), owned: kept.owned))
        }
        return result
    }
}

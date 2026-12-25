import Foundation

/// Per-bottle DXMT settings, persisted in bottle.json.
struct DXMTConfig: Codable, Hashable, Sendable {
    enum LogLevel: String, Codable, CaseIterable, Identifiable, Sendable {
        case none
        case error
        case warn
        case info
        case debug

        var id: String { rawValue }
    }

    /// Cap the game's frame rate (nil = uncapped).
    var maxFrameRate: Int?
    var logLevel: LogLevel = .error

    /// Environment variables understood by DXMT's d3d11/dxgi.
    func environment(logFile: URL?) -> [String: String] {
        var env: [String: String] = [:]
        var config: [String] = []
        if let maxFrameRate, maxFrameRate > 0 {
            // DXMT ignores names it doesn't know without a word: this was
            // `dxgi.maxFrameRate`, and a game capped at 60 ran at 120
            // (measured on 0.80-fable.2, 2026-12-22).
            config.append("d3d11.preferredMaxFrameRate=\(maxFrameRate);")
        }
        if !config.isEmpty {
            env["DXMT_CONFIG"] = config.joined()
        }
        env["DXMT_LOG_LEVEL"] = logLevel.rawValue
        if let logFile, logLevel != .none {
            env["DXMT_LOG_PATH"] = logFile.deletingLastPathComponent().path
        }
        return env
    }
}

extension DXMTConfig {
    /// Field by field: one unknown value, or a missing one, must not take the
    /// others with it. `Bottle.kept` holds what isn't understood.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        maxFrameRate = try? container.decodeIfPresent(Int.self, forKey: .maxFrameRate)
        logLevel = (try? container.decode(LogLevel.self, forKey: .logLevel)) ?? logLevel
    }
}

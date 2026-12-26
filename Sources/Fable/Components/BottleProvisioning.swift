import Foundation

/// Turns a bottle that was just added to the list into one that can be used.
/// The app's New Bottle sheet and `bottle create` both go through here, so
/// what is tried out in a lab is the bottle the app would make.
@MainActor
enum BottleProvisioning {
    /// Makes the prefix, sets the bottle up and marks it ready. Whatever goes
    /// wrong, `discard` is called before the error is passed on.
    /// - `prepareWine`: gets the default Wine, which makes every prefix.
    /// - `setUp`: the graphics choice and what else the caller adds.
    /// - `whilePrefixIsMade`: runs around that step, such as with a time limit.
    /// - `inherited`: see ``WineManager/createPrefix(at:windowsVersion:inherited:)``.
    static func finish(
        _ bottle: Bottle, bottleManager: BottleManager, wineManager: WineManager, inherited: [String: String]? = nil,
        prepareWine: @MainActor () async throws -> Void,
        whilePrefixIsMade: @MainActor (@MainActor () async throws -> Void) async throws -> Void = { try await $0() },
        setUp: @MainActor () async throws -> Void,
        discard: @MainActor () async -> Void
    ) async throws {
        do {
            try await prepareWine()
            try await whilePrefixIsMade {
                try await wineManager.createPrefix(
                    at: bottleManager.prefixDirectory(for: bottle), windowsVersion: bottle.windowsVersion, inherited: inherited)
            }
            try await setUp()
            try bottleManager.setStatus(.ready, for: bottle.id)
        } catch {
            await discard()
            throw error
        }
    }

    /// Sets a new bottle's graphics choice. Its engine has to be there; the
    /// app installs it first.
    static func setGraphics(
        _ backend: GraphicsBackend, config: DXMTConfig? = nil, for bottle: Bottle,
        bottleManager: BottleManager, wineManager: WineManager, dxmtManager: DXMTManager
    ) throws {
        if backend == .dxmt {
            try dxmtManager.enable(in: bottle, bottleManager: bottleManager, wineManager: wineManager)
        }
        try bottleManager.setGraphics(backend: backend, config: config, for: bottle.id)
    }
}

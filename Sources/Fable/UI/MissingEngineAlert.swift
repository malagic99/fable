import AppKit

/// Asks, before anything starts, whether a bottle whose own engine isn't
/// installed may run on another one this once. Attached to the window (or the
/// sheet on it), so the rest of Fable goes on working meanwhile.
@MainActor
enum MissingEngineAlert {
    static func ask(_ missing: MissingEngine) async throws -> Bool {
        guard var window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
        else { throw GameLaunchError.engineMissing(missing) }
        while let sheet = window.attachedSheet { window = sheet }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = missing.title
        alert.informativeText = missing.message
        // The first button is the one Return presses.
        let cancel = alert.addButton(withTitle: L10n.string("Cancel"))
        cancel.keyEquivalent = "\r"
        alert.addButton(withTitle: L10n.string("launch.engine_missing.go_on", missing.instead))
        return await alert.beginSheetModal(for: window) == .alertSecondButtonReturn
    }
}

extension MissingEngine {
    var title: String {
        L10n.string(pinned == nil ? "launch.engine_unreadable.title" : "launch.engine_missing.title", bottle)
    }

    var message: String {
        pinned.map { L10n.string("launch.engine_missing.message", $0, instead) }
            ?? L10n.string("launch.engine_unreadable.message", instead)
    }
}

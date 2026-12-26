import SwiftUI

/// Fable with the new interface. Started by ``FableMain`` in a build that asks
/// for it (``Interface``).
struct NewFableApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var fable = FableManagers()

    init() { FableManagers.takeDataFolder() }

    var body: some Scene {
        Window("Fable Beta", id: "main") {
            NewWindow()
                .startingFable(fable, .new)
                .wired(fable)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 820)
        .windowResizability(.contentMinSize)
        .commands { NewCommands() }

        // Everything the new interface doesn't draw itself yet, as it was.
        Window("Classic Fable", id: "classic") { MainWindow().wired(fable) }
            .defaultSize(width: 1100, height: 720)
            .commandsRemoved()
        WindowGroup("Bottle", id: "bottle", for: Bottle.ID.self) { id in
            if let id = id.wrappedValue {
                NavigationStack { BottleDetailView(bottleID: id, showsEverything: true) }
                    .toastOverlay()
                    .frame(minWidth: 620, minHeight: 560)
                    .wired(fable)
            }
        }
        .defaultSize(width: 760, height: 780)
        .commandsRemoved()
        Settings { NewSettingsView().wired(fable) }
            .windowStyle(.hiddenTitleBar)
    }
}

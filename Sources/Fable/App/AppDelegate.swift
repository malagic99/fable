import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Quitting to start again, for a new language.
    @MainActor static var opensAgain = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `swift run` launches a bare executable; make it behave like a real app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        do {
            try AppPaths.ensureDirectoriesExist()
        } catch {
            NSLog("Fable: failed to create application support directories: \(error)")
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Quitting ends a copy, an extraction or an export halfway: ask first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let message = FileWork.quitMessage(for: FileWork.shared.kinds) {
            let alert = NSAlert()
            alert.messageText = L10n.string("quit.busy.title")
            alert.informativeText = message
            alert.addButton(withTitle: L10n.string("quit.busy.stay"))
            alert.addButton(withTitle: L10n.string("quit.busy.quit"))
            guard alert.runModal() == .alertSecondButtonReturn else {
                Self.opensAgain = false
                return .terminateCancel
            }
        } else if !Self.opensAgain {
            return .terminateNow
        }
        Task {
            await FileWork.shared.cancelAll(waitingAtMost: .seconds(5))
            if Self.opensAgain {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                configuration.arguments = [AppInstanceLock.afterQuit]
                // Not waited for: the new copy answers only once this one is
                // gone and has let go of the data (tried 2026-12-24).
                NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration, completionHandler: nil)
                try? await Task.sleep(for: .seconds(1))
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

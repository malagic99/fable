import SwiftUI

/// Sheet that babysits a Windows installer running under Wine, then lets
/// the user register the freshly installed game.
struct GameInstallerView: View {
    let bottle: Bottle
    let installerExe: URL

    @EnvironmentObject private var bottleManager: BottleManager
    @EnvironmentObject private var wineManager: WineManager
    @EnvironmentObject private var gameLauncher: GameLauncher
    @EnvironmentObject private var installerEngine: InstallerEngineManager
    @Environment(\.dismiss) private var dismiss

    @StateObject private var installer = GameInstaller()

    private enum Phase: Equatable {
        case running
        case finished(exitCode: Int32)
        case failed(String)
    }

    @State private var phase: Phase = .running
    @State private var registrationError: String?
    /// A known blocker the Doctor found behind this run — shown even on exit
    /// code 0, since a bootstrapper can succeed after its payload failed.
    @State private var blocker: CompatibilityFinding?

    var body: some View {
        VStack(spacing: 16) {
            Spacer()

            switch phase {
            case .running:
                if installer.isCheckingEngine {
                    SheetStatusView(
                        systemImage: nil,
                        title: "Checking the Installer Engine",
                        message: L10n.string("installer_engine.checking")
                    )
                } else if installer.isPreparingEngine {
                    SheetStatusView(
                        systemImage: nil,
                        title: "Getting the Installer Engine",
                        message: "“\(installerExe.lastPathComponent)” is a 32-bit installer. Fable is downloading the Wine it runs those on (about 270 MB, one time). The installer starts when it's ready."
                    )
                } else if let program = installer.stillRunning {
                    SheetStatusView(
                        systemImage: nil,
                        title: L10n.string("installer.still_running.title"),
                        message: L10n.string("installer.still_running", program)
                    )
                } else {
                    SheetStatusView(
                        systemImage: nil,
                        title: "Installer Running",
                        message: "Complete the “\(installerExe.lastPathComponent)” installer in its own window. Fable will continue when it finishes."
                            + (installer.compatibilityRuntimeName.map { " Running via \($0) for 32-bit compatibility." } ?? "")
                    )
                    if let warning = installer.engineCheckWarning {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: 420)
                    }
                }

            case .finished(let exitCode):
                if let blocker {
                    SheetStatusView(
                        systemImage: "exclamationmark.triangle",
                        tint: .yellow,
                        title: blocker.title,
                        message: blocker.detail + " " + blocker.suggestion
                    )
                } else {
                    SheetStatusView(
                        systemImage: installSucceeded(exitCode: exitCode) ? "checkmark.circle.fill" : "exclamationmark.triangle",
                        tint: installSucceeded(exitCode: exitCode) ? .green : .yellow,
                        title: installSucceeded(exitCode: exitCode) ? "Installer Finished" : "Installer Failed (exit code \(exitCode))",
                        message: installSucceeded(exitCode: exitCode)
                            ? "Pick the installed game's .exe (usually in C:\\Program Files) to add it to this bottle."
                            : failureAdvice(exitCode: exitCode)
                    )
                }
                if let registrationError {
                    Text(registrationError)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

            case .failed(let message):
                SheetStatusView(
                    systemImage: "exclamationmark.triangle",
                    tint: .yellow,
                    title: "Couldn't Run Installer",
                    message: message
                )
            }

            Spacer()

            HStack {
                switch phase {
                case .running:
                    if installer.stillRunning != nil {
                        Button(L10n.string("installer.finish_now")) { installer.cancelInstaller() }
                    } else {
                        Button("Stop Installer", role: .destructive) {
                            installer.cancelInstaller()
                        }
                    }
                    Spacer()
                case .finished(let exitCode):
                    if let log = installer.installerLog {
                        Button("Show Log") {
                            NSWorkspace.shared.activateFileViewerSelecting([log])
                        }
                    }
                    Spacer()
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    if installSucceeded(exitCode: exitCode) {
                        Button("Add Installed Game…") { addInstalledGame() }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    } else {
                        // Some installers exit non-zero even on success.
                        Button("Add Game Anyway…") { addInstalledGame() }
                    }
                case .failed:
                    if let log = installer.installerLog {
                        Button("Show Log") {
                            NSWorkspace.shared.activateFileViewerSelecting([log])
                        }
                    }
                    Spacer()
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(16)
        }
        .frame(width: 440, height: 260)
        .interactiveDismissDisabled(phase == .running)
        .task { await runInstaller() }
    }

    private func installSucceeded(exitCode: Int32) -> Bool {
        (installer.installerKind ?? .executable).succeeded(exitCode: exitCode)
    }

    private func failureAdvice(exitCode: Int32) -> String {
        // msiexec reports why it failed through its exit status rather than
        // the log, so for a package lead with what that code actually means.
        if installer.installerKind == .msiPackage {
            let meaning = InstallerKind.msiExitMeaning(exitCode)
                ?? "Windows Installer stopped before finishing. Check the log for details."
            return meaning + " If the package shipped alongside .cab files, they have to stay in the same folder as the .msi."
        }

        var advice = "The installer crashed or was stopped before finishing. Check the log for details."
        if PEInfo.architecture(of: installerExe) == .pe32, !installerEngine.isInstalled {
            advice += " This is a 32-bit installer and Fable's installer engine couldn't be downloaded, so it ran on a fallback Wine. Check your connection and try again."
        }
        advice += " GOG offline installers can use Extract Directly instead."
        return advice
    }

    private func runInstaller() async {
        do {
            // Installers run the DEFAULT wine — drain any game runtime's
            // wineserver first or fail with 'version mismatch'.
            let started = Date()
            let exitCode = try await gameLauncher.whileInstalling(in: bottle) {
                try await installer.runInstaller(
                    installerExe,
                    bottle: bottle,
                    bottleManager: bottleManager,
                    wineManager: wineManager,
                    installerEngine: installerEngine
                )
            }
            blocker = GameDoctor.installerBlocker(
                fableLog: installer.installerLog,
                driveC: bottleManager.driveCDirectory(for: bottle),
                since: started
            )
            phase = .finished(exitCode: exitCode)
        } catch is CancellationError {
            dismiss()
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func addInstalledGame() {
        let driveC = bottleManager.driveCDirectory(for: bottle)
        guard let exe = FilePicker.chooseExecutable(
            title: "Choose the installed game's .exe",
            startingAt: driveC.appending(path: "Program Files", directoryHint: .isDirectory)
        ) else { return }

        let installer = GameInstaller()
        do {
            try installer.registerGame(
                executable: exe,
                bottle: bottle,
                bottleManager: bottleManager
            )
            dismiss()
        } catch {
            registrationError = error.localizedDescription
        }
    }
}

/// Sheet for importing a portable game from outside the bottle: choose
/// what to copy, watch progress, done.
struct ImportGameView: View {
    let bottle: Bottle
    let executable: URL

    @EnvironmentObject private var bottleManager: BottleManager
    @Environment(\.dismiss) private var dismiss

    @StateObject private var installer = GameInstaller()

    /// What to copy or link: the game's folder, until another is chosen.
    @State private var folder: URL
    @State private var mode: GameInstaller.ImportMode
    @State private var isCopying = false
    @State private var errorMessage: String?
    @State private var importTask: Task<Void, Never>?

    init(bottle: Bottle, executable: URL) {
        self.bottle = bottle
        self.executable = executable
        let folder = GameInstaller.gameFolder(of: executable)
        _folder = State(initialValue: folder)
        // Never offer to copy all of Downloads as the usual thing to do.
        _mode = State(initialValue: GameInstaller.isSharedFolder(folder) ? .executableOnly : .wholeFolder)
    }

    var body: some View {
        VStack(spacing: 0) {
            if isCopying {
                copyProgressContent
            } else {
                optionsContent
            }
        }
        .frame(width: 480, height: 350)
        .interactiveDismissDisabled(isCopying)
    }

    private var optionsContent: some View {
        VStack(spacing: 0) {
            Form {
                LabeledContent("Game", value: executable.lastPathComponent)
                LabeledContent("From") {
                    HStack {
                        Text(folder.path)
                            .truncationMode(.middle)
                            .lineLimit(1)
                            .help(folder.path)
                        Button(L10n.string("install.choose_folder")) { chooseFolder() }
                            .controlSize(.small)
                    }
                }

                Picker("Add to bottle", selection: $mode) {
                    Text(L10n.string(
                        GameInstaller.isSharedFolder(folder) ? "install.mode.copy_shared_folder" : "install.mode.copy_folder",
                        folder.lastPathComponent))
                        .tag(GameInstaller.ImportMode.wholeFolder)
                    Text("Link folder without copying — saves disk, game must stay where it is")
                        .tag(GameInstaller.ImportMode.linkFolder)
                    Text(L10n.string("install.mode.copy_exe", executable.lastPathComponent))
                        .tag(GameInstaller.ImportMode.executableOnly)
                }
                .pickerStyle(.radioGroup)

                Text("Copying puts the game inside C:\\Program Files in this bottle; linking points there instead — ideal for big games already installed by another launcher.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            .fableThemedFormBackground()

            Divider()

            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Import") { startImport() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
    }

    private var copyProgressContent: some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView(value: installer.copyProgress ?? 0)
                .frame(width: 300)
            Text("Copying into bottle…")
                .font(.headline)
            Spacer()
            SheetActionBar {
                Button("Cancel", role: .cancel) {
                    importTask?.cancel()
                }
                .keyboardShortcut(.cancelAction)
            } trailing: {
                EmptyView()
            }
        }
    }

    private func chooseFolder() {
        guard let chosen = FilePicker.chooseFolder(
            prompt: L10n.string("install.choose_folder.prompt"), startingAt: folder) else { return }
        guard GameInstaller.path(of: executable, below: chosen) != nil else {
            errorMessage = GameInstallError.notInFolder(
                exe: executable.lastPathComponent, folder: chosen.lastPathComponent).localizedDescription
            return
        }
        errorMessage = nil
        folder = chosen
        if mode == .executableOnly { mode = .wholeFolder }
    }

    private func startImport() {
        isCopying = true
        errorMessage = nil
        importTask = Task {
            do {
                try await installer.importGame(
                    executable: executable,
                    folder: folder,
                    mode: mode,
                    bottle: bottle,
                    bottleManager: bottleManager
                )
                dismiss()
            } catch is CancellationError {
                dismiss()
            } catch {
                isCopying = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

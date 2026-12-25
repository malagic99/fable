import SwiftUI

/// Sheet for Inno Setup / GOG offline installers: extract directly into
/// the bottle (reliable), or run the installer under Wine (old GOG
/// installers crash there).
struct GOGInstallView: View {
    let bottle: Bottle
    let installer: URL
    /// Invoked if the user prefers running the installer under Wine.
    let onRunInWine: (URL) -> Void

    @EnvironmentObject private var bottleManager: BottleManager
    @EnvironmentObject private var wineManager: WineManager
    @EnvironmentObject private var gameLauncher: GameLauncher
    @Environment(\.dismiss) private var dismiss

    @StateObject private var gameInstaller = GameInstaller()
    @StateObject private var redistInstaller = RedistInstaller()

    private enum Phase: Equatable {
        case choice
        case extracting
        case redists(gameDir: URL, redists: [URL])
        case installingRedists
        case done(URL)
        case failed(String)
    }

    @State private var phase: Phase = .choice
    @State private var registrationError: String?
    @State private var isRepack = false
    @State private var extraction: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            content
            Spacer()
            buttons
                .padding(16)
        }
        .frame(width: 460, height: 320)
        .interactiveDismissDisabled(phase == .extracting)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .choice:
            SheetStatusView(
                systemImage: isRepack ? "exclamationmark.triangle" : "shippingbox.and.arrow.backward",
                tint: isRepack ? .yellow : .accentColor,
                title: isRepack ? "Custom-Packed Installer Detected" : "GOG / Inno Setup Installer Detected",
                message: choiceMessage
            )
            .task {
                isRepack = await InnoExtractor.usesCustomUnpacker(installer)
            }

        case .extracting:
            SheetStatusView(
                systemImage: nil,
                title: "Extracting…",
                message: "Unpacking the game into C:\\Program Files."
            )

        case .redists(_, let redists):
            SheetStatusView(
                systemImage: "puzzlepiece.extension",
                title: "Bundled Dependencies Found",
                message: "This game ships runtimes it expects to be installed:"
            )
            VStack(alignment: .leading, spacing: 4) {
                ForEach(redists, id: \.absoluteString) { redist in
                    Label(
                        RedistInstaller.classify(redist) == .generic
                            ? redist.lastPathComponent
                            : RedistInstaller.classify(redist).displayName,
                        systemImage: "shippingbox"
                    )
                    .font(.callout)
                }
            }

        case .installingRedists:
            SheetStatusView(
                systemImage: nil,
                title: "Installing Dependencies…",
                message: redistInstaller.currentInstall
            )

        case .done(let directory):
            SheetStatusView(
                systemImage: "checkmark.circle.fill",
                tint: .green,
                title: "Extracted",
                message: (gameInstaller.existingFolderKept.map {
                    L10n.string("install.kept_existing", $0, directory.lastPathComponent) + " "
                } ?? "") + "Pick the game's .exe to add it to this bottle."
            )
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
                title: "Extraction Failed",
                message: message
            )
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch phase {
        case .choice:
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if isRepack {
                    // Extraction can't open a custom unpacker — running is the
                    // only viable path.
                    Button("Extract Shell Only") { startExtraction(shellOnly: true) }
                    Button("Run Installer") {
                        dismiss()
                        onRunInWine(installer)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Run Installer in Wine") {
                        dismiss()
                        onRunInWine(installer)
                    }
                    Button("Extract Directly") { startExtraction() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        case .extracting:
            HStack {
                Button("Cancel", role: .cancel) { extraction?.cancel() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
            }
        case .installingRedists:
            HStack { Spacer() }
        case .redists(let gameDir, let redists):
            HStack {
                Button("Skip") { phase = .done(gameDir) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Install Dependencies") {
                    installRedists(redists, thenContinueTo: gameDir)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        case .done(let directory):
            HStack {
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Add Game…") { addGame(from: directory) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        case .failed:
            HStack {
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Run Installer in Wine") {
                    dismiss()
                    onRunInWine(installer)
                }
            }
        }
    }

    private var choiceMessage: String {
        if isRepack {
            return "“\(installer.lastPathComponent)” packs its data with a custom decompressor (ISDone/FreeArc). Direct extraction can't unpack it — run the installer instead."
        }
        var message = "“\(installer.lastPathComponent)” can be unpacked directly into the bottle — faster and more reliable than running the installer."
        let parts = InnoExtractor.companionParts(of: installer)
        if !parts.isEmpty {
            message += " Multi-part backup detected: \(parts.count) companion .bin file\(parts.count == 1 ? "" : "s") will be included."
        }
        return message
    }

    private func startExtraction(shellOnly: Bool = false) {
        phase = .extracting
        extraction = Task {
            do {
                let directory = try await gameInstaller.extractInnoInstaller(
                    installer,
                    bottle: bottle,
                    bottleManager: bottleManager,
                    shellOnly: shellOnly
                )
                let redists = InnoExtractor.bundledRedists(in: directory)
                phase = redists.isEmpty
                    ? .done(directory)
                    : .redists(gameDir: directory, redists: redists)
            } catch is CancellationError {
                dismiss()
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func installRedists(_ redists: [URL], thenContinueTo gameDir: URL) {
        phase = .installingRedists
        Task {
            do {
                // Redists run the DEFAULT wine — one runtime per prefix.
                try await gameLauncher.whileInstalling(in: bottle) {
                    try await redistInstaller.install(
                        redists,
                        bottle: bottle,
                        bottleManager: bottleManager,
                        wineManager: wineManager
                    )
                }
                phase = .done(gameDir)
            } catch is CancellationError {
                phase = .done(gameDir)
            } catch {
                // The game is extracted and playable; dependencies can
                // be retried later. Report but continue.
                registrationError = "Some dependencies failed: \(error.localizedDescription)"
                phase = .done(gameDir)
            }
        }
    }

    private func addGame(from directory: URL) {
        guard let exe = FilePicker.chooseExecutable(
            title: "Choose the game's .exe",
            startingAt: directory
        ) else { return }
        do {
            try gameInstaller.registerGame(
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

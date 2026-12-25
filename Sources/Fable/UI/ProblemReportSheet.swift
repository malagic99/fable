import SwiftUI

/// Shows a game's problem report in full, then saves it where the user
/// chooses. Nothing leaves the Mac from here.
struct ProblemReportSheet: View {
    let game: Game
    let bottle: Bottle
    let extra: [CompatibilityFinding]

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var bottleManager: BottleManager
    @EnvironmentObject private var runRecorder: RunRecorder

    @State private var report: ProblemReport?
    /// Off until the user wants it: a log can hold anything the game prints.
    @State private var includeLog = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if let report {
                        ScrollView {
                            Text(verbatim: report.text(includingLog: includeLog))
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 340)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 340)
                    }
                } header: {
                    Text("Problem Report")
                }

                Section {
                    Toggle("Include the end of the log", isOn: $includeLog)
                        .disabled(report?.logEnd == nil)
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text("Fable sends nothing. It takes out names, passwords and account numbers, but can miss one, so read the text before you share it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            SheetActionBar {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            } trailing: {
                Button("Save…") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(report == nil)
            }
        }
        .frame(width: 620, height: 600)
        .task { await load() }
    }

    private func load() async {
        guard let last = runRecorder.last[game.id] else { return }
        let game = game, bottleID = bottle.id, extra = extra
        let store = RunStore(bottles: bottleManager.bottlesDirectory), steamRoot = bottleManager.steamRoot(for: bottle)
        report = await Task.detached(priority: .userInitiated) {
            ProblemReport.gather(
                last, game: game, bottle: bottleID, store: store, logs: AppPaths.logs, steamRoot: steamRoot, extra: extra)
        }.value
    }

    private func save() {
        guard let report else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = report.fileName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(report.text(includingLog: includeLog).utf8).write(to: url, options: .atomic)
            dismiss()
        } catch {
            errorMessage = L10n.string("problem_report.not_saved", error.localizedDescription)
        }
    }
}

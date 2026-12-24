import SwiftUI

/// A change waits for an answer: going on replaces the restore point that
/// holds what the last undo put aside, and that can't be brought back.
struct UndoLossQuestion {
    let message: String
    let goOn: () -> Void

    init(_ loss: RestorePointError, goOn: @escaping () -> Void) {
        message = loss.localizedDescription
        self.goOn = goOn
    }
}

extension View {
    /// Asks `question`, naming the date and the games that would be lost.
    func confirmingUndoLoss(_ question: Binding<UndoLossQuestion?>) -> some View {
        confirmationDialog(
            L10n.string("restore.replace.title"),
            isPresented: Binding(get: { question.wrappedValue != nil }, set: { if !$0 { question.wrappedValue = nil } }),
            presenting: question.wrappedValue
        ) { asked in
            Button(L10n.string("restore.replace.confirm"), role: .destructive) { asked.goOn() }
            Button("Cancel", role: .cancel) {}
        } message: { asked in
            Text(asked.message)
        }
    }
}

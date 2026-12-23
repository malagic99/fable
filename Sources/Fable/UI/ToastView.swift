import SwiftUI

/// App-wide transient notifications (success/error/info), shown bottom
/// center and auto-dismissed.
@MainActor
final class ToastCenter: ObservableObject {
    struct Toast: Identifiable, Equatable {
        enum Style {
            case success, error, info
        }
        let id = UUID()
        let message: String
        let style: Style
        /// Worth reading: comes back if something else replaces it early.
        var isAdvice = false
    }

    @Published private(set) var current: Toast?
    /// True while what's shown is a step still being worked on.
    var isShowingProgress: Bool { current != nil && current?.id == progress?.id }
    private var dismissTask: Task<Void, Never>?
    /// Stays up until its work is done; other toasts only cover it briefly.
    private var progress: Toast?
    private var waitingAdvice: [Toast] = []

    func show(_ message: String, style: Toast.Style = .info, seconds: Int? = nil) {
        present(Toast(message: message, style: style), for: .seconds(seconds ?? (style == .error ? 6 : 3)))
    }

    /// A message the user should get to read: waits its turn behind whatever
    /// is up instead of replacing it or being lost under it.
    func advise(_ message: String, style: Toast.Style = .info) {
        guard current?.message != message, !waitingAdvice.contains(where: { $0.message == message }) else { return }
        waitingAdvice.append(Toast(message: message, style: style, isAdvice: true))
        if current == nil { showNext() }
    }

    /// Shows `message` until ``endProgress(_:)`` is called with the result.
    func startProgress(_ message: String) -> Toast.ID {
        let toast = Toast(message: message, style: .info)
        progress = toast
        present(toast, for: nil)
        return toast.id
    }

    func endProgress(_ id: Toast.ID) {
        guard progress?.id == id else { return }
        progress = nil
        if current?.id == id { showNext() }
    }

    private func present(_ toast: Toast, for duration: Duration?) {
        if let current, current.isAdvice { waitingAdvice.insert(current, at: 0) }
        current = toast
        dismissTask?.cancel()
        guard let duration else { return }
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, self?.current == toast else { return }
            self?.showNext()
        }
    }

    private func showNext() {
        current = nil
        if let progress {
            present(progress, for: nil)
        } else if !waitingAdvice.isEmpty {
            present(waitingAdvice.removeFirst(), for: .seconds(6))
        }
    }

    func success(_ message: String) { show(message, style: .success) }
    func error(_ message: String) { show(message, style: .error) }
}

struct ToastOverlay: ViewModifier {
    @EnvironmentObject private var toastCenter: ToastCenter

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let toast = toastCenter.current {
                HStack(spacing: 8) {
                    Image(systemName: icon(for: toast.style))
                        .foregroundStyle(color(for: toast.style))
                    Text(toast.message)
                        .lineLimit(5)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.quaternary))
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(toast.id)
            }
        }
        .animation(.spring(duration: 0.3), value: toastCenter.current)
    }

    private func icon(for style: ToastCenter.Toast.Style) -> String {
        switch style {
        case .success: "checkmark.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        }
    }

    private func color(for style: ToastCenter.Toast.Style) -> Color {
        switch style {
        case .success: .green
        case .error: .yellow
        case .info: .blue
        }
    }
}

extension View {
    func toastOverlay() -> some View {
        modifier(ToastOverlay())
    }
}

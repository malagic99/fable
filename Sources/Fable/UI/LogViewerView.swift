import SwiftUI

/// In-app log viewer: monospaced, auto-refreshing while the file grows,
/// with an errors-only filter. Finder reveal stays as the escape hatch.
struct LogViewerView: View {
    let logURL: URL

    @Environment(\.dismiss) private var dismiss

    @State private var content = ""
    @State private var errorsOnly = false
    /// True when the file is bigger than what's shown.
    @State private var isTail = false

    /// How much of the end of the log is shown. Wine logs can grow to many
    /// GB; reading the whole file every second on the main thread froze the
    /// app (scan 2026-12-04). The full file is one click away in Finder.
    nonisolated private static let shownBytes = 256 * 1024

    private var displayedLines: [String] {
        let lines = content.components(separatedBy: "\n")
        guard errorsOnly else { return lines }
        return lines.filter {
            $0.localizedCaseInsensitiveContains("err:")
                || $0.localizedCaseInsensitiveContains("error")
                || $0.localizedCaseInsensitiveContains("warn:")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(logURL.lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Toggle("Errors only", isOn: $errorsOnly)
                    .toggleStyle(.checkbox)
            }
            .padding(12)

            if isTail {
                Text(L10n.string("log.showing_tail"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(displayedLines.enumerated()), id: \.offset) { index, line in
                            Text(line.isEmpty ? " " : line)
                                .font(.caption.monospaced())
                                .foregroundStyle(lineColor(line))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .padding(10)
                }
                .background(.black.opacity(0.04))
                .onChange(of: displayedLines.count) {
                    proxy.scrollTo(displayedLines.count - 1, anchor: .bottom)
                }
            }

            Divider()

            SheetActionBar {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([logURL])
                }
            } trailing: {
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 640, height: 420)
        .task {
            // Refresh while open: off the main thread, the end of the file
            // only, and only when it changed since the last look.
            var lastSize: Int64 = -1
            while !Task.isCancelled {
                let url = logURL
                let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1)
                if size < 0 {
                    content = L10n.string("log.unavailable")
                    isTail = false
                } else if size != lastSize {
                    lastSize = size
                    let tail = await Task.detached(priority: .utility) {
                        GameLauncher.logTail(of: url, maxBytes: Self.shownBytes)
                    }.value
                    isTail = size > Int64(Self.shownBytes)
                    // A cut can land mid-line: drop the partial first line.
                    content = isTail ? String(tail.drop { $0 != "\n" }.dropFirst()) : tail
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func lineColor(_ line: String) -> Color {
        if line.contains("err:") { return .red }
        if line.contains("warn:") { return .orange }
        return .primary
    }
}

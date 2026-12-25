import Darwin
import Foundation

/// Keeps the logs directory from eating the disk. Wine debug output is
/// redirected per-launch to a log file, and logs accumulate across launches.
/// `LogLimiter` keeps a log short while a game writes to it. This does the
/// same for finished logs that are too big anyway (from an older Fable, a
/// desktop shortcut, or DXVK), then trims the directory to a budget, oldest
/// first.
///
/// Skips anything modified in the last few minutes and anything a program
/// still has open, so it never yanks the log of a game that is running.
enum LogPruner {
    private struct Log {
        let url: URL
        let length: Int64
        /// What it takes up on the disk: less than its length with a hole.
        let size: Int64
        let date: Date
    }

    static func prune(
        directory: URL = AppPaths.logs,
        maxFileBytes: Int64 = 200 * 1_048_576,     // 200 MB: any single log past this is runaway
        maxTotalBytes: Int64 = 500 * 1_048_576,    // 500 MB: total budget across all logs
        activeWindow: TimeInterval = 300,          // don't touch logs written in the last 5 min
        now: Date = .now,
        limits: LogLimiter.Limits = LogLimiter.Limits(),
        fileManager fm: FileManager = .default
    ) {
        let keys: Set<URLResourceKey> = [
            .fileSizeKey, .fileAllocatedSizeKey, .contentModificationDateKey, .isRegularFileKey,
        ]
        guard let items = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys)
        ) else { return }

        let cutoff = now.addingTimeInterval(-activeWindow)
        func inactive(_ url: URL) -> Log? {
            let url = URL(filePath: url.path)  // without the values it remembers
            guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true else { return nil }
            let date = v.contentModificationDate ?? .distantPast
            guard date < cutoff else { return nil }  // skip active logs
            let length = Int64(v.fileSize ?? 0)
            return Log(url: url, length: length, size: min(length, Int64(v.fileAllocatedSize ?? .max)), date: date)
        }

        // 1. Shorten any single runaway log over the per-file cap, and any
        // that still has the hole its limiter was stopped before removing.
        let files = items.compactMap(inactive).compactMap { file -> Log? in
            if file.url.lastPathComponent.hasSuffix(LogLimiter.copySuffix) {
                try? fm.removeItem(at: file.url)  // Fable was stopped while it made this copy
                return nil
            }
            guard file.length > maxFileBytes || (file.length > limits.whole && file.size < file.length),
                  !isOpen(file.url) else { return file }
            shorten(file.url, limits: limits, over: maxFileBytes)
            return inactive(file.url)
        }

        // 2. Trim the remaining total to budget: what couldn't be shortened
        // first, then the oldest.
        var total = files.reduce(Int64(0)) { $0 + $1.size }
        guard total > maxTotalBytes else { return }
        // One in use can't go, so it doesn't count: the others would go for it.
        let oldestFirst = files.filter { !isOpen($0.url) }.sorted { $0.date < $1.date }
        total = oldestFirst.reduce(0) { $0 + $1.size }
        for file in oldestFirst.filter({ $0.size > maxFileBytes }) + oldestFirst.filter({ $0.size <= maxFileBytes }) {
            if total <= maxTotalBytes { break }
            guard !isOpen(file.url), (try? fm.removeItem(at: file.url)) != nil else { continue }
            total -= file.size
        }
    }

    private static func shorten(_ log: URL, limits: LogLimiter.Limits, over size: Int64) {
        let file = open(log.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard file >= 0 else { return }
        defer { close(file) }
        var limits = limits
        limits.whole = size
        LogLimiter.finish(file, limits: limits)
    }

    /// Whether another program has the file open. Asks about every program,
    /// which takes about 0.1 s.
    static func isOpen(_ file: URL) -> Bool {
        var programs = [pid_t](repeating: 0, count: 256)
        let bytes = proc_listpidspath(
            UInt32(PROC_ALL_PIDS), 0, file.path, 0, &programs, Int32(programs.count * MemoryLayout<pid_t>.size))
        // It can't be told: leave the file alone.
        guard bytes >= 0 else { return true }
        return programs.prefix(Int(bytes) / MemoryLayout<pid_t>.size).contains { $0 != getpid() }
    }
}

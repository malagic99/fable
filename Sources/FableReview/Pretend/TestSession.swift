import SwiftUI

/// Notes what happens while someone tries the app. Off until started, kept in
/// memory, and saved only where the person running the test chooses.
@MainActor @Observable final class TestSession {
    struct Entry: Identifiable { let id = UUID(); let at: TimeInterval; let text: String }
    struct Task_: Identifiable { let id = UUID(); let text: String; var began: TimeInterval?, took: TimeInterval?, result: String? }
    static let script = ["Set Fable up, starting from nothing.", "Find out whether Portal 2 will run on this Mac.", "Install it.", "Play it, then come back to Fable.", "Make it run without a frame rate limit.",
                         "Find a game to play tonight, without searching by name.", "Something went wrong with a game. Find out what.", "Find out what Fable sends over the internet.", "Remove a game you’re done with."]
    var entries: [Entry] = []
    var tasks = TestSession.script.map { Task_(text: $0) }
    var began: Date?
    var running = false
    private var now: TimeInterval { began.map { Date().timeIntervalSince($0) } ?? 0 }
    func log(_ t: String) { if running { entries.append(Entry(at: now, text: t)) } }
    func start() { entries = []; tasks = Self.script.map { Task_(text: $0) }; began = Date(); running = true; log("Session started") }
    func stop() { log("Session ended"); running = false }
    func begin(_ i: Int) { tasks[i].began = now; tasks[i].took = nil; tasks[i].result = nil; log("TASK: \(tasks[i].text)") }
    func finish(_ i: Int, _ r: String) { tasks[i].took = now - (tasks[i].began ?? now); tasks[i].result = r; log("TASK \(r.uppercased()): \(tasks[i].text)") }
    static func clock(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
    var report: String {
        "# Fable review session\n\n## Tasks\n" + tasks.map { "- \($0.text) \($0.result.map { r in "**\(r)**" } ?? "Not tried")\($0.took.map { ", " + Self.clock($0) } ?? "")" }.joined(separator: "\n")
            + "\n\n## What happened\n" + entries.map { "- \(Self.clock($0.at)) \($0.text)" }.joined(separator: "\n") + "\n"
    }
}
struct TestSessionView: View {
    @Bindable var session: TestSession
    @State private var remark = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Say this first").font(.headline)
            Text("“I’m testing the app, not you. Nothing here is really downloaded, installed or played. Think out loud, and stop whenever you like. The app notes which buttons you use, not what you type, and the notes stay on this Mac.”").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(session.running ? "End session" : "Start session") { session.running ? session.stop() : session.start() }.buttonStyle(.borderedProminent)
                Button("Save notes…") { save() }.disabled(session.entries.isEmpty)
            }
            Divider()
            ForEach(Array(session.tasks.enumerated()), id: \.element.id) { i, t in
                HStack(alignment: .firstTextBaseline) {
                    Text("\(i + 1). \(t.text)").fixedSize(horizontal: false, vertical: true); Spacer()
                    if let r = t.result { Text("\(r), \(TestSession.clock(t.took ?? 0))").foregroundStyle(.secondary).monospacedDigit(); Button("Again") { session.begin(i) } }
                    else if t.began != nil { Button("Did it") { session.finish(i, "Did it") }; Button("Needed help") { session.finish(i, "Needed help") }; Button("Gave up") { session.finish(i, "Gave up") } }
                    else { Button("Begin") { session.begin(i) } }
                }.disabled(!session.running)
            }
            HStack { TextField("What you noticed", text: $remark).onSubmit(add); Button("Add", action: add) }.disabled(!session.running)
            List(session.entries.reversed()) { e in HStack(alignment: .firstTextBaseline) { Text(TestSession.clock(e.at)).foregroundStyle(.secondary).monospacedDigit(); Text(e.text) } }.frame(minHeight: 140)
        }.padding(20).frame(minWidth: 560, minHeight: 720)
    }
    private func add() { if !remark.isEmpty { session.log("NOTE: \(remark)"); remark = "" } }
    private func save() {
        let p = NSSavePanel(); p.nameFieldStringValue = "Fable review \(Date().formatted(.iso8601.year().month().day())).md"
        if p.runModal() == .OK, let u = p.url { try? session.report.write(to: u, atomically: true, encoding: .utf8) }
    }
}

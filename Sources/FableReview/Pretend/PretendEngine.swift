import Foundation

/// Plays the part of Wine, Steam and the network. Starts no program, writes no
/// game and downloads nothing: every event below is a timer.
@MainActor @Observable final class PretendEngine: PlayEngine {
    enum NextLaunch: String, CaseIterable { case fine = "Works", crash = "Crashes, and Fable knows why", mystery = "Crashes, and Fable doesn’t know why", slow = "Is slow to start" }
    enum NextInstall: String, CaseIterable { case fine = "Works", offline = "Loses the internet", full = "Runs out of space" }
    /// These hold until the person running the test changes them back.
    var nextLaunch = NextLaunch.fine
    var nextInstall = NextInstall.fine
    var nextSetup = NextInstall.fine
    /// 1 feels like the real thing; 5 skips ahead.
    var speed = 1.0

    var known: [Game] { SampleLibrary.all }

    func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds / speed)) }

    private func stream<E: Sendable>(_ body: @escaping @MainActor (AsyncStream<E>.Continuation) async -> Void) -> AsyncStream<E> {
        AsyncStream { c in
            let t = Task { @MainActor in await body(c); c.finish() }
            c.onTermination = { _ in t.cancel() }
        }
    }
    func install(_ game: Game) -> AsyncStream<InstallEvent> {
        stream { [self] c in
            // About 20 to 45 seconds whatever the size, so a test doesn't stall.
            let total = min(45, 18 + game.sizeGB * 0.35), ticks = Int(total * 4)
            for i in 1...ticks {
                await pause(0.25)
                if Task.isCancelled { return }
                let f = Double(i) / Double(ticks)
                if f > 0.4, nextInstall == .offline { c.yield(.failed("The internet connection dropped. What’s downloaded so far is kept.")); return }
                if f > 0.4, nextInstall == .full { c.yield(.failed("This Mac is out of space. \(game.name) needs \(sizeName(game.sizeGB * 0.6)) more.")); return }
                let left = Int((total * (1 - f)).rounded(.up))
                c.yield(.progress(Install(fraction: f, speed: game.sizeGB * 1000 / total * (0.9 + 0.2 * abs(sin(Double(i) / 6))), secondsLeft: left, phase: f < 0.85 ? "Downloading" : f < 0.95 ? "Unpacking" : "Choosing its settings")))
            }
            c.yield(.done)
        }
    }
    func launch(_ game: Game, signedIn: @escaping @MainActor () -> Bool) -> AsyncStream<LaunchEvent> {
        stream { [self] c in
            let slow = nextLaunch == .slow ? 4.0 : 1.0
            for step in LaunchStep.allCases {
                c.yield(.began(step))
                if step == .signIn, !signedIn() {
                    c.yield(.needsSignIn)
                    while !signedIn() { try? await Task.sleep(for: .milliseconds(200)); if Task.isCancelled { return } }
                }
                await pause([.steam: 4, .signIn: 3, .game: 2.5][step]! * slow)
                if Task.isCancelled { return }
                if step == .game, nextLaunch == .crash || nextLaunch == .mystery { c.yield(.crashed(clue: nextLaunch == .crash ? "It couldn’t start its graphics." : nil)); return }
                c.yield(.finished(step))
            }
            c.yield(.open)
        }
    }
    func setUp(steps: Int, download: Int) -> AsyncStream<SetupEvent> {
        stream { [self] c in
            for i in 0..<steps {
                c.yield(.began(i))
                if i == download {
                    for n in 1...60 {
                        await pause(0.25)
                        if Task.isCancelled { return }
                        if n == 25, nextSetup == .offline { c.yield(.failed(i, "The internet connection dropped. Nothing is lost.")); return }
                        if n == 25, nextSetup == .full { c.yield(.failed(i, "This Mac needs 2 GB of free space. Make some room, then try again.")); return }
                        c.yield(.progress(Double(n) / 60))
                    }
                } else { await pause(i > download ? 2.5 : 0.7) }
                if Task.isCancelled { return }
                c.yield(.finished(i))
            }
        }
    }
    func diagnose(_ g: Game) -> Diagnosis {
        var c = [Check(title: "Fable itself", detail: "Works. It passed its test."), Check(title: "Steam", detail: "Signed in and running."),
                 Check(title: "The game’s files", detail: "Complete."), Check(title: "Your settings", detail: g.graphics == "Chosen by Fable" ? "Nothing unusual." : "Graphics is set by hand. Fable’s own choice may do better.")]
        guard g.crashed else {
            c.append(Check(title: "The last run", detail: g.lastPlayed == nil ? "Not played yet." : "Ended normally."))
            return Diagnosis(checks: c, answer: "Fable found nothing wrong. If it stutters or closes, open “Change how it plays” on its page and turn on “Use less memory”.", fix: nil)
        }
        c.append(Check(title: "The last run", detail: g.clue ?? "It stopped, and left no message Fable recognizes.", ok: false))
        // Trying the same thing twice isn't a suggestion.
        guard g.clue != nil, g.graphics != "DXMT" else { return Diagnosis(checks: c, answer: "Fable doesn’t know how to fix this one. Trying again sometimes works. If it doesn’t, a report helps us find out.", fix: nil) }
        return Diagnosis(checks: c, answer: "Fable can draw this game a different way. That may fix it, and you can undo it at any time.", fix: "DXMT")
    }
}

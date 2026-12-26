import Darwin
import Foundation

/// Where Fable starts. It is the app unless its first argument is `--cli`:
/// then it answers one command and quits, before the app takes its lock,
/// loads anything or shows a window. With `--limit-log`, which Fable starts
/// itself, it only keeps one log short (`LogLimiter`).
@main
@MainActor
enum FableMain {
    static func main() {
        if CommandLine.arguments.dropFirst().first == LogLimiter.argument {
            LogLimiter.run()
            return
        }
        guard let arguments = CommandMode.command(from: CommandLine.arguments) else {
            switch Interface.current {
            case .classic: FableApp.main()
            case .new: NewFableApp.main()
            }
            return
        }
        let mode = CommandMode()
        // Bad usage is answered below, by `run`.
        if let (command, given) = try? CommandRegistry.parse(arguments) {
            if let lab = given.lab {
                do {
                    try LabSeal.enter(
                        lab: lab, isNew: command.spec.createsLab, readsRealData: command.spec.readsRealData,
                        arguments: CommandLine.arguments)
                } catch {
                    finish(mode.answer(to: error, command: command.spec.name))
                }
            }
            // The others can simply be ended.
            if command.spec.effect != .reads { signals = catchSignals(mode.stop) }
        }
        Task { finish(await mode.run(arguments)) }
        dispatchMain()
    }

    private static var signals: [any DispatchSourceSignal] = []

    /// Lets a run stop Wine and report before Fable ends. Not on the main
    /// actor: the handlers run wherever the signal arrives.
    nonisolated private static func catchSignals(_ stop: StopSignal) -> [any DispatchSourceSignal] {
        // Whoever read the progress is gone. That mustn't end the run.
        signal(SIGPIPE) { _ in }
        return [SIGINT, SIGTERM, SIGHUP].map { number in
            // A handler that does nothing, rather than SIG_IGN: programs
            // started from here would inherit that.
            signal(number) { _ in }
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { stop.stop() }
            source.resume()
            return source
        }
    }

    private static func finish(_ answer: CommandMode.Answer) -> Never {
        if let output = answer.output { try? FileHandle.standardOutput.write(contentsOf: Data((output + "\n").utf8)) }
        if let message = answer.message { try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8)) }
        exit(answer.exitCode.rawValue)
    }
}

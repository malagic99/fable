import Darwin
import Foundation

/// Where Fable starts. It is the app unless its first argument is `--cli`:
/// then it answers one command and quits, before the app takes its lock,
/// loads anything or shows a window.
@main
@MainActor
enum FableMain {
    static func main() {
        guard let command = CommandMode.command(from: CommandLine.arguments) else {
            FableApp.main()
            return
        }
        let answer = CommandMode().run(command)
        if let output = answer.output { try? FileHandle.standardOutput.write(contentsOf: Data((output + "\n").utf8)) }
        if let message = answer.message { try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8)) }
        exit(answer.exitCode.rawValue)
    }
}

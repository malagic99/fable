import Foundation
import Testing
@testable import Fable

/// The documents an agent works from say what the code does.
@MainActor
struct ProtocolDocsTests {
    private static let docs = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "docs", directoryHint: .isDirectory)

    private func text(_ name: String) throws -> String {
        try String(contentsOf: Self.docs.appending(path: name), encoding: .utf8)
    }

    /// The lines below a heading, up to the next one of its level or above.
    private func section(_ heading: String, of name: String) throws -> [Substring] {
        let lines = try text(name).split(whereSeparator: \.isNewline)
        let start = try #require(lines.firstIndex { $0 == heading }, "\(name) has no “\(heading)”")
        let level = heading.prefix { $0 == "#" }.count
        return Array(lines[(start + 1)...].prefix { line in
            let marks = line.prefix { $0 == "#" }.count
            return marks == 0 || marks > level
        })
    }

    /// The code in the first column of a section's tables.
    private func firstColumn(_ heading: String, of name: String) throws -> [String] {
        try section(heading, of: name).filter { $0.hasPrefix("| `") }.compactMap { row in
            row.dropFirst(3).split(separator: "`", maxSplits: 1).first?.replacingOccurrences(of: #"\|"#, with: "|")
        }
    }

    /// What stands between ``` marks of this language.
    private func codeBlocks(_ language: String, in name: String) throws -> [String] {
        try text(name).components(separatedBy: "```\(language)\n").dropFirst()
            .compactMap { $0.components(separatedBy: "```").first }
    }

    @Test
    func theCommandListIsComplete() throws {
        #expect(try firstColumn("## Commands", of: "CLI.md").sorted() == CommandRegistry.all.map(\.spec.usage).sorted())
    }

    @Test(arguments: ["CLI.md", "AGENT-PROTOCOL.md"])
    func everyExampleIsACommand(name: String) throws {
        let examples = try codeBlocks("bash", in: name).flatMap { $0.split(whereSeparator: \.isNewline) }
            .compactMap { $0.components(separatedBy: "Fable --cli ").dropFirst().first }
        #expect(!examples.isEmpty)
        for example in examples {
            #expect(throws: Never.self, "\(example)") {
                try CommandRegistry.parse(example.split(separator: " ").map(String.init))
            }
        }
    }

    @Test
    func everyCodeStatusAndStepIsExplained() throws {
        #expect(try firstColumn("## Step codes", of: "RESULTS.md").sorted() == StepCode.allCases.map(\.rawValue).sorted())
        #expect(try firstColumn("### Status", of: "RESULTS.md") == CanaryStatus.allCases.map(\.rawValue))
        #expect(try firstColumn("### Steps", of: "RESULTS.md") == CanaryRung.ID.allCases.map(\.rawValue))
    }

    /// Reading one and writing it again loses nothing, so every field in it
    /// is a real one.
    @Test
    func theExamplesAreRealFiles() throws {
        func check<T: Codable>(_ type: T.Type, _ data: Data) throws -> T {
            let value = try CheckFormat.decoder.decode(type, from: data)
            let written = try JSONSerialization.jsonObject(with: try CheckFormat.encoder.encode(value)) as? NSDictionary
            let given = try JSONSerialization.jsonObject(with: data) as? NSDictionary
            #expect(given != nil && written == given)
            return value
        }
        var formats: [String] = []
        for block in try codeBlocks("json", in: "RESULTS.md") {
            let data = Data(block.utf8)
            let format = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["format"] as? String)
            formats.append(format)
            switch format {
            case "fable.result":
                let result = try check(CheckResult.self, data)
                #expect(result.status == CheckResult.status(of: result.steps, ending: result.ending))
                #expect(result.counts == CheckResult.counts(of: result.steps))
            case "fable.case": _ = try check(CheckCase.self, data)
            case "fable.comparison": _ = try check(CheckComparison.self, data)
            case "fable.run": _ = try check(RunRecord.self, data)
            default: Issue.record("unknown format \(format)")
            }
        }
        #expect(formats == ["fable.result", "fable.case", "fable.case", "fable.comparison", "fable.run"])
    }

    private struct KnownIssue: Decodable {
        enum Status: String, Decodable { case open, workaround, fixed }
        enum Checker: String, Decodable { case owner, agent }

        let id, symptom, applies: String
        let status: Status
        let evidence, date: String
        let checkedBy: Checker
        let branch: String?
    }

    @Test
    func everyKnownIssueSaysWhoCheckedItAndWhen() throws {
        let issues = try JSONDecoder().decode([KnownIssue].self, from: Data(try text("known-issues.json").utf8))
        #expect(!issues.isEmpty)
        #expect(Set(issues.map(\.id)).count == issues.count)
        for issue in issues {
            #expect(![issue.id, issue.symptom, issue.applies, issue.evidence, issue.branch ?? "-"].contains(""), "\(issue.id)")
            #expect(throws: Never.self, "\(issue.id)") {
                try Date(issue.date, strategy: .iso8601.year().month().day())
            }
        }
    }
}

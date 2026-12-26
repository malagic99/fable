import Foundation
import Testing
@testable import Fable

/// Folders for a test, removed afterwards. Their path has everything in it
/// that a rule or a shell could stumble over.
final class LabPlace: Sendable {
    let folder: URL
    /// A home folder with Fable's data folder in it.
    var home: URL { folder.appending(path: "home", directoryHint: .isDirectory) }
    var real: URL { home.appending(path: "Library/Application Support/Fable", directoryHint: .isDirectory) }
    var lab: URL { folder.appending(path: "the lab", directoryHint: .isDirectory) }

    init() throws {
        let place = FileManager.default.temporaryDirectory
            .appending(path: #"Fable (lab) "é" 'x' \#(UUID().uuidString)"#, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        folder = try #require(place.asOnDisk)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    @discardableResult
    func write(_ text: String, _ path: String) throws -> URL {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    func link(_ path: String, to target: String) throws {
        let link = folder.appending(path: path)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target)
    }

    func exists(_ path: String) -> Bool { Lab.kind(of: folder.appending(path: path)) != nil }

    static let components = "home/Library/Application Support/Fable/Components"

    /// Two small engines, one of them with a record, and one that is half made.
    func addEngines() throws {
        try write("wine", "\(Self.components)/gptk/3.0/bin/wine")
        try link("\(Self.components)/gptk/3.0/bin/wine64", to: "wine")
        try write("dxmt", "\(Self.components)/dxmt/0.80/d3d11.dll")
        try write("half", "\(Self.components)/sikarugir11/11.0/bin/wine")
        try RuntimeIntegrity.record(
            root: real.appending(path: "Components/gptk/3.0"), componentID: "gptk", version: "3.0", origin: .installed)
    }

    func makeLab(_ ids: [String] = ["gptk", "dxmt", "sikarugir11", "sikarugir"], stop: StopSignal = StopSignal(), optional: Set<String> = []) async throws -> Lab {
        try await Lab.make(at: lab, copying: ids, optional: optional, from: real, stop: stop, progress: { _ in })
    }
}

@Suite(.timeLimit(.minutes(2)))
struct LabTests {
    // MARK: The data folder

    @Test
    func theTestsNeverUseTheRealDataFolder() throws {
        let used = try #require(AppPaths.applicationSupport.asOnDisk), real = try #require(AppPaths.realApplicationSupport.asOnDisk)
        #expect(!used.isIn(real) && !real.isIn(used))
    }

    @Test(arguments: [
        (["Fable"], [:], "Fable", "/usual"),
        (["Fable", "--cli", "games", "list"], [:], "Fable", "/usual"),
        (["Fable", "--cli", "games", "list", "--lab", "/a/../lab"], [:], "Fable", "/lab/data"),
        (["Fable", "--cli", "games", "list", "--lab"], [:], "Fable", "/usual"),
        // The app looks at neither.
        (["Fable", "--lab", "/lab"], ["FABLE_LAB_DIR": "/lab"], "Fable", "/usual"),
        (["Fable", "--cli", "version"], ["FABLE_LAB_DIR": "/lab"], "Fable", "/usual"),
        // A beta by another name still finds its bottles.
        (["Fable Beta"], [:], "Fable Beta", "/usual"),
        (["MyTests"], ["FABLE_LAB_DIR": "/lab"], "MyTests", "/usual"),
        (["x"], [:], "xctest", "/temporary"),
        (["x"], ["CFFIXED_USER_HOME": ""], "swiftpm-testing-helper", "/temporary"),
        (["x"], ["CFFIXED_USER_HOME": "/spare"], "swiftpm-testing-helper", "/usual"),
        (["x"], ["CFFIXED_USER_HOME": "/spare", "FABLE_LAB_DIR": "/lab"], "swiftpm-testing-helper", "/lab/data"),
    ] as [([String], [String: String], String, String)])
    func theFolderIsChosen(arguments: [String], environment: [String: String], name: String, expected: String) {
        #expect(AppPaths.chosenFolder(
            arguments: arguments, environment: environment, processName: name,
            usual: URL(filePath: "/usual"), temporary: URL(filePath: "/temporary")).path == expected)
    }

    // MARK: Where a lab may be

    private func isAllowed(_ root: URL, _ place: LabPlace) throws -> Bool {
        do {
            try Lab.checkAllowed(root, real: place.real, home: place.home)
            return true
        } catch LabError.notAllowed { return false }
    }

    @Test
    func aLabIsNeverTheRealDataOrTheHomeFolder() throws {
        let place = try LabPlace()
        try place.link("to real", to: place.real.path)
        try place.link("to home", to: "home")
        try place.link("to nothing", to: "/Volumes/Not There")
        for path in ["home/Library/Application Support/Fable", "home/Library/Application Support/Fable/Bottles/new",
                     "home/library/APPLICATION support/fable", "home/Library/Application Support", "home/Library", "home", "",
                     "to real", "to real/new", "to home", "to home/Library", "to nothing", "to nothing/new"] {
            #expect(try !isAllowed(place.folder.appending(path: path), place), "\(path)")
        }
        #expect(try !isAllowed(URL(filePath: "/"), place))
        for path in ["the lab", "home/lab", "home/Library/Application Support/Fable 2", "to home/lab"] {
            #expect(try isAllowed(place.folder.appending(path: path), place), "\(path)")
        }
        // Before there is any real data, in whatever letters.
        try FileManager.default.removeItem(at: place.real)
        #expect(try !isAllowed(place.home.appending(path: "Library/Application Support/FABLE"), place))
    }

    @Test
    func thisAccountsOwnFoldersAreRefused() throws {
        let real = AppPaths.realApplicationSupport
        let otherName = URL(filePath: "/System/Volumes/Data" + real.path)
        for folder in [real, real.appending(path: "x"), AppPaths.accountHome, AppPaths.usualApplicationSupport, otherName] {
            #expect(throws: LabError.self, "\(folder.path)") { try Lab.checkAllowed(folder) }
        }
    }

    // MARK: Making

    @Test
    func aLabGetsTheFinishedEngines() async throws {
        let place = try LabPlace()
        try place.addEngines()
        let lab = try await place.makeLab()
        let record = try Lab(existing: place.lab).record()
        #expect(record.engines.mapValues { $0.keys.sorted() } == ["gptk": ["3.0"], "dxmt": ["0.80"]])
        #expect(record.engines["gptk"]?["3.0"]?.matchesRecord == true)
        #expect(record.engines["dxmt"]?["0.80"]?.matchesRecord == nil)
        #expect(record.engines["dxmt"]?["0.80"]?.filesID?.count == 64)
        let copy = lab.place(of: "gptk", "3.0")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: copy.appending(path: "bin/wine64").path) == "wine")
        #expect(try RuntimeIntegrity.verify(root: copy).isIntact)

        // The original doesn't change with it.
        try Data("changed".utf8).write(to: copy.appending(path: "bin/wine"))
        #expect(try RuntimeIntegrity.verify(root: place.real.appending(path: "Components/gptk/3.0")).isIntact)
        // Once more: what is missing is added, what is there stays as it is.
        try place.write("new", "\(LabPlace.components)/gptk/4.0/bin/wine")
        _ = try await place.makeLab()
        #expect(try lab.record().engines["gptk"]?.keys.sorted() == ["3.0", "4.0"])
        #expect(try String(contentsOf: copy.appending(path: "bin/wine"), encoding: .utf8) == "changed")
    }

    @Test
    func anEngineNamedTwiceIsCopiedOnce() async throws {
        let place = try LabPlace()
        try place.addEngines()
        let lab = try await place.makeLab(["gptk", "dxmt", "gptk"])
        #expect(try lab.record().engines.mapValues { $0.keys.sorted() } == ["gptk": ["3.0"], "dxmt": ["0.80"]])
    }

    /// The outer one's next run empties `work`, and with it went the inner lab.
    @Test(arguments: ["work/inner", "inner", "data/Bottles/inner"])
    func aLabIsNeverMadeInsideAnother(path: String) async throws {
        let place = try LabPlace()
        let inner = try await place.makeLab([]).root.appending(path: path)
        await #expect { try await Lab.make(at: inner, copying: [], from: place.real, stop: StopSignal()) { _ in } } throws: {
            if case LabError.notAllowed = $0 { true } else { false }
        }
        #expect(!FileManager.default.fileExists(atPath: inner.path))
    }

    @Test
    func aFolderWithOtherFilesIsLeftAlone() async throws {
        let place = try LabPlace()
        try place.write("mine", "the lab/notes.txt")
        await #expect(throws: LabError.self) { try await place.makeLab() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.lab.path) == ["notes.txt"])
        // Nor is a file, or a folder in one that isn't there.
        for path in ["the lab/notes.txt", "a/b"] {
            await #expect(throws: LabError.self) {
                try await Lab.make(at: place.folder.appending(path: path), copying: [], from: place.real, stop: StopSignal(), progress: { _ in })
            }
        }
        #expect(!place.exists("a"))
    }

    @Test
    func aLabThatCantBeFinishedIsRemoved() async throws {
        let place = try LabPlace()
        try place.addEngines()
        try place.link("\(LabPlace.components)/dxmt/0.80/away", to: place.real.appending(path: "Bottles").path)
        do {
            _ = try await place.makeLab(["dxmt"])
            Issue.record("An engine with a link into the real data was copied.")
        } catch let problem as CommandMode.Problem {
            #expect(problem.code == "engine.linksToRealData")
            #expect(problem.subject == "dxmt 0.80")
        }
        #expect(!place.exists("the lab"))

        let stopped = StopSignal()
        stopped.stop()
        await #expect(throws: CancellationError.self) { try await place.makeLab(["gptk"], stop: stopped) }
        #expect(!place.exists("the lab"))

        // A file that can't be read. The folder was there before, so it stays.
        try FileManager.default.createDirectory(at: place.lab, withIntermediateDirectories: false)
        let file = place.folder.appending(path: "\(LabPlace.components)/gptk/3.0/bin/wine").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        await #expect(throws: CommandMode.Problem.self) { try await place.makeLab(["gptk"]) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.lab.path) == [])

        // One that was finished before keeps what it has.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
        let lab = try await place.makeLab(["gptk"])
        await #expect(throws: Lab.Incomplete.self) { try await place.makeLab(["dxmt"]) }
        #expect(try lab.record().engines.keys.sorted() == ["gptk"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: lab.data.appending(path: "Components/dxmt").path) == [])
    }

    /// A Mac that slept during one copy lost the four before it (2026-12-25).
    @Test
    func oneEngineThatFailsDoesntCostTheOthers() async throws {
        let place = try LabPlace()
        try place.addEngines()
        try place.link("\(LabPlace.components)/dxmt/0.80/away", to: place.real.appending(path: "Bottles").path)
        try place.write("wine", "\(LabPlace.components)/wine/11.10/bin/wine")
        do {
            _ = try await place.makeLab(["gptk", "dxmt", "wine"])
            Issue.record("An engine with a link into the real data was copied.")
        } catch let incomplete as Lab.Incomplete {
            #expect(incomplete.problems.map(\.subject) == ["dxmt 0.80"])
        }
        #expect(try Lab(existing: place.lab).record().engines.keys.sorted() == ["gptk", "wine"])
        // Nor does one on a drive that isn't connected.
        try place.link("\(LabPlace.components)/sikarugir/10.0", to: "/Volumes/away/10.0")
        await #expect { try await place.makeLab(["sikarugir", "gptk"]) } throws: {
            ($0 as? Lab.Incomplete)?.problems.map(\.code) == ["engines.unreadableFolder"]
        }
        // Once it is put right, the same command adds it.
        try FileManager.default.removeItem(at: place.real.appending(path: "Components/dxmt/0.80/away"))
        #expect(try await place.makeLab(["gptk", "dxmt", "wine"]).record().engines.keys.sorted() == ["dxmt", "gptk", "wine"])
    }

    @Test
    func aTimeLimitCanBeEndless() async throws {
        #expect(!TimeLimit(seconds: .infinity).isOver)
        #expect(TimeLimit(seconds: 0).isOver)
        let short = TimeLimit(seconds: 0.05)
        #expect(!short.isOver)
        try await Task.sleep(for: .milliseconds(80))
        #expect(short.isOver)
    }

    // MARK: Only a lab is a lab

    @Test
    func aMarkerCountsOnlyInItsOwnFolder() async throws {
        let place = try LabPlace()
        #expect(throws: LabError.notALab) { try Lab(existing: place.lab) }
        let lab = try await place.makeLab([])
        let marker = lab.root.appending(path: Lab.markerName)

        // Copied, or linked, next to someone's files.
        try place.write("mine", "copied/notes.txt")
        try FileManager.default.copyItem(at: marker, to: place.folder.appending(path: "copied/\(Lab.markerName)"))
        try place.write("mine", "linked/notes.txt")
        try place.link("linked/\(Lab.markerName)", to: marker.path)
        try place.write("{}", "other/\(Lab.markerName)")
        for name in ["copied", "linked", "other"] {
            #expect(throws: LabError.notALab, "\(name)") { try Lab(existing: place.folder.appending(path: name)) }
        }
        // Moved, it is still the same folder.
        let moved = place.folder.appending(path: "moved")
        try FileManager.default.moveItem(at: lab.root, to: moved)
        _ = try Lab(existing: moved)

        // One without the number can be looked at, but not deleted.
        var record = try Lab(existing: moved).record()
        record.folderNumber = nil
        try CheckFormat.encoder.encode(record).write(to: moved.appending(path: Lab.markerName))
        #expect(throws: LabError.notALab) { try Lab(existing: moved).remove() }
        #expect(place.exists("moved/data"))
    }

    // MARK: Runs

    @Test @MainActor
    func oneRunAtATime() async throws {
        let place = try LabPlace()
        let lab = try await place.makeLab([])
        #expect(lab.isInUse == false)
        let result = try await lab.exclusively {
            #expect(lab.isInUse == true)
            await #expect(throws: LabError.busy) { try await lab.exclusively {} }
            await #expect(throws: LabError.busy) { try await place.makeLab([]) }
            return 5
        }
        #expect(result == 5)
        #expect(lab.isInUse == false)
        try await lab.exclusively {}
        // It could be anyone's.
        let lock = lab.root.appending(path: Lab.lockName)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: lock.path)
        #expect(lab.isInUse == nil)
        await #expect(throws: LabError.busy) { try await lab.exclusively {} }
    }

    @Test
    func everyRunHasAFolderOfItsOwn() async throws {
        let place = try LabPlace()
        let lab = try await place.makeLab([]), id = UUID()
        #expect(try lab.makeRunFolder(id).path == lab.results.appending(path: id.uuidString).path)
        #expect(throws: (any Error).self) { try lab.makeRunFolder(id) }
    }

    // MARK: The commands

    @MainActor
    private func run(_ arguments: String...) async throws -> (code: CommandMode.ExitCode, data: [String: Any], problems: [String]) {
        let answer = await CommandMode().run(arguments)
        return try Self.read(answer.output, answer.exitCode)
    }

    static func read(_ output: String?, _ code: CommandMode.ExitCode) throws -> (code: CommandMode.ExitCode, data: [String: Any], problems: [String]) {
        let json = try #require(try JSONSerialization.jsonObject(with: Data((output ?? "").utf8)) as? [String: Any])
        return (code, json["data"] as? [String: Any] ?? [:], (json["problems"] as? [[String: Any]] ?? []).compactMap { $0["code"] as? String })
    }

    @Test @MainActor
    func showSaysWhatChanged() async throws {
        let place = try LabPlace()
        try place.addEngines()
        let lab = try await place.makeLab()
        _ = try lab.makeRunFolder(UUID())
        try place.write("new", "the lab/data/Components/gptk/9.9/bin/wine")
        try place.write("changed", "the lab/data/Components/gptk/3.0/bin/wine")
        let shown = try await run("lab", "show", "--lab", place.lab.path)
        #expect(shown.code == .fine)
        #expect(shown.data["results"] as? Int == 1)
        #expect(shown.data["runActive"] as? Bool == false)
        let engines = try #require(shown.data["engines"] as? [[String: Any]])
        #expect(engines.map { $0["version"] as? String } == ["0.80", "3.0", "9.9"])
        #expect(engines.map { $0["changed"] as? Bool } == [false, true, nil])
        #expect(engines[1]["filesID"] as? String != engines[1]["originalFilesID"] as? String)

        try FileManager.default.removeItem(at: lab.place(of: "gptk", "3.0"))
        let gone = try #require(try await run("lab", "show", "--lab", place.lab.path).data["engines"] as? [[String: Any]])[1]
        #expect(gone["changed"] as? Bool == true)
        #expect(gone["filesID"] == nil)
        // All that was copied is missing, and named.
        let differences = try #require(gone["differences"] as? [String: [String: Any]])
        let copied = try lab.files(of: "gptk", "3.0").entries.keys.sorted()
        #expect(differences.mapValues { $0["count"] as? Int } == ["changed": 0, "missing": copied.count, "added": 0])
        #expect(!copied.isEmpty && differences["missing"]?["names"] as? [String] == copied)
    }

    @Test @MainActor
    func showNamesTheFilesThatChanged() async throws {
        let place = try LabPlace()
        try place.addEngines()
        // Finder's own file isn't the engine's.
        for name in ["gone.dll", "sub/link", ".DS_Store"] { try place.write("a", "\(LabPlace.components)/dxmt/0.80/\(name)") }
        let lab = try await place.makeLab()
        let engine = lab.place(of: "dxmt", "0.80"), copied = try FileManager.default.subpathsOfDirectory(atPath: engine.path)
        #expect(copied.sorted() == [".DS_Store", "d3d11.dll", "gone.dll", "sub", "sub/link"])
        func dxmt() async throws -> [String: Any] {
            let shown = try await run("lab", "show", "--lab", place.lab.path)
            #expect(shown.code == .fine && shown.problems.isEmpty)
            return try #require((shown.data["engines"] as? [[String: Any]])?.first { $0["component"] as? String == "dxmt" })
        }
        #expect(try await dxmt()["differences"] == nil)

        try place.write("DXMT", "the lab/data/Components/dxmt/0.80/d3d11.dll")
        for name in ["gone.dll", "sub/link", ".DS_Store"] { try FileManager.default.removeItem(at: engine.appending(path: name)) }
        try place.link("the lab/data/Components/dxmt/0.80/sub/link", to: "../d3d11.dll")
        for number in 10..<35 { try place.write("", "the lab/data/Components/dxmt/0.80/new/\(number)") }
        let differences = try #require(try await dxmt()["differences"] as? [String: [String: Any]])
        #expect(differences.mapValues { $0["count"] as? Int } == ["changed": 2, "missing": 1, "added": 25])
        #expect(differences["changed"]?["names"] as? [String] == ["d3d11.dll", "sub/link"])
        #expect(differences["missing"]?["names"] as? [String] == ["gone.dll"])
        #expect(differences["added"]?["names"] as? [String] == (10..<30).map { "new/\($0)" })

        // Damaged, and from before labs had it.
        try place.write("{}", "the lab/records/dxmt/0.80.json")
        #expect(try await dxmt()["differencesUnknown"] as? String == "recordUnreadable")
        try FileManager.default.removeItem(at: lab.root.appending(path: "records"))
        let old = try await dxmt()
        #expect(old["differencesUnknown"] as? String == "noRecord")
        #expect(old["changed"] as? Bool == true && old["differences"] == nil)

        // Copied again, it is as it was, and has a record.
        try FileManager.default.removeItem(at: engine)
        _ = try await place.makeLab(["dxmt"])
        #expect(try await dxmt()["changed"] as? Bool == false)
        #expect(try lab.files(of: "dxmt", "0.80").entries.keys.sorted() == ["d3d11.dll", "gone.dll", "sub/link"])
    }

    @Test @MainActor
    func deletingTakesTheLabAndNothingElse() async throws {
        let place = try LabPlace()
        try place.addEngines()
        let lab = try await place.makeLab()
        try place.write("mine", "mine/notes.txt")
        try place.link("the lab/data/Bottles/linked", to: place.folder.appending(path: "mine").path)
        try place.link("to the lab", to: place.lab.path)
        #expect(try await run("lab", "delete", "--lab", place.folder.appending(path: "to the lab").path).problems == ["lab.notAllowed"])
        #expect(try await run("lab", "delete", "--lab", place.folder.appending(path: "mine").path).problems == ["lab.notALab"])
        try await lab.exclusively { () async throws -> Void in
            for command in ["clean", "delete"] {
                #expect(try await run("lab", command, "--lab", place.lab.path).code == .fableBusy)
            }
        }
        // `work` leads to someone's files.
        try FileManager.default.removeItem(at: lab.work)
        try place.link("the lab/work", to: place.folder.appending(path: "mine").path)
        for command in ["clean", "delete"] {
            #expect(try await run("lab", command, "--lab", place.lab.path).problems == ["lab.damaged"])
        }
        try FileManager.default.removeItem(at: lab.work)

        #expect(try await run("lab", "clean", "--lab", place.lab.path).code == .fine)
        #expect(place.exists("the lab/\(Lab.markerName)"))
        #expect(try await run("lab", "delete", "--lab", place.lab.path).code == .fine)
        #expect(!place.exists("the lab"))
        #expect(place.exists("mine/notes.txt"))
        #expect(place.exists("\(LabPlace.components)/gptk/3.0/bin/wine"))
    }

    @Test @MainActor
    func aStrayFileOrLinkInWorkIsInNobodysWay() async throws {
        let place = try LabPlace()
        let lab = try await place.makeLab([])
        try place.write("mine", "mine/notes.txt")
        try place.write("{}", "the lab/work/repro.json")
        try place.link("the lab/work/link", to: place.folder.appending(path: "mine").path)
        try FileManager.default.createDirectory(at: lab.work.appending(path: "killed"), withIntermediateDirectories: false)
        let cleaned = try await run("lab", "clean", "--lab", place.lab.path)
        #expect(cleaned.code == .fine)
        #expect(cleaned.data["removedRuns"] as? [String] == ["killed"])
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: lab.work.path)) == ["repro.json", "link"])
        #expect(try await run("lab", "delete", "--lab", place.lab.path).code == .fine)
        #expect(!place.exists("the lab"))
        #expect(place.exists("mine/notes.txt"))
    }

    @Test @MainActor
    func cleaningTakesTheResultsThatNeverCame() async throws {
        let place = try LabPlace()
        let lab = try await place.makeLab([])
        let killed = UUID(), finished = UUID(), damaged = UUID()
        for id in [killed, finished, damaged] { _ = try lab.makeRunFolder(id) }
        let results = "the lab/results"
        try place.write("fable: launch", "\(results)/\(killed)/launch.txt")
        try place.write("{}", "\(results)/\(finished)/result.json")
        // Not a result, but someone may still want to see what it was.
        try place.write("half", "\(results)/\(damaged)/result.json")
        // Not a run's.
        try place.write("mine", "\(results)/notes/a.txt")
        try place.write("mine", "mine/notes.txt")
        let link = "\(results)/\(UUID())"
        try place.link(link, to: place.folder.appending(path: "mine").path)

        let cleaned = try await run("lab", "clean", "--lab", place.lab.path)
        #expect(cleaned.code == .fine)
        #expect(cleaned.data["removedResults"] as? [String] == [killed.uuidString])
        #expect(!place.exists("\(results)/\(killed)"))
        for path in ["\(results)/\(finished)", "\(results)/\(damaged)", "\(results)/notes/a.txt", link, "mine/notes.txt"] {
            #expect(place.exists(path), "\(path)")
        }
        // One that is going has no result yet, either.
        _ = try lab.makeRunFolder(killed)
        let meanwhile = try await lab.exclusively { try await run("lab", "clean", "--lab", place.lab.path).code }
        #expect(meanwhile == .fableBusy)
        #expect(place.exists("\(results)/\(killed)"))
    }

    /// `lab create` was killed while it copied. Until the next one for this
    /// engine, only cleaning takes it away.
    @Test @MainActor
    func cleaningTakesTheEnginesThatWereNeverWhole() async throws {
        let place = try LabPlace()
        try place.addEngines()
        _ = try await place.makeLab()
        let components = "the lab/data/Components"
        try place.write("half", "\(components)/gptk/.partial-4.0/bin/wine")
        try place.write("mine", "mine/.partial-1/notes.txt")
        try place.link("\(components)/linked", to: place.folder.appending(path: "mine").path)

        let cleaned = try await run("lab", "clean", "--lab", place.lab.path)
        #expect(cleaned.code == .fine)
        #expect(cleaned.data["removedEngines"] as? [String] == ["gptk 4.0"])
        #expect(!place.exists("\(components)/gptk/.partial-4.0"))
        #expect(place.exists("\(components)/gptk/3.0/bin/wine") && place.exists("mine/.partial-1/notes.txt"))
    }

    @Test @MainActor
    func onlyKnownEnginesThatAreInstalledCanBeChosen() async throws {
        let place = try LabPlace()
        let traversal = try await run("lab", "create", "--lab", place.lab.path, "--engines", "../../Bottles")
        #expect(traversal.problems == ["usage.badValue"])
        #expect(traversal.code == .badUsage)
        #expect(!place.exists("the lab"))
    }
}

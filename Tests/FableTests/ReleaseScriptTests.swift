import Foundation
import Testing
@testable import Fable

/// scripts/release.sh in a repository of its own. GitHub is a bare repository
/// in the same folder and a stand-in for `gh`, so nothing can get out.
/// Three groups, one test at a time in each: a test starts dozens of programs,
/// and all at once they slowed the other tests past their time limits.
@Suite struct ReleaseScriptTests {
    private struct Repository {
        private static let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

        let folder = FileManager.default.temporaryDirectory.appending(path: "FableRelease-\(UUID().uuidString)", directoryHint: .isDirectory)
        var root: URL { folder.appending(path: "work", directoryHint: .isDirectory) }

        /// Ready to be released as 1.5.0: everything has passed.
        init() async throws {
            for path in ["bin", "work/scripts", "work/Resources"] {
                try FileManager.default.createDirectory(at: folder.appending(path: path), withIntermediateDirectories: true)
            }
            for name in ["release.sh", "release-checks.py", "build-info.py"] {
                try FileManager.default.copyItem(at: Self.source.appending(path: "scripts/\(name)"), to: root.appending(path: "scripts/\(name)"))
            }
            try write("../releases.json", Self.releases(["v1.4.5"]))
            try write("../addresses", "0")
            try write(".gitignore", ".build/\n*.app/\n")
            try write("CHANGELOG.md", "# Changelog\n\n## v1.5.0 — 2027-01-31\n\nBetter in every way.\n\n## v1.4.5 — 2026-12-23\n\nOlder news.\n")
            try write("Resources/Info.plist", Self.plist)
            try program("scripts/check-app.sh", "test -f \"$1/Contents/MacOS/Fable\"")
            try write("scripts/check-downloads.py", "import sys\nsys.exit(int(open('../addresses').read()))\n")
            // What was done, one line each. Notes have several.
            try program("../bin/gh", """
                case "$1 $2" in
                    "api repos/malagic99/fable/releases?per_page=100") cat ../releases.json;;
                    "release create") echo "gh $*" >> ../done; cp "$4" "$5" ..; [ ! -e ../gh-fails ];;
                    *) echo "unexpected: gh $*" >&2; exit 9;;
                esac
                """)
            try program("../bin/open", "echo \"open $*\" >> ../done")
            try program("../bin/pkill", ":")
            // Can damage what comes out of a zip.
            try program("../bin/ditto", "/usr/bin/ditto \"$@\" && if [ \"$1\" = -x ] && [ -e ../zip-damaged ]; then echo other > \"$4/Fable.app/Contents/MacOS/Fable\"; fi")
            try program("../bin/swift", "echo 'Swift 6'")
            let output = try await run("""
                set -e
                git init -q --bare ../github.git
                git init -q -b main
                git remote add origin "$PWD/../github.git"
                git add .
                git commit -q -m Everything
                git push -q origin main
                mkdir -p Fable.app/Contents/MacOS Fable.app/Contents/Resources
                cp Resources/Info.plist Fable.app/Contents/Info.plist
                echo program > Fable.app/Contents/MacOS/Fable
                chmod +x Fable.app/Contents/MacOS/Fable
                ln -s MacOS/Fable Fable.app/Contents/link
                python3 scripts/build-info.py app Fable.app
                """)
            try #require(output.exitCode == 0, "\(output.standardError)")
            try await record("unit")
            try await record("package")
        }

        func write(_ path: String, _ text: String) throws {
            try text.write(to: root.appending(path: path), atomically: true, encoding: .utf8)
        }

        private func program(_ path: String, _ text: String) throws {
            try write(path, "#!/bin/sh\n\(text)\n")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appending(path: path).path)
        }

        /// Leaves the result of a check, as scripts/check.py does.
        func record(_ check: String, status: String = "passed", at time: String = "2027-01-31T10:00:00Z",
                    dirty: Bool = false, commit: String = "$(git rev-parse HEAD)", filter: String = "") async throws {
            let output = try await run("""
                set -e
                run=.build/fable-results/\(UUID().uuidString)
                mkdir -p $run
                artifacts=
                if [ \(check) = package ]; then
                    python3 scripts/build-info.py checked Fable.app $run/app.json > /dev/null
                    artifacts='{"name": "app.json", "sha256": "'$(shasum -a 256 $run/app.json | cut -d ' ' -f 1)'"}'
                fi
                cat > $run/result.json <<END
                {"format": "fable.result", "check": "\(check)", "status": "\(status)", "startedAt": "\(time)",
                 "environment": {"commit": "\(commit)", "dirty": \(dirty)}, "artifacts": [$artifacts],
                 "repeatCommand": ["scripts/check.py", "run", "\(check)"\(filter)]}
                END
                """)
            try #require(output.exitCode == 0, "\(output.standardError)")
        }

        func run(_ line: String) async throws -> ProcessResult {
            try await ProcessRunner.run(URL(filePath: "/bin/bash"), arguments: ["-c", line], environment: [
                // No other `gh` is on this path.
                "PATH": "\(folder.path)/bin:/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": folder.path,
                "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "FABLE_PRERELEASE": "0",
                "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.com",
                "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.com",
            ], currentDirectory: root)
        }

        /// What was changed: calls of gh and open, and tags on "GitHub" and here.
        func changes() async throws -> String {
            try await run("cat ../done 2>/dev/null; git ls-remote --tags origin; git tag; ls -d ../fable-release.* 2>/dev/null; true").standardOutput
        }

        /// Neither a dry run nor a real one goes through, both say why, and
        /// nothing was changed.
        func expectRefusal(_ reason: String, _ setting: String = "", sourceLocation: SourceLocation = #_sourceLocation) async throws {
            for mode in ["dry-run", "publish"] {
                let output = try await run("\(setting) scripts/release.sh \(mode) 1.5.0 'Good news'")
                #expect(output.exitCode == 1, "\(mode)", sourceLocation: sourceLocation)
                #expect(output.standardError.contains(reason), "\(mode): \(output.standardError)", sourceLocation: sourceLocation)
                #expect(output.standardError.contains("publish would refuse") == (mode == "dry-run"), sourceLocation: sourceLocation)
                #expect(try await changes() == "", "\(mode)", sourceLocation: sourceLocation)
            }
        }

        func remove() { try? FileManager.default.removeItem(at: folder) }

        /// GitHub's list, newest first. A trailing "-" marks a pre-release and
        /// a "?" a draft.
        static func releases(_ tags: [String]) -> String {
            "[" + tags.map { tag in
                let name = tag.trimmingCharacters(in: CharacterSet(charactersIn: "-?"))
                return #"{"tag_name": "\#(name)", "prerelease": \#(tag.hasSuffix("-")), "draft": \#(tag.hasSuffix("?")), "assets": []}"#
            }.joined(separator: ",") + "]"
        }

        private static let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
            <key>CFBundleShortVersionString</key><string>1.5.0</string><key>CFBundleVersion</key><string>80</string>
            </dict></plist>
            """
    }

    @Suite(.serialized) struct Publishing {
        @Test
        func aDryRunSaysWhatItWouldDoAndDoesNothing() async throws {
            let repository = try await Repository()
            defer { repository.remove() }
            let stable = try await repository.run("scripts/release.sh dry-run 1.5.0 'Good news'")
            #expect(stable.exitCode == 0, "\(stable.standardError)")
            for line in ["push the tag v1.5.0", "create the stable release “Fable v1.5.0 — Good news”", "as the latest one", "Better in every way.",
                         "SHA-256 of `Fable-1.5.0.zip`", "nothing was changed"] {
                #expect(stable.standardOutput.contains(line), "\(line)")
            }
            #expect(!stable.standardOutput.contains("Older news"))
            let beta = try await repository.run("FABLE_PRERELEASE=1 scripts/release.sh dry-run 1.5.0 'Good news'")
            #expect(beta.exitCode == 0, "\(beta.standardError)")
            #expect(beta.standardOutput.contains("create the pre-release release") && !beta.standardOutput.contains("as the latest one"))
            #expect(try await repository.changes() == "")
        }

        @Test
        func publishingUploadsTheCheckedApp() async throws {
            let repository = try await Repository()
            defer { repository.remove() }
            // The tag goes again when GitHub doesn't take the release.
            try repository.write("../gh-fails", "")
            #expect(try await repository.run("scripts/release.sh publish 1.5.0 'Good news'").exitCode == 1)
            #expect(try await repository.run("rm ../gh-fails ../done; git ls-remote --tags origin; git tag").standardOutput == "")

            let output = try await repository.run("FABLE_PRERELEASE=1 scripts/release.sh publish 1.5.0 'Good news'")
            #expect(output.exitCode == 0, "\(output.standardError)")
            let changes = try await repository.changes()
            #expect(changes.contains("gh release create v1.5.0 "))
            #expect(changes.contains("--prerelease --latest=false --title Fable v1.5.0 — Good news --notes"))
            #expect(changes.contains("refs/tags/v1.5.0"))
            #expect(changes.contains("open Fable.app"))
            #expect(try await repository.run("ls .. | grep fable-release").standardOutput == "")
            // The uploaded zip has the app in it, and the record its checksum.
            let same = try await repository.run("""
                set -e
                ditto -x -k ../Fable-1.5.0.zip ../out
                diff -r Fable.app ../out/Fable.app
                grep -q "$(shasum -a 256 ../Fable-1.5.0.zip | cut -d ' ' -f 1)" ../Fable-1.5.0.provenance.json
                grep -q "$(git rev-parse HEAD)" ../Fable-1.5.0.provenance.json
                """)
            #expect(same.exitCode == 0, "\(same.standardOutput)\(same.standardError)")
        }

        @Test
        func bothChecksHaveToHavePassedOnThisCommit() async throws {
            let repository = try await Repository()
            defer { repository.remove() }
            // The last run counts, not the best one.
            try await repository.record("unit", status: "failed", at: "2027-01-31T11:00:00Z")
            try await repository.expectRefusal("the last run of “unit” on this commit is failed")
            // None of these is a full run on this commit.
            _ = try await repository.run("rm -r .build/fable-results")
            try await repository.record("package")
            try await repository.record("unit", dirty: true)
            try await repository.record("unit", commit: "0123456789abcdef")
            try await repository.record("unit", filter: #", "--filter", "Small""#)
            try await repository.expectRefusal("“unit” hasn't run on exactly this commit")
            // Nor was it one of the commit before.
            try await repository.record("unit")
            _ = try await repository.run("git commit -q --allow-empty -m More && git push -q origin main")
            try await repository.expectRefusal("“package” hasn't run on exactly this commit")
        }
    }

    @Suite(.serialized) struct TheAppAndItsDownloads {
        @Test
        func onlyTheCheckedAppIsUploaded() async throws {
            let repository = try await Repository()
            defer { repository.remove() }
            // Built again, or changed, after the check.
            _ = try await repository.run("echo other > Fable.app/Contents/MacOS/Fable")
            try await repository.expectRefusal("Fable.app isn't the app that was checked")
            _ = try await repository.run("echo program > Fable.app/Contents/MacOS/Fable; chmod -x Fable.app/Contents/MacOS/Fable")
            try await repository.expectRefusal("Fable.app isn't the app that was checked")
            _ = try await repository.run("rm -r Fable.app")
            try await repository.expectRefusal("Fable.app isn't the app that was checked")
        }

        /// What people get is what comes out of the zip.
        @Test
        func aZipWithAnotherAppInItIsRefused() async throws {
            let repository = try await Repository()
            defer { repository.remove() }
            try repository.write("../zip-damaged", "")
            try await repository.expectRefusal("the app that comes out of the zip isn't the one that was checked")
        }

        @Test
        func theCheckedAppHasToBeThisVersionAndCommit() async throws {
            let repository = try await Repository()
            defer { repository.remove() }
            let info = "Fable.app/Contents/Resources/build-info.json"
            _ = try await repository.run("cp \(info) ../info; sed -i '' 's/\"version\": \"1.5.0\"/\"version\": \"1.4.9\"/' \(info)")
            try await repository.record("package", at: "2027-01-31T12:00:00Z")
            try await repository.expectRefusal("the checked app is version 1.4.9, not 1.5.0")
            _ = try await repository.run("sed 's/\"commit\": \"[0-9a-f]*\"/\"commit\": \"0123\"/' ../info > \(info)")
            try await repository.record("package", at: "2027-01-31T13:00:00Z")
            try await repository.expectRefusal("wasn't built from exactly this commit")
            // The record itself.
            _ = try await repository.run("for each in .build/fable-results/*/app.json; do echo ' ' >> $each; done")
            try await repository.expectRefusal("the record of the checked app was changed")
        }

        @Test(arguments: [1, 4])
        func aMissingDownloadStopsARelease(exitCode: Int) async throws {
            let repository = try await Repository()
            defer { repository.remove() }
            try repository.write("../addresses", "\(exitCode)")
            try await repository.expectRefusal("not every file Fable downloads is known to be there")
        }
    }

    @Suite(.serialized) struct GitHub {
        @Test
        func theUsualMistakesAreAllNamedAtOnce() async throws {
            let repository = try await Repository()
            defer { repository.remove() }
            _ = try await repository.run("""
                git tag v1.5.0 && git push -q origin v1.5.0 && git tag -d v1.5.0
                printf '## Unreleased\\n\\nMore.\\n' >> CHANGELOG.md
                """)
            let output = try await repository.run("scripts/release.sh dry-run 1.5.0 'Good news'")
            #expect(output.exitCode == 1)
            for reason in ["dirty tree", "'## Unreleased' section", "tag v1.5.0 already exists on GitHub"] {
                #expect(output.standardError.contains(reason), "\(reason)")
            }
            // Without GitHub nothing is known, which isn't the same as fine.
            let offline = try await repository.run("git checkout -q . && mv ../github.git ../away && scripts/release.sh dry-run 1.5.0 'Good news'")
            #expect(offline.exitCode == 1)
            #expect(offline.standardError.contains("GitHub doesn't say whether tag v1.5.0 exists"))
        }

        @Test
        func tooManyPreReleasesStopTheNextOne() async throws {
            let repository = try await Repository()
            defer { repository.remove() }
            func betas(_ count: Int) -> [String] { (0..<count).map { "review-v0.\($0)-" } }
            try repository.write("../releases.json", Repository.releases(betas(9) + ["v1.4.5"]))
            try await repository.expectRefusal("Publish a stable release first", "FABLE_PRERELEASE=1")
            // A stable one is what helps.
            #expect(try await repository.run("scripts/release.sh dry-run 1.5.0 'Good news'").exitCode == 0)
            // The tenth place is the last one old copies see. They don't see drafts.
            try repository.write("../releases.json", Repository.releases(["v1.6.0?"] + betas(8) + ["v1.4.5"]))
            let last = try await repository.run("FABLE_PRERELEASE=1 scripts/release.sh dry-run 1.5.0 'Good news'")
            #expect(last.exitCode == 0, "\(last.standardError)")
            #expect(last.standardOutput.contains("still find v1.4.5; 0 more releases may follow"))
        }

        @Test
        func anOldCopyHasToFindTheNewestStableRelease() async throws {
            let repository = try await Repository()
            defer { repository.remove() }
            // It takes the first full release, whatever that is.
            try repository.write("../releases.json", Repository.releases(["dxmt-0.90-fable.1", "v1.4.5"]))
            try await repository.expectRefusal("would find dxmt-0.90-fable.1 instead of the newest stable release v1.4.5", "FABLE_PRERELEASE=1")
            try repository.write("../releases.json", Repository.releases(["v1.10.0"]))
            try await repository.expectRefusal("would find v1.5.0 instead of the newest stable release v1.10.0")
            for unreadable in ["", "{\"message\": \"Not Found\"}", "[{}]"] {
                try repository.write("../releases.json", unreadable)
                try await repository.expectRefusal("GitHub's list of releases can't be read")
            }
        }
    }
}

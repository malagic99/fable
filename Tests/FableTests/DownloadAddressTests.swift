import Foundation
import Testing
@testable import Fable

/// scripts/check-downloads.py against a server on this Mac. Nothing here uses
/// the internet.
@Suite struct DownloadAddressTests {
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private struct Address: Decodable { let url: String; let usedBy: [String]; let sha256: String?; let isFile: Bool }
    private struct Result: Decodable { let url, status: String; let code: String?; let bytes: Int?; let compared: [String] }

    /// Whoever adds a download needs to do nothing for it to be checked.
    @Test
    func everyDownloadInTheCodeIsChecked() async throws {
        let output = try await ProcessRunner.run(Self.root.appending(path: "scripts/check-downloads.py"), arguments: ["--list"])
        let listed = try JSONDecoder().decode([Address].self, from: Data(output.standardOutput.utf8))
        let checksums = Dictionary(uniqueKeysWithValues: listed.map { ($0.url, $0.sha256) })
        for (id, component) in try VersionCatalog.loadBundled().components {
            #expect(checksums[component.url.absoluteString] == component.sha256, "\(id)")
        }
        for url in DependencyCatalog.all.map(\.url) + [SteamCmd.tarballURL] {
            #expect(checksums.keys.contains(url.absoluteString), "\(url)")
        }
        for script in ["scripts/dxmt/pin.env", "scripts/steam-bridge/build.sh"] {
            #expect(listed.contains { $0.usedBy == [script] && $0.isFile && $0.sha256?.count == 64 }, "\(script)")
        }
        // The addresses of web pages and of Steam's API are no downloads.
        #expect(!listed.contains { $0.url.contains("api.steampowered.com") || $0.url.contains("apikey") })
    }

    /// Starts a server, and runs the script's own `main` with these paths on
    /// it as the addresses. `routes` is Python: what each path answers.
    private func check(_ paths: [String], expecting exitCode: Int32) async throws -> (results: [String: Result], log: [String], errors: String) {
        let driver = #"""
            import http.server, importlib.util, json, os, sys, threading
            sys.dont_write_bytecode = True
            os.environ.update(no_proxy="*", GH_TOKEN="secret-token")
            spec = importlib.util.spec_from_file_location("downloads", sys.argv[1])
            downloads = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(downloads)
            SHA, log, tries = "ab" * 32, [], {}

            def asset(name, size, digest):
                return {"name": name, "size": size, "digest": digest}
            RECORDS = {"/repos/o/r/releases/tags/v1": {"tag_name": "v1", "assets": [
                asset("good.zip", 1000, "sha256:" + SHA), asset("replaced.zip", 1000, "sha256:" + "cd" * 32),
                asset("resized.zip", 999, None), asset("old.zip", 1000, None)]}}

            class Handler(http.server.BaseHTTPRequestHandler):
                def answer(self):
                    path, method = self.path, self.command
                    log.append(f"{method} {path}" + (" with token" if self.headers.get("Authorization") else ""))
                    tries[path] = tries.get(path, 0) + 1
                    headers, status, body = {"Content-Type": "application/octet-stream", "Content-Length": "1000"}, 200, b""
                    if path in RECORDS:
                        body = json.dumps(RECORDS[path]).encode()
                        headers["Content-Length"] = str(len(body))
                    elif path.startswith("/repos/"):
                        status, headers = 403, {"Content-Length": "0"}
                    elif path == "/gone.zip" or path.endswith("/renamed.zip"):
                        status, headers = 404, {"Content-Length": "0"}
                    elif path == "/moved.zip":
                        status, headers = 302, {"Location": "/good.zip", "Content-Length": "0"}
                    elif path == "/moved-for-good.zip":
                        status, headers = 308, {"Location": "/good.zip", "Content-Length": "0"}
                    elif path == "/circle.zip":
                        status, headers = 302, {"Location": "/circle.zip", "Content-Length": "0"}
                    elif path == "/page.zip":
                        headers["Content-Type"] = "text/html; charset=utf-8"
                    elif path == "/no-head.zip":
                        if method == "HEAD":
                            status, headers = 405, {"Content-Length": "0"}
                        else:
                            status, headers["Content-Range"], headers["Content-Length"], body = 206, "bytes 0-0/1000", "1", b"x"
                    elif path == "/empty.zip":
                        headers["Content-Length"] = "0"
                    elif path == "/busy.zip" or (path == "/recovers.zip" and tries[path] < 3):
                        status, headers = 503, {"Content-Length": "0"}
                    self.send_response(status)
                    for name, value in headers.items():
                        self.send_header(name, value)
                    self.end_headers()
                    self.wfile.write(body)
                do_GET = do_HEAD = answer
                def log_message(self, *_): pass

            server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            threading.Thread(target=server.serve_forever, daemon=True).start()
            here = f"http://127.0.0.1:{server.server_address[1]}"
            downloads.GITHUB = downloads.API = here
            downloads.PAUSES = (0.01, 0.01)
            closed = "http://127.0.0.1:1"
            def entry(path):
                size = 1000 if path == "/good.zip" else 5 if path == "/other-size.zip" else None
                return {"url": (closed if path == "/unreachable.zip" else here) + path, "usedBy": ["test"], "sha256": SHA, "size": size,
                        "isFile": path != "/page"}
            downloads.addresses = lambda _: [entry(path) for path in sys.argv[2:]]
            code = downloads.main([])
            print("LOG" + json.dumps(log).replace(here, ""))
            sys.exit(code)
            """#
        let output = try await ProcessRunner.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-c", driver, Self.root.appending(path: "scripts/check-downloads.py").path] + paths)
        #expect(output.exitCode == exitCode, "\(output.standardError)")
        let parts = output.standardOutput.components(separatedBy: "\nLOG")
        let results = try JSONDecoder().decode([Result].self, from: Data(parts[0].utf8))
        let log = try JSONDecoder().decode([String].self, from: Data(try #require(parts.last).utf8))
        #expect(!(output.standardOutput + output.standardError).contains("secret-token"))
        return (Dictionary(uniqueKeysWithValues: results.map { (URL(string: $0.url)!.path(), $0) }), log, output.standardError)
    }

    @Test
    func addressesThatAnswerAreFineAndNothingIsDownloaded() async throws {
        let paths = ["/good.zip", "/moved.zip", "/moved-for-good.zip", "/no-head.zip", "/recovers.zip", "/page"]
        let (results, log, _) = try await check(paths, expecting: 0)
        #expect(results.count == paths.count)
        #expect(results.values.allSatisfy { $0.status == "passed" })
        #expect(results["/good.zip"]?.compared == ["size"])
        #expect(results["/no-head.zip"]?.bytes == 1000)
        // Also after a redirect, where Python would ask for the whole file.
        #expect(Set(log.filter { $0.hasPrefix("GET") }) == ["GET /no-head.zip", "GET /recovers.zip"])
        #expect(!log.contains { $0.hasSuffix("with token") })
    }

    @Test
    func anAddressThatIsGoneOrHasSomethingElseFails() async throws {
        let codes = ["/gone.zip": "download.gone", "/page.zip": "download.changed", "/empty.zip": "download.changed",
                     "/other-size.zip": "download.changed"]
        let (results, _, errors) = try await check(["/good.zip"] + codes.keys.sorted(), expecting: 1)
        #expect(results["/good.zip"]?.status == "passed")
        for (path, code) in codes {
            #expect(results[path]?.status == "failed", "\(path)")
            #expect(results[path]?.code == code, "\(path)")
        }
        #expect(errors.contains("1 of 5 addresses are fine"))
    }

    @Test
    func noAnswerIsNoVerdict() async throws {
        let (results, log, _) = try await check(["/good.zip", "/busy.zip", "/unreachable.zip", "/circle.zip"], expecting: 4)
        for path in ["/busy.zip", "/unreachable.zip", "/circle.zip"] {
            #expect(results[path]?.status == "inconclusive", "\(path)")
            #expect(results[path]?.code == "download.noAnswer", "\(path)")
        }
        #expect(log.filter { $0 == "HEAD /busy.zip" }.count == 3)
        // One that is gone counts more.
        _ = try await check(["/busy.zip", "/gone.zip"], expecting: 1)
    }

    /// The address can stay while the file behind it changes.
    @Test
    func aReplacedFileOfAReleaseFails() async throws {
        let folder = "/o/r/releases/download/v1"
        let (results, log, _) = try await check(
            ["good", "replaced", "resized", "old", "renamed", "unlisted"].map { "\(folder)/\($0).zip" }, expecting: 1)
        #expect(results["\(folder)/good.zip"]?.compared == ["checksum", "size"])
        #expect(results["\(folder)/old.zip"]?.compared == ["size"])
        #expect(results["\(folder)/unlisted.zip"]?.compared == [])
        #expect(["good", "old", "unlisted"].allSatisfy { results["\(folder)/\($0).zip"]?.status == "passed" })
        #expect(["replaced", "resized"].allSatisfy { results["\(folder)/\($0).zip"]?.code == "download.changed" })
        #expect(results["\(folder)/renamed.zip"]?.code == "download.gone")
        // Asked once for each release, and only there with the token.
        #expect(log.filter { $0.contains("token") } == ["GET /repos/o/r/releases/tags/v1 with token"])

        // Without the record, the address alone counts.
        let (alone, _, errors) = try await check(["/o/r/releases/download/v2/good.zip"], expecting: 0)
        #expect(alone.values.first?.compared == [])
        #expect(errors.contains("checksums there aren't compared"))
    }

    @Test
    func aRedirectNeverLeavesHTTPSAndKeepsTheTokenAtHome() async throws {
        let output = try await ProcessRunner.run(URL(filePath: "/usr/bin/python3"), arguments: ["-c", """
            import importlib.util, sys, urllib.request
            sys.dont_write_bytecode = True
            spec = importlib.util.spec_from_file_location("downloads", sys.argv[1])
            downloads = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(downloads)
            asked = urllib.request.Request("https://a.example/f", method="HEAD", headers={"Authorization": "x", "Range": "y"})
            for url in ("https://a.example/g", "https://b.example/g", "http://a.example/g"):
                try:
                    new = downloads.Redirects().redirect_request(asked, None, 302, "", {}, url)
                    print(new.get_method(), sorted(new.headers))
                except downloads.Refused as refused:
                    print(refused)
            """, Self.root.appending(path: "scripts/check-downloads.py").path])
        #expect(output.standardOutput == """
            HEAD ['Authorization', 'Range']
            HEAD ['Range']
            leads to an address without https

            """, "\(output.standardError)")
    }

    /// The check of the list turns each address into a step.
    @Test
    func theCheckSaysWhichAddressIsGone() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "FableAddresses-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["scripts", "checks"] {
            try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
        }
        for file in ["scripts/check.py", "scripts/build-info.py", "checks/checks.json"] {
            try FileManager.default.copyItem(at: Self.root.appending(path: file), to: folder.appending(path: file))
        }
        func run(_ standIn: String) async throws -> CheckResult {
            try standIn.write(to: folder.appending(path: "scripts/check-downloads.py"), atomically: true, encoding: .utf8)
            _ = try await ProcessRunner.run(folder.appending(path: "scripts/check.py"), arguments: ["run", "download-addresses"], currentDirectory: folder)
            let results = folder.appending(path: ".build/fable-results")
            let id = try #require(try FileManager.default.contentsOfDirectory(atPath: results.path).first)
            defer { try? FileManager.default.removeItem(at: results) }
            return try CheckFormat.decoder.decode(CheckResult.self, from: Data(contentsOf: results.appending(path: "\(id)/result.json")))
        }
        let gone = try await run("""
            import sys
            print('[{"url": "https://a/b.zip", "status": "passed"}, {"url": "https://a/c.zip", "status": "failed", "code": "download.gone", "detail": "gone (HTTP 404)"}]')
            sys.exit(1)
            """)
        #expect(gone.status == .failed)
        #expect(gone.steps == [
            .init(id: "https://a/b.zip", status: .passed),
            .init(id: "https://a/c.zip", status: .failed, code: StepCode.downloadGone.rawValue, detail: "gone (HTTP 404)"),
        ])
        #expect(try await run("raise SystemExit(4)").status == .inconclusive)
    }
}

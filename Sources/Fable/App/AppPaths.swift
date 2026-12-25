import Foundation

/// Filesystem locations used by Fable, all under
/// ~/Library/Application Support/Fable/.
///
/// Not *everything* Fable persists lives here: the first-run completion marker
/// deliberately does (see OnboardingState), but the settings backing it sit in
/// UserDefaults, which survives deleting this directory. That difference is
/// why a wiped Mac once read back as "already onboarded".
enum AppPaths {
    /// The folder this process works in, chosen once: the usual one, a lab's
    /// data folder, or a spare one for the tests.
    static let applicationSupport = chosenFolder(
        arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment,
        processName: ProcessInfo.processInfo.processName, usual: usualApplicationSupport,
        temporary: FileManager.default.temporaryDirectory
            .appending(path: "FableTests-\(UUID().uuidString)", directoryHint: .isDirectory))

    /// The app's folder. In the home folder macOS names, which
    /// CFFIXED_USER_HOME can replace with a spare one.
    static var usualApplicationSupport: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Fable", directoryHint: .isDirectory)
    }

    /// The account's own home folder, whatever the environment says.
    static let accountHome: URL = {
        guard let account = getpwuid(getuid()), let path = String(validatingCString: account.pointee.pw_dir) else {
            fatalError("This account has no home folder.")
        }
        return URL(filePath: path, directoryHint: .isDirectory)
    }()

    /// Where the account's real bottles are, whatever the environment says.
    static var realApplicationSupport: URL {
        accountHome.appending(path: "Library/Application Support/Fable", directoryHint: .isDirectory)
    }

    /// A lab's folder only for `--cli` with `--lab`. The tests never get the
    /// usual one unless CFFIXED_USER_HOME made it a spare one. They are known
    /// by the exact names of the programs that run them: an app that is merely
    /// called something else must still find its bottles.
    static func chosenFolder(
        arguments: [String], environment: [String: String], processName: String, usual: URL, temporary: URL
    ) -> URL {
        func data(inLab path: String) -> URL {
            URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
                .appending(path: "data", directoryHint: .isDirectory)
        }
        if arguments.dropFirst().first == "--cli" {
            guard let option = arguments.firstIndex(of: "--lab"), option + 1 < arguments.count else { return usual }
            return data(inLab: arguments[option + 1])
        }
        guard testRunners.contains(processName) else { return usual }
        if let lab = environment["FABLE_LAB_DIR"], !lab.isEmpty { return data(inLab: lab) }
        return environment["CFFIXED_USER_HOME", default: ""].isEmpty ? temporary : usual
    }

    /// The programs that run the tests.
    static let testRunners = ["swiftpm-testing-helper", "xctest"]

    /// Wine prefixes ("bottles"), one subdirectory per bottle.
    static var bottles: URL {
        applicationSupport.appending(path: "Bottles", directoryHint: .isDirectory)
    }

    /// Downloaded runtime components (Wine, DXMT), one subdirectory per component.
    static var components: URL {
        applicationSupport.appending(path: "Components", directoryHint: .isDirectory)
    }

    /// In-progress downloads before checksum verification and extraction.
    static var downloads: URL {
        applicationSupport.appending(path: "Downloads", directoryHint: .isDirectory)
    }

    /// Per-launch Wine output logs (the debugging fallback when a game
    /// won't start).
    static var logs: URL {
        applicationSupport.appending(path: "Logs", directoryHint: .isDirectory)
    }

    /// Cached external compatibility data (anti-cheat DB, ProtonDB) that the
    /// quirk system fetches and reuses offline.
    static var quirkCache: URL {
        applicationSupport.appending(path: "QuirkCache", directoryHint: .isDirectory)
    }

    /// User-imported shareable game recipes (`.fablerecipe` files).
    static var recipes: URL {
        applicationSupport.appending(path: "Recipes", directoryHint: .isDirectory)
    }

    /// Durable snapshot of D3DMetal shader caches, so they survive macOS
    /// purging the volatile darwin cache dir (and can be offloaded externally).
    static var shaderCache: URL {
        applicationSupport.appending(path: "ShaderCache", directoryHint: .isDirectory)
    }

    /// Downloaded cover art, one image per title (fetched at most once).
    static var artwork: URL {
        applicationSupport.appending(path: "Artwork", directoryHint: .isDirectory)
    }

    /// User themes (`.fableskin` files) and their background images.
    static var themes: URL {
        applicationSupport.appending(path: "Themes", directoryHint: .isDirectory)
    }

    /// The owned-games list fetched from Steam (opt-in), readable by this
    /// user only. The API key is never here — it lives in the Keychain.
    static var steamOwned: URL {
        applicationSupport.appending(path: "SteamOwned", directoryHint: .isDirectory)
    }

    static func ensureDirectoriesExist() throws {
        for url in [applicationSupport, bottles, components, downloads, logs] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}

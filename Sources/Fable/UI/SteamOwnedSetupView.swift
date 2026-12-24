import SwiftUI

/// The one place the owned-games feature is set up: what it does, what it
/// sends where, then account → key → fetch. Opened from Settings → Library
/// and from the wall's filter column.
struct SteamOwnedSetupView: View {
    @EnvironmentObject private var settingsManager: SettingsManager
    @EnvironmentObject private var bottleManager: BottleManager
    @EnvironmentObject private var ownedStore: SteamOwnedStore
    @Environment(\.dismiss) private var dismiss

    @State private var accounts: [SteamAccount] = []
    /// What's typed in "Other account" — a SteamID64 or a /profiles/ link.
    @State private var manualID = ""
    @State private var useManualID = false
    /// The key while it's being typed. Cleared the moment it's saved.
    @State private var keyDraft = ""
    @State private var keyError: String?
    @State private var isConfirmingForget = false

    static let apiKeyPage = URL(string: "https://steamcommunity.com/dev/apikey")!

    private var chosenSteamID: String? {
        if useManualID { return SteamOwnedGames.steamID(fromInput: manualID) }
        let id = settingsManager.settings.steamOwnedSteamID
        return SteamOwnedGames.isValidSteamID(id) ? id : nil
    }

    private var canFetch: Bool { chosenSteamID != nil && ownedStore.hasKey && !ownedStore.isFetching }

    /// Every account a fetch covers: each one signed in on this Mac, plus the
    /// one chosen here (typed in by hand, say).
    private var fetchIDs: [String] {
        SteamOwnedGames.accountIDs(detected: accounts, saved: chosenSteamID ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    disclosure
                    accountStep
                    keyStep
                    fetchStep
                }
                .padding(20)
            }
            Divider()
            SheetActionBar {
                Button("Forget Key and List…", role: .destructive) { isConfirmingForget = true }
                    .disabled(!ownedStore.hasKey && ownedStore.lastFetched == nil)
            } trailing: {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 560, height: 640)
        .onAppear(perform: loadAccounts)
        .confirmationDialog("Forget your Steam key and owned-games list?", isPresented: $isConfirmingForget) {
            Button("Forget", role: .destructive) {
                do {
                    try ownedStore.forgetEverything()
                    keyError = nil
                } catch {
                    // The list and SteamID are gone; only the Keychain item
                    // couldn't be removed. Say so instead of claiming success.
                    keyError = error.localizedDescription
                }
                settingsManager.settings.steamOwnedEnabled = false
                settingsManager.settings.steamOwnedSteamID = ""
                if settingsManager.settings.libraryFilter.availability == .owned {
                    settingsManager.settings.libraryFilter.availability = .all
                }
            }
        } message: {
            Text("The key is deleted from your Keychain and the saved list from this Mac. To also stop the key working, revoke it on Steam’s API key page.")
        }
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Games You Own on Steam", systemImage: "icloud.and.arrow.down")
                .font(.title3.weight(.semibold))
            Text("See your whole Steam library on the wall. Installed games stay as they are; the rest appear as dimmed tiles marked “Owned” that you can install through a Steam bottle.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var disclosure: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Before you start", systemImage: "hand.raised")
                .font(.callout.weight(.semibold))
            bullet("lock.shield", "Your key stays on this Mac, in the macOS Keychain. It is never written to Fable’s settings, logs, feedback reports, backups or shared bottles, and it isn’t synced to iCloud.")
            bullet("arrow.up.right.circle", "Fable contacts Steam when you press Fetch, and when a Steam account it hasn’t listed yet, or a different active account, signs in on this Mac. It sends your key and each SteamID to Valve (api.steampowered.com) and nowhere else. Nothing goes to Fable’s developers.")
            bullet("key", "A Web API key works like a password for Steam’s Web API. Don’t share it. You can revoke it at any time on Steam’s API key page.")
            bullet("eye", "Steam only lists games when your profile’s “Game details” are visible. If the list comes back empty, check your Steam privacy settings.")
            bullet("info.circle", "Getting a key requires Steam Guard Mobile Authenticator on your account. Fable isn’t affiliated with Valve. After a Fable update, macOS may ask whether Fable can use the key in your Keychain; choose Always Allow.")
        }
        .padding(12)
        .background(FableTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: FableTheme.innerRadius))
    }

    private var accountStep: some View {
        step(1, "Choose your Steam account") {
            if !accounts.isEmpty {
                Picker("Account", selection: Binding(
                    get: { useManualID ? "other" : settingsManager.settings.steamOwnedSteamID },
                    set: { value in
                        if value == "other" {
                            useManualID = true
                        } else {
                            useManualID = false
                            settingsManager.settings.steamOwnedSteamID = value
                        }
                    }
                )) {
                    ForEach(accounts) { account in
                        Text(account.personaName ?? account.steamID).tag(account.steamID)
                    }
                    Text("Another account…").tag("other")
                }
                .labelsHidden()
                Text("Found on this Mac in Steam’s own sign-in lists. Fable fetches the games of every account here and shows them together; you can show one account at a time in the wall’s filters. Only account numbers are saved.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if accounts.isEmpty || useManualID {
                TextField("SteamID64 or steamcommunity.com/profiles/… link", text: $manualID)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitManualID)
                    .onChange(of: manualID) { commitManualID() }
                if !manualID.isEmpty && SteamOwnedGames.steamID(fromInput: manualID) == nil {
                    Text("That isn’t a SteamID64 (17 digits starting 7656119). Custom /id/ profile names can’t be used; open your profile in Steam and copy the link from the address bar.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    private var keyStep: some View {
        step(2, "Add your Steam Web API key") {
            if ownedStore.hasKey {
                HStack {
                    Label("Key saved in your Keychain", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Spacer()
                    Button("Remove Key") { try? ownedStore.removeKey() }
                        .controlSize(.small)
                }
            } else {
                Text("On Steam’s API key page, sign in, enter any domain name (for example “localhost”), accept Valve’s terms and copy the 32-character key.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Open Steam’s API Key Page", systemImage: "safari") {
                        NSWorkspace.shared.open(Self.apiKeyPage)
                    }
                    .controlSize(.small)
                    Spacer()
                }
                HStack {
                    SecureField("Paste your key", text: $keyDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveKey)
                    Button("Save to Keychain") { saveKey() }
                        .disabled(keyDraft.isEmpty)
                }
                if let keyError {
                    Text(keyError).font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    private var fetchStep: some View {
        step(3, "Fetch your games") {
            HStack(spacing: 10) {
                Button {
                    guard let id = chosenSteamID else { return }
                    settingsManager.settings.steamOwnedSteamID = id
                    let ids = fetchIDs
                    Task {
                        await ownedStore.refresh(steamIDs: ids)
                        if case .idle = ownedStore.phase { settingsManager.settings.steamOwnedEnabled = true }
                    }
                } label: {
                    if ownedStore.lastFetched == nil {
                        Label("Fetch My Games", systemImage: "arrow.down.circle")
                    } else {
                        Label("Fetch Again", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canFetch)
                if ownedStore.isFetching { ProgressView().controlSize(.small) }
                Spacer()
            }
            if case .failed(let message) = ownedStore.phase {
                Text(message).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let fetched = ownedStore.lastFetched, chosenSteamID != nil {
                let listed = fetchIDs.filter { ownedStore.fetchedAt(for: $0) != nil }
                Text(listed.count > 1
                    ? L10n.string("steam_owned.fetched_summary_accounts",
                                  String(ownedStore.titles(for: listed).count), String(listed.count),
                                  fetched.formatted(.relative(presentation: .named)))
                    : L10n.string("steam_owned.fetched_summary",
                                  String(ownedStore.games(for: listed.first ?? "").count),
                                  fetched.formatted(.relative(presentation: .named))))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Show Owned Games on the Wall", isOn: $settingsManager.settings.steamOwnedEnabled)
                .disabled(ownedStore.lastFetched == nil)
        }
    }

    // MARK: Pieces

    private func step<Content: View>(_ number: Int, _ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "\(number).circle.fill").foregroundStyle(Color.accentColor)
                Text(title).font(.callout.weight(.semibold))
            }
            content()
        }
    }

    private func bullet(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 16)
            Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func loadAccounts() {
        accounts = SteamOwnedGames.accounts(loginUsersFiles: bottleManager.knownSteamRoots().map {
            $0.appending(path: "config/loginusers.vdf")
        })
        let saved = settingsManager.settings.steamOwnedSteamID
        if accounts.contains(where: { $0.steamID == saved }) {
            useManualID = false
        } else if SteamOwnedGames.isValidSteamID(saved) {
            useManualID = true
            manualID = saved
        } else if let first = accounts.first {
            settingsManager.settings.steamOwnedSteamID = first.steamID
        }
    }

    private func commitManualID() {
        if let id = SteamOwnedGames.steamID(fromInput: manualID) {
            settingsManager.settings.steamOwnedSteamID = id
        }
    }

    private func saveKey() {
        do {
            try ownedStore.saveKey(keyDraft)
            keyError = nil
        } catch {
            keyError = error.localizedDescription
        }
        // Whatever happened, the typed key doesn't linger in the view.
        keyDraft = ""
    }
}

extension BottleManager {
    /// Every Steam install on this Mac Fable can read: each bottle's Steam,
    /// then the native Mac client.
    func knownSteamRoots() -> [URL] {
        bottles.compactMap { steamRoot(for: $0) } + [SteamAppManifest.nativeSteamRoot()].compactMap { $0 }
    }

    /// The games a bottle's Steam has installed in another of its libraries,
    /// where Fable can't start them. Reads local files off the main actor.
    func steamGamesInOtherLibraries() async -> Set<Int> {
        let steams = bottles.compactMap { bottle in
            steamRoot(for: bottle).map { (root: $0, driveC: driveCDirectory(for: bottle)) }
        }
        return await Task.detached(priority: .utility) {
            steams.reduce(into: Set<Int>()) {
                $0.formUnion(SteamLibrarySync.installedInOtherLibraries(steamRoot: $1.root, driveC: $1.driveC))
            }
        }.value
    }

    /// The ready bottles with Steam installed, those that have signed in
    /// `steamID` first.
    func steamBottles(preferring steamID: String) -> [Bottle] {
        SteamOwnedGames.preferring(steamBottleAccounts(), owners: [steamID])
    }

    /// The ready bottles with Steam installed, each with the accounts its
    /// Steam has signed in. Reads each bottle's `loginusers.vdf` — call once
    /// per render, then order per game with ``SteamOwnedGames/preferring(_:owners:)``.
    func steamBottleAccounts() -> [(item: Bottle, accounts: Set<String>)] {
        bottles.compactMap { bottle in
            guard bottle.status == .ready, let root = steamRoot(for: bottle) else { return nil }
            let text = SteamAppManifest.readText(at: root.appending(path: "config/loginusers.vdf")) ?? ""
            return (bottle, Set(SteamOwnedGames.accounts(fromLoginUsers: text).map(\.steamID)))
        }
    }

    /// The Steam accounts signed in anywhere on this Mac Fable can read,
    /// most recently used first. Reads local files off the main actor.
    func signedInSteamAccounts() async -> [SteamAccount] {
        let files = knownSteamRoots().map { $0.appending(path: "config/loginusers.vdf") }
        return await Task.detached(priority: .utility) {
            SteamOwnedGames.accounts(loginUsersFiles: files)
        }.value
    }
}

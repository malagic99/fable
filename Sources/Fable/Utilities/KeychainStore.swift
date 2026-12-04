import Foundation
import Security

/// Where Fable keeps a secret (an API key): read, write, forget. A protocol so
/// tests use memory and never touch the user's keychain.
protocol SecretStore: Sendable {
    func read(_ account: String) throws -> String?
    func write(_ value: String, account: String) throws
    func delete(_ account: String) throws
}

enum SecretStoreError: Error, Equatable, LocalizedError {
    case keychain(OSStatus)

    /// Statuses meaning access was refused at the prompt.
    static let deniedStatuses: Set<OSStatus> = [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed]

    var isAccessDenied: Bool {
        if case .keychain(let status) = self { return Self.deniedStatuses.contains(status) }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .keychain(let status) where Self.deniedStatuses.contains(status):
            // The user clicked Deny (or Cancel) on macOS's "Fable wants to
            // use…" prompt, which an ad-hoc signed Fable gets after each
            // update. Say what happened and how to allow it.
            return L10n.string("keychain.denied")
        case .keychain(let status):
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            return L10n.string("keychain.error", reason)
        }
    }
}

/// Secrets in the macOS login keychain, as generic passwords under one
/// service, never synchronized to iCloud. Nothing here logs a value.
///
/// What this does and doesn't give, honestly: the item lives in the
/// file-based login keychain (an ad-hoc signed app can't use the
/// data-protection keychain, which needs entitlements), encrypted with the
/// login password. There, `…WhenUnlockedThisDeviceOnly` isn't enforced the
/// way it is in the data-protection keychain. Access is granted per code
/// signature, and an ad-hoc signature changes with every build, so after
/// each Fable update macOS asks once whether Fable may use the item; a
/// refusal surfaces as `SecretStoreError.isAccessDenied`. Developer ID
/// signing would end the prompts.
struct KeychainStore: SecretStore {
    let service: String

    /// Fable's own secrets.
    static let fable = KeychainStore(service: "com.markoalagic.fable.secrets")

    private func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func read(_ account: String) throws -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw SecretStoreError.keychain(status) }
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    func write(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(baseQuery(account) as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw SecretStoreError.keychain(status) }

        var add = baseQuery(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        add[kSecAttrLabel as String] = "Fable — \(account)"
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else { throw SecretStoreError.keychain(added) }
    }

    func delete(_ account: String) throws {
        let status = SecItemDelete(baseQuery(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError.keychain(status)
        }
    }
}

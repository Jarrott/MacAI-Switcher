import Foundation

/// Credential-to-account construction extracted unchanged from the manager; stores retain ownership of I/O.
extension AccountsManager {
    /// Read and snapshot the live Codex login off the main actor; injected paths isolate tests.
    nonisolated static func buildCodexAccount(store: CodexCredentialStore = .shared) -> Account? {
        guard let auth = store.currentAuth(),
            auth.tokens?.accessToken != nil,
            let accountID = auth.accountID
        else { return nil }
        let snap = store.snapshotCurrent(accountID: accountID)
        return makeCodexAccount(auth: auth, snapshot: snap)
    }

    /// Convert validated Codex credential metadata into the persisted account model.
    nonisolated static func makeCodexAccount(auth: CodexAuth, snapshot: String?) -> Account {
        Account(
            provider: .codex,
            label: preferredCodexLabel(email: auth.email, name: auth.name),
            email: auth.email,
            plan: PlanTier.parse(auth.planType),
            accountID: auth.accountID,
            credentialSnapshot: snapshot
        )
    }

    /// Resolve the reference-compatible Codex label from identity claims.
    ///
    /// - Parameters:
    ///   - email: ChatGPT email claim; its local part is preferred.
    ///   - name: Profile name used only when the email is unavailable.
    /// - Returns: Stable display label without exposing the full email address.
    nonisolated static func preferredCodexLabel(email: String?, name: String?) -> String {
        email?.components(separatedBy: "@").first.flatMap { $0.isEmpty ? nil : $0 }
            ?? name?.components(separatedBy: " ").first.flatMap { $0.isEmpty ? nil : $0 }
            ?? "Codex"
    }

    nonisolated static func buildClaudeAccount(
        store: ClaudeCredentialStore = .shared
    ) -> Account? {
        guard let live = store.resolveLiveAccount() else { return nil }
        return makeClaudeAccount(
            auth: live.auth, accountID: live.accountID, snapshot: live.snapshot)
    }

    /// Convert validated Claude credential metadata into the persisted account model.
    /// Claude's credential carries no identity of its own, so the label stays generic
    /// until Claude Code's recorded account resolves one.
    nonisolated static func makeClaudeAccount(
        auth: ClaudeAuth,
        accountID: String,
        snapshot: String?
    ) -> Account {
        Account(
            provider: .claude,
            label: auth.accountIdentity?.label ?? Provider.claude.displayName,
            email: auth.accountIdentity?.email,
            plan: PlanTier.parse(auth.planType),
            accountID: accountID,
            credentialSnapshot: snapshot
        )
    }

    nonisolated static func buildGeminiAccount(
        store: GeminiCredentialStore = .shared
    ) -> Account? {
        guard let live = store.resolveLiveAccount() else { return nil }
        return makeGeminiAccount(
            auth: live.auth,
            accountID: live.accountID,
            snapshot: live.snapshot
        )
    }

    /// Convert validated Gemini credential metadata into the persisted account model.
    nonisolated static func makeGeminiAccount(
        auth: GeminiAuth,
        accountID: String,
        snapshot: String?
    ) -> Account {
        Account(
            provider: .gemini,
            label: GeminiCredentialStore.preferredLabel(email: auth.email, name: auth.name),
            email: auth.email,
            plan: .unknown,
            accountID: accountID,
            credentialSnapshot: snapshot
        )
    }

    enum ImportResult {
        case added(Account)
        case updated(Account)

        var account: Account {
            switch self {
            case .added(let account), .updated(let account): return account
            }
        }
    }

    enum ImportError: Error, LocalizedError {
        case unreadableFile
        case invalidCredential
        case missingAccountIdentity
        case snapshotWriteFailed
        case activationFailed

        var errorDescription: String? {
            switch self {
            case .unreadableFile: return "The selected file could not be read."
            case .invalidCredential: return "The selected file is not a valid provider credential."
            case .missingAccountIdentity:
                return "The credential does not contain an account identity."
            case .snapshotWriteFailed: return "The credential could not be stored securely."
            case .activationFailed: return "The credential was saved but could not be activated."
            }
        }
    }

    /// Normalize a stored provider order so every supported provider appears exactly once.
    nonisolated static func normalizedProviderOrder(_ stored: [Provider]?) -> [Provider] {
        var result: [Provider] = []
        for provider in stored ?? [] where !result.contains(provider) {
            result.append(provider)
        }
        for provider in Provider.allCases where !result.contains(provider) {
            result.append(provider)
        }
        return result
    }

    /// Return only providers that have accounts, ordered by `order` (defaulting to `Provider.allCases`).
    nonisolated static func visibleProviders(
        in accounts: [Account],
        order: [Provider] = Provider.allCases
    ) -> [Provider] {
        normalizedProviderOrder(order).filter { provider in
            accounts.contains { $0.provider == provider }
        }
    }

}

import Foundation

@testable import AISwitcher

/// Build the real manager with every provider rooted in a caller-owned temporary directory.
/// Explicit overrides keep existing fixtures; omitted stores and usage never fall back to real accounts.
/// The caller owns directory cleanup. Only synthetic snapshot/persistence paths may be written.
@MainActor
func isolatedAccountsManager(
    at directory: URL,
    ephemeral: Bool = true,
    persistenceURL: URL? = nil,
    claudeStore: ClaudeCredentialStore? = nil,
    codexStore: CodexCredentialStore? = nil,
    geminiStore: GeminiCredentialStore? = nil,
    antigravityStore: AntigravityUsageStore? = nil,
    antigravityCoordinator: AntigravityUsageCoordinator? = nil,
    queryCurrentAntigravity: Bool = false,
    fetchUsage: @escaping @Sendable (Account) async throws -> Usage = { _ in .empty }
) -> AccountsManager {
    AccountsManager(
        ephemeral: ephemeral,
        persistenceURL: persistenceURL ?? directory.appendingPathComponent("accounts.json"),
        claudeStore: claudeStore
            ?? ClaudeCredentialStore(
                snapshotsDir: directory.appendingPathComponent(
                    "isolated-claude", isDirectory: true),
                fileURL: directory.appendingPathComponent("isolated-claude-live.json"),
                readKeychain: { nil }, saveKeychain: { _ in false },
                profiles: ClaudeProfileStore(
                    fileURL: directory.appendingPathComponent("isolated-profile.json"))),
        codexStore: codexStore
            ?? CodexCredentialStore(
                authURL: directory.appendingPathComponent("isolated-codex-live.json"),
                snapshotsDir: directory.appendingPathComponent("isolated-codex", isDirectory: true)),
        geminiStore: geminiStore
            ?? GeminiCredentialStore(
                authURL: directory.appendingPathComponent("isolated-gemini-live.json"),
                accountsFileURL: directory.appendingPathComponent("isolated-gemini-accounts.json"),
                snapshotsDir: directory.appendingPathComponent("isolated-gemini", isDirectory: true)
            ),
        antigravityStore: antigravityStore
            ?? AntigravityUsageStore(
                usageFileURL: directory.appendingPathComponent("isolated-agy.json"),
                settingsURL: directory.appendingPathComponent("isolated-agy-settings.json"),
                hookScriptURL: directory.appendingPathComponent("isolated-agy-hook.sh")),
        antigravityCoordinator: antigravityCoordinator
            ?? AntigravityUsageCoordinator(query: { throw GoogleUsageError.cliMissing }),
        queryCurrentAntigravity: queryCurrentAntigravity,
        fetchUsage: fetchUsage)
}

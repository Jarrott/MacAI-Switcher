import Foundation
import Observation

/// Central store: owns the list of accounts, which one is active, and
/// coordinates credential snapshots + usage refresh. Backs the whole UI.
@MainActor
@Observable
final class AccountsManager {
    static let shared = AccountsManager(queryCurrentAntigravity: true)

    private(set) var accounts: [Account] = []
    /// Codex, Claude, and Gemini have independent live credentials, so each
    /// provider can have one active account at the same time.
    private(set) var activeAccountIDs: [Provider: UUID] = [:]
    /// User-configurable display order of provider sections, persisted across launches.
    private(set) var providerOrder: [Provider] = Provider.allCases

    var isRefreshing = false
    private(set) var resettingAccountIDs: Set<UUID> = []
    private(set) var refreshErrors: [UUID: String] = [:]
    /// Unbound official CLI observation; intentionally excluded from persisted account data.
    private(set) var currentAntigravityUsage = CurrentAntigravityUsage()
    /// Credential generations the provider has already rejected, keyed by account.
    private var rejectedCredentials: [UUID: String] = [:]
    var lastError: String?

    /// Optional trial banner state (mirrors the reference app).
    var trialRemaining: TimeInterval? = nil

    private let persistenceURL: URL
    /// When true, never write to disk (used by the offscreen previewer).
    private let ephemeral: Bool
    /// Claude snapshot storage. Overridable so tests never touch real credentials.
    private let claudeStore: ClaudeCredentialStore
    /// Codex paths are injectable so import/recovery tests never touch real credentials.
    private let codexStore: CodexCredentialStore
    /// Gemini paths are injectable so import/recovery tests never touch real credentials.
    private let geminiStore: GeminiCredentialStore
    /// Antigravity (`agy`) statusLine usage cache store; `nil` in ephemeral mode unless injected.
    private let antigravityStore: AntigravityUsageStore?
    private let antigravityCoordinator: AntigravityUsageCoordinator
    private var antigravityAccountState = AntigravityAccountState()
    private let queryCurrentAntigravity: Bool
    /// Usage transport, injected so refresh behavior is testable without network.
    private let fetchUsage: @Sendable (Account) async throws -> Usage

    init(
        ephemeral: Bool = false,
        persistenceURL: URL? = nil,
        claudeStore: ClaudeCredentialStore = .shared,
        codexStore: CodexCredentialStore = .shared,
        geminiStore: GeminiCredentialStore = .shared,
        antigravityStore: AntigravityUsageStore? = nil,
        antigravityCoordinator: AntigravityUsageCoordinator? = nil,
        queryCurrentAntigravity: Bool = false,
        fetchUsage: @escaping @Sendable (Account) async throws -> Usage = {
            try await UsageService.fetch(for: $0)
        }
    ) {
        self.ephemeral = ephemeral
        self.claudeStore = claudeStore
        self.codexStore = codexStore
        self.geminiStore = geminiStore
        self.antigravityStore = antigravityStore ?? (ephemeral ? nil : .shared)
        self.antigravityCoordinator =
            antigravityCoordinator
            ?? (ephemeral
                ? AntigravityUsageCoordinator(query: { throw GoogleUsageError.cliMissing })
                : .shared)
        self.fetchUsage = fetchUsage
        self.queryCurrentAntigravity = queryCurrentAntigravity
        if let persistenceURL {
            try? FileManager.default.createDirectory(
                at: persistenceURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            self.persistenceURL = persistenceURL
        } else {
            let support = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("AISwitcher", isDirectory: true)
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            self.persistenceURL = support.appendingPathComponent("accounts.json")
        }
        if !ephemeral { load() }
    }

    /// Compatibility accessor used for the menu-bar icon and legacy snapshots.
    var activeAccountID: UUID? {
        activeAccountIDs[.codex] ?? activeAccountIDs[.claude] ?? activeAccountIDs[.gemini]
    }

    /// Providers that currently have at least one managed account, in user-chosen section order.
    var visibleProviders: [Provider] {
        Self.visibleProviders(in: accounts, order: providerOrder)
    }

    /// Accounts belonging to one provider in their persisted display order.
    func accounts(for provider: Provider) -> [Account] {
        accounts.filter { $0.provider == provider }
    }

    /// All managed accounts ordered first by provider section order, then within-provider order.
    var orderedAccounts: [Account] {
        visibleProviders.flatMap { provider in
            accounts.filter { $0.provider == provider }
        }
    }

    /// Whether this account owns its provider's live CLI credential.
    func isActive(_ account: Account) -> Bool {
        activeAccountIDs[account.provider] == account.id
    }

    /// Most recent refresh failure for an account. Stale successful data is
    /// retained separately so a transient network error does not blank the UI.
    func refreshError(for account: Account) -> String? {
        refreshErrors[account.id]
    }

    /// Whether an irreversible reset-credit request is currently running.
    func isResetting(_ account: Account) -> Bool {
        resettingAccountIDs.contains(account.id)
    }

    /// Load synthetic preview accounts with optional provider errors, without disk or HTTP access.
    func installMockData(codexAuthError: Bool = false, claudeAuthError: ClaudeAuthError? = nil) {
        let fixture = AccountPreviewFixtures.accounts()
        let (a, b, c, d) = (fixture[0], fixture[1], fixture[2], fixture[3])
        providerOrder = Provider.allCases
        accounts = [a, b, c, d]
        if codexAuthError { record(CodexAuthError.loginRequired, for: a.id) }
        if let claudeAuthError { record(claudeAuthError, for: c.id) }
        activeAccountIDs[.codex] = a.id
        activeAccountIDs[.claude] = c.id
        activeAccountIDs[.gemini] = d.id
        trialRemaining = 2 * 86_400 + 16 * 3_600 + 52 * 60
    }

    /// Install only synthetic Google UI states; no storage, CLI, or networking occurs.
    func installGooglePreview(stale: Bool) {
        accounts = GoogleUsagePreview.accounts(stale: stale)
        activeAccountIDs = [:]
        if stale, let account = accounts.first {
            record(GoogleUsageError.identityUnconfirmed, for: account.id)
        }
    }

    /// Load the persisted store into an ephemeral manager (used by the previewer).
    func loadForPreview() {
        guard let data = try? Data(contentsOf: persistenceURL),
            let snapshot = try? JSONDecoder().decode(PersistedSnapshot.self, from: data)
        else { return }
        apply(snapshot)
        trialRemaining = 2 * 86_400 + 16 * 3_600 + 52 * 60
    }

    // MARK: Discovery — import whatever is currently logged in

    /// Discover the live credential for every provider and reconcile it with the store.
    ///
    /// This method has no parameters or return value. Credential reads and snapshot
    /// creation run off the main actor; reconciliation and JSON persistence run on
    /// the main actor. Codex is committed before the potentially slower Claude
    /// Keychain read, so Claude access cannot delay restoring the Codex checkmark.
    /// A missing provider credential clears only that provider's active marker.
    /// Whether Antigravity CLI (`agy`) is installed on this Mac.
    var isAntigravityCLIInstalled: Bool {
        (antigravityStore ?? .shared).isCLIInstalled()
    }

    /// Whether Antigravity (`agy`) `statusLine` usage recording is configured.
    var isAntigravityRecorderInstalled: Bool {
        antigravityStore?.isRecorderInstalled() ?? false
    }

    /// Whether Gemini CLI (`gemini`) is installed on this Mac.
    var isGeminiCLIInstalled: Bool {
        CLIBrowserLoginService.executableURL(named: "gemini") != nil
    }

    /// Install the documented `agy` `statusLine` recorder hook and sync any recorded accounts.
    @discardableResult
    func enableAntigravityRecorder() throws -> [ImportResult] {
        guard let store = antigravityStore else { return [] }
        try store.installRecorder()
        return syncAntigravityAccounts()
    }

    /// Apply the same identity/version/time policy used by refresh to menu, discovery and import.
    /// Only a genuinely accepted sample clears its own error; legacy cache stays visibly pending.
    @discardableResult
    func syncAntigravityAccounts(updateExistingUsage: Bool = true) -> [ImportResult] {
        try? antigravityStore?.upgradeInstalledRecorder()
        guard let file = antigravityStore?.loadFile() else { return [] }
        let result = antigravityAccountState.synchronize(
            file, accounts: &accounts,
            activeIDs: &activeAccountIDs, updateExistingUsage: updateExistingUsage,
            now: antigravityCoordinator.validationTime)
        for id in result.recovered { refreshErrors.removeValue(forKey: id) }
        if refreshErrors.isEmpty, lastError == "Some usage data could not be refreshed" {
            lastError = nil
        }
        if !result.results.isEmpty { persist() }
        return result.results
    }

    func discoverLiveAccounts() async {
        reconcileLiveAccount(await liveAccount(provider: .codex), provider: .codex)
        persist()
        let liveGemini = await liveAccount(provider: .gemini)
        if let liveGemini {
            reconcileLiveAccount(liveGemini, provider: .gemini)
        }
        let agySynced = syncAntigravityAccounts()
        if liveGemini == nil && agySynced.isEmpty {
            activeAccountIDs.removeValue(forKey: .gemini)
        }
        persist()
        reconcileLiveAccount(await liveAccount(provider: .claude), provider: .claude)
        persist()
    }

    /// Read one provider's live credential off the main actor.
    ///
    /// - Parameter provider: Provider whose live credential should be inspected.
    /// - Returns: The live login reconciled against managed storage, or `nil` when
    ///   that provider has no usable credential.
    /// - Side effects: Writes an owner-only snapshot of the live credential.
    private func liveAccount(provider: Provider) async -> Account? {
        let store = claudeStore
        let codexStore = self.codexStore
        let geminiStore = self.geminiStore
        return await Task.detached(priority: .utility) {
            switch provider {
            case .codex: return Self.buildCodexAccount(store: codexStore)
            case .claude: return Self.buildClaudeAccount(store: store)
            case .gemini: return Self.buildGeminiAccount(store: geminiStore)
            }
        }.value
    }

    /// Reconcile one provider result without changing another provider's selection.
    ///
    /// - Parameters:
    ///   - discovered: Valid live account, or `nil` when its credential is unavailable.
    ///   - provider: Provider whose active marker is being repaired.
    /// - Side effects: Updates only the in-memory account list and provider marker;
    ///   the caller controls persistence timing.
    private func reconcileLiveAccount(_ discovered: Account?, provider: Provider) {
        if let discovered {
            _ = reconcile(discovered, markActive: true)
        } else {
            activeAccountIDs.removeValue(forKey: provider)
        }
    }

    /// Import the provider credential that is currently live on this Mac.
    ///
    /// - Parameter provider: Codex or Claude credential source to inspect.
    /// - Returns: Added/updated account, or `nil` when no usable login is found.
    /// - Side effects: Creates an owner-only snapshot and marks the account active.
    func importCurrentAccount(provider: Provider) async -> ImportResult? {
        if let discovered = await liveAccount(provider: provider) {
            let result = reconcile(discovered, markActive: true)
            persist()
            return result
        }
        if provider == .gemini {
            let synced = syncAntigravityAccounts()
            if let activeID = activeAccountIDs[.gemini],
                let activeResult = synced.first(where: { $0.account.id == activeID })
            {
                return activeResult
            }
            return synced.first
        }
        return nil
    }

    /// Import a provider credential JSON file without replacing the live CLI login.
    ///
    /// - Parameters:
    ///   - provider: Expected credential schema.
    ///   - url: User-selected local JSON file.
    /// - Returns: Added or updated managed account.
    /// - Throws: `ImportError` when validation or secure persistence fails.
    func importCredentialFile(provider: Provider, url: URL) async throws -> ImportResult {
        let data: Data = try await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else {
                throw ImportError.unreadableFile
            }
            return data
        }.value
        return try await importCredentialData(provider: provider, data: data)
    }

    /// Validate and snapshot credential bytes, optionally committing them as live.
    ///
    /// - Parameters:
    ///   - provider: Expected credential schema and destination store.
    ///   - data: Provider credential JSON; never logged or returned to the UI.
    ///   - activate: When true, replace the live provider credential only after
    ///     validation and owner-only snapshot persistence both succeed.
    /// - Returns: Added or updated managed account.
    /// - Throws: `ImportError` for invalid data, snapshot failure, cancellation,
    ///   or a failed atomic activation.
    /// - Side effects: Writes a managed snapshot and, when requested, the live
    ///   provider credential plus its persisted active marker.
    func importCredentialData(
        provider: Provider,
        data: Data,
        activate: Bool = false
    ) async throws -> ImportResult {
        try Task.checkCancellation()
        let claudeStore = self.claudeStore
        let codexStore = self.codexStore
        let geminiStore = self.geminiStore
        let discovered: Account = try await Task.detached(priority: .userInitiated) {
            switch provider {
            case .codex:
                guard let auth = try? JSONDecoder().decode(CodexAuth.self, from: data),
                    auth.tokens?.accessToken != nil
                else {
                    throw ImportError.invalidCredential
                }
                guard let accountID = auth.accountID else {
                    throw ImportError.missingAccountIdentity
                }
                guard
                    let snapshot = codexStore.snapshot(
                        data: data,
                        accountID: accountID
                    )
                else {
                    throw ImportError.snapshotWriteFailed
                }
                return Self.makeCodexAccount(auth: auth, snapshot: snapshot)
            case .claude:
                guard let auth = try? JSONDecoder().decode(ClaudeAuth.self, from: data),
                    auth.accessToken != nil
                else { throw ImportError.invalidCredential }
                guard let accountID = claudeStore.stableAccountID(for: auth) else {
                    throw ImportError.missingAccountIdentity
                }
                guard
                    let snapshot = claudeStore.snapshot(
                        data: data,
                        accountID: accountID
                    )
                else {
                    throw ImportError.snapshotWriteFailed
                }
                return Self.makeClaudeAccount(auth: auth, accountID: accountID, snapshot: snapshot)
            case .gemini:
                guard let auth = try? JSONDecoder().decode(GeminiAuth.self, from: data),
                    let token = auth.accessToken, !token.isEmpty
                else { throw ImportError.invalidCredential }
                guard let accountID = auth.stableAccountID else {
                    throw ImportError.missingAccountIdentity
                }
                guard
                    let snapshot = geminiStore.snapshot(
                        data: data,
                        accountID: accountID
                    )
                else {
                    throw ImportError.snapshotWriteFailed
                }
                return Self.makeGeminiAccount(auth: auth, accountID: accountID, snapshot: snapshot)
            }
        }.value

        try Task.checkCancellation()
        let result = reconcile(discovered, markActive: false)
        if activate, !commitLiveCredential(for: result.account) {
            persist()
            throw ImportError.activationFailed
        }
        persist()
        return result
    }

    /// Replace one provider's live credential from a validated managed snapshot.
    ///
    /// - Parameter account: Reconciled account whose snapshot is ready to commit.
    /// - Returns: Whether the provider store accepted the credential.
    /// - Side effects: Writes the provider's live credential and updates active state.
    ///   Failure leaves the previous active marker unchanged.
    private func commitLiveCredential(for account: Account) -> Bool {
        if AntigravityUsageStore.isAntigravityAccountID(account.accountID) {
            lastError = appLocalized("gemini.agy.switch_notice")
            return false
        }
        guard let snapshot = account.credentialSnapshot else {
            lastError = "This account has no usable credential snapshot"
            return false
        }
        let activated: Bool
        switch account.provider {
        case .codex: activated = codexStore.activate(snapshot: snapshot)
        case .claude: activated = claudeStore.activate(snapshot: snapshot)
        case .gemini: activated = geminiStore.activate(snapshot: snapshot)
        }
        guard activated else {
            lastError = "Failed to switch account"
            return false
        }
        activeAccountIDs[account.provider] = account.id
        lastError = nil
        return true
    }

    /// Capture the provider login that must be restored if a new OAuth flow fails.
    ///
    /// - Parameter provider: Provider about to start browser OAuth.
    /// - Returns: Freshly reconciled live account when available, otherwise the
    ///   account currently marked active for that provider.
    /// - Side effects: Securely snapshots the live credential and persists its
    ///   active marker before the external CLI is allowed to modify login state.
    func prepareBrowserLoginRollback(provider: Provider) async -> Account? {
        if let current = await importCurrentAccount(provider: provider) {
            return current.account
        }
        guard let activeID = activeAccountIDs[provider] else { return nil }
        return accounts.first { $0.id == activeID && $0.provider == provider }
    }

    /// Restore the credential and selection captured before a failed OAuth flow.
    ///
    /// - Parameter account: Account returned by `prepareBrowserLoginRollback`.
    /// - Returns: `true` when restored or when the user selected a different
    ///   account while OAuth was open; `false` when the saved snapshot is unusable.
    /// - Side effects: Rewrites only the provider's live credential and persists
    ///   the restored active marker. It never overwrites a newer explicit switch.
    @discardableResult
    func rollbackBrowserLogin(to account: Account) -> Bool {
        let currentActiveID = activeAccountIDs[account.provider]
        if let currentActiveID, currentActiveID != account.id { return true }
        guard let snapshot = account.credentialSnapshot else {
            lastError = "The previous account has no credential snapshot to restore."
            return false
        }

        let restored: Bool
        switch account.provider {
        case .codex: restored = codexStore.activate(snapshot: snapshot)
        case .claude: restored = claudeStore.activate(snapshot: snapshot)
        case .gemini: restored = geminiStore.activate(snapshot: snapshot)
        }
        guard restored else {
            lastError = "The previous account credential could not be restored."
            return false
        }

        activeAccountIDs[account.provider] = account.id
        lastError = nil
        persist()
        return true
    }

    /// Merge a discovered/imported account while retaining its model identity and usage.
    private func reconcile(_ discovered: Account, markActive: Bool) -> ImportResult {
        let existingIndex = accounts.firstIndex {
            if $0.provider == discovered.provider && $0.accountID == discovered.accountID {
                return true
            }
            guard discovered.provider == .claude else { return false }
            return claudeStore.snapshotsContainSameAccount(
                $0.credentialSnapshot,
                discovered.credentialSnapshot
            )
        }

        if let existingIndex {
            // Discovery falls back to a generic label when a provider stops reporting
            // identity; that must not erase a label an earlier resolution produced.
            let generic = discovered.provider.displayName
            if discovered.label != generic || accounts[existingIndex].label == generic {
                accounts[existingIndex].label = discovered.label
            }
            accounts[existingIndex].email = discovered.email ?? accounts[existingIndex].email
            if discovered.plan != .unknown {
                accounts[existingIndex].plan = discovered.plan
            }
            accounts[existingIndex].accountID = discovered.accountID
            accounts[existingIndex].credentialSnapshot =
                discovered.credentialSnapshot ?? accounts[existingIndex].credentialSnapshot
            if markActive {
                activeAccountIDs[discovered.provider] = accounts[existingIndex].id
            }
            return .updated(accounts[existingIndex])
        }

        accounts.append(discovered)
        if markActive { activeAccountIDs[discovered.provider] = discovered.id }
        return .added(discovered)
    }

    // MARK: Switching

    /// Activate one managed account for its provider.
    ///
    /// - Parameter account: Account whose credential snapshot should become live.
    /// - Side effects: Backs up the live credential, replaces it, and persists active state.
    /// - Failure: Leaves active state unchanged and stores a user-visible `lastError`.
    func activate(_ account: Account) async {
        guard !isActive(account) else { return }
        await captureLiveCredential(provider: account.provider)
        guard let target = accounts.first(where: { $0.id == account.id }) else { return }
        if commitLiveCredential(for: target) {
            persist()
        }
    }

    /// Snapshot the provider credential that is live right now, before it is replaced.
    ///
    /// - Parameter provider: Provider whose live credential is about to change.
    /// - Side effects: Reconciles the live login without changing which account is
    ///   active, writing its current generation to a managed snapshot.
    ///
    /// Provider CLIs rotate their tokens outside the switcher, so the generation
    /// captured at launch is routinely stale by the time the user switches. Writing
    /// over it without this capture would leave the account losing the slot holding
    /// a superseded credential it can never present again. A live login the switcher
    /// does not recognize is kept as its own account rather than silently discarded.
    private func captureLiveCredential(provider: Provider) async {
        guard let live = await liveAccount(provider: provider) else { return }
        _ = reconcile(live, markActive: false)
    }

    /// Rename an account without letting provider discovery overwrite the override.
    @discardableResult
    func rename(_ account: Account, to proposedLabel: String) -> Bool {
        let label = proposedLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.count <= 64,
            let index = accounts.firstIndex(where: { $0.id == account.id })
        else { return false }
        accounts[index].customLabel = label == accounts[index].label ? nil : label
        persist()
        return true
    }

    /// Reorder accounts within one provider section and persist the canonical ordering.
    func moveAccounts(
        in provider: Provider,
        fromOffsets source: IndexSet,
        toOffset destination: Int
    ) {
        let slice = accounts.filter { $0.provider == provider }
        guard !slice.isEmpty else { return }
        let reordered = Self.moving(slice, fromOffsets: source, toOffset: destination)
        guard reordered.map(\.id) != slice.map(\.id) else { return }
        replaceProviderAccounts(provider, with: reordered)
        persist()
    }

    /// Move one account to a target insertion gap within its provider section.
    func moveAccount(_ accountID: UUID, toIndexInProvider targetIndex: Int) {
        guard let account = accounts.first(where: { $0.id == accountID }) else { return }
        let slice = accounts.filter { $0.provider == account.provider }
        guard let sourceIndex = slice.firstIndex(where: { $0.id == accountID }) else { return }
        let clampedTarget = min(max(0, targetIndex), slice.count)
        guard clampedTarget != sourceIndex && clampedTarget != sourceIndex + 1 else { return }
        moveAccounts(
            in: account.provider,
            fromOffsets: IndexSet(integer: sourceIndex),
            toOffset: clampedTarget
        )
    }

    /// Reorder visible provider sections while preserving hidden providers' relative slots.
    func moveProviders(fromOffsets source: IndexSet, toOffset destination: Int) {
        let visible = visibleProviders
        guard visible.count > 1 else { return }
        let reorderedVisible = Self.moving(visible, fromOffsets: source, toOffset: destination)
        guard reorderedVisible != visible else { return }

        let currentFull = Self.normalizedProviderOrder(providerOrder)
        let visibleSet = Set(reorderedVisible)
        var visibleIterator = reorderedVisible.makeIterator()
        providerOrder = currentFull.map { provider in
            visibleSet.contains(provider) ? (visibleIterator.next() ?? provider) : provider
        }
        normalizeAccountsOrder()
        persist()
    }

    /// Move one visible provider section to a target insertion gap among visible sections.
    func moveProvider(_ provider: Provider, toVisibleIndex targetIndex: Int) {
        let visible = visibleProviders
        guard let sourceIndex = visible.firstIndex(of: provider) else { return }
        let clampedTarget = min(max(0, targetIndex), visible.count)
        guard clampedTarget != sourceIndex && clampedTarget != sourceIndex + 1 else { return }
        moveProviders(fromOffsets: IndexSet(integer: sourceIndex), toOffset: clampedTarget)
    }

    /// Pure Foundation equivalent of `MutableCollection.move(fromOffsets:toOffset:)`.
    private static func moving<Element>(
        _ items: [Element],
        fromOffsets source: IndexSet,
        toOffset destination: Int
    ) -> [Element] {
        var result = items
        let validSource = source.filter { result.indices.contains($0) }
        guard !validSource.isEmpty else { return items }
        let clampedDestination = min(max(0, destination), result.count)
        let movingItems = validSource.sorted().map { result[$0] }
        let removedBeforeDestination = validSource.filter { $0 < clampedDestination }.count
        for index in validSource.sorted(by: >) {
            result.remove(at: index)
        }
        let insertIndex = min(
            max(0, clampedDestination - removedBeforeDestination),
            result.count
        )
        result.insert(contentsOf: movingItems, at: insertIndex)
        return result
    }

    /// Replace one provider's slice and rebuild `accounts` in canonical `providerOrder` layout.
    private func replaceProviderAccounts(_ provider: Provider, with reordered: [Account]) {
        let grouped = Dictionary(grouping: accounts, by: \.provider)
        var updated: [Account] = []
        for item in Self.normalizedProviderOrder(providerOrder) {
            if item == provider {
                updated.append(contentsOf: reordered)
            } else if let list = grouped[item] {
                updated.append(contentsOf: list)
            }
        }
        accounts = updated
    }

    /// Align the flat `accounts` array with `providerOrder` while keeping within-provider order.
    private func normalizeAccountsOrder() {
        let grouped = Dictionary(grouping: accounts, by: \.provider)
        accounts = Self.normalizedProviderOrder(providerOrder).flatMap { grouped[$0] ?? [] }
    }

    /// Remove one inactive account and its managed snapshot.
    /// Active credentials are protected so the account cannot immediately reappear.
    @discardableResult
    func remove(_ account: Account) -> Bool {
        guard !isActive(account) else {
            lastError = "Switch to another account before removing this active account."
            return false
        }
        if let snapshot = account.credentialSnapshot {
            let removed: Bool
            switch account.provider {
            case .codex: removed = codexStore.removeSnapshot(snapshot)
            case .claude: removed = claudeStore.removeSnapshot(snapshot)
            case .gemini: removed = geminiStore.removeSnapshot(snapshot)
            }
            guard removed else {
                lastError = "The account snapshot could not be removed."
                return false
            }
        }
        if account.provider == .gemini,
            AntigravityUsageStore.isAntigravityAccountID(account.accountID),
            let email = account.email
                ?? AntigravityUsageStore.email(fromAccountID: account.accountID)
        {
            _ = antigravityStore?.removeAccount(email: email)
        }
        accounts.removeAll { $0.id == account.id }
        refreshErrors.removeValue(forKey: account.id)
        lastError = nil
        persist()
        return true
    }

    // MARK: Usage refresh

    private var autoRefreshTask: Task<Void, Never>?

    /// Refresh usage on a timer (every 5 minutes) until the app quits.
    func startAutoRefresh(interval: TimeInterval = 300) {
        autoRefreshTask?.cancel()
        autoRefreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                if Task.isCancelled { break }
                await self?.refreshAll()
            }
        }
    }

    /// Most usage reads one provider may have in flight during a refresh.
    /// Accounts of one provider share an endpoint and source IP; firing every account at once
    /// produced bursts that the provider rate-limited. Different providers never wait on each other.
    static let maxConcurrentUsageRequestsPerProvider = 2

    /// Refresh all account usage concurrently while retaining last-known-good data.
    ///
    /// Each provider runs at most `maxConcurrentUsageRequestsPerProvider` reads at a time; the
    /// next account of that provider starts as soon as one finishes. Every account is still read
    /// in every refresh, so a round takes about ceil(accounts / limit) request latencies.
    ///
    /// - Parameter retryingRejectedLogins: User-initiated refreshes pass `true` to
    ///   release non-Claude provider latches. Claude always rechecks live storage,
    ///   but never replays an unchanged rejected generation, even on manual refresh.
    /// - Side effects: Per-account failures are recorded in `refreshErrors`; successful
    ///   snapshots are persisted atomically. The independent current CLI observation is
    ///   memory-only and never assigned to an account. Overlapping attempts are coalesced.
    ///   Provider renewal failures are localized on the main actor without including
    ///   provider response bodies or credentials.
    func refreshAll(retryingRejectedLogins: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        if retryingRejectedLogins {
            for account in accounts where account.provider != .claude {
                rejectedCredentials.removeValue(forKey: account.id)
            }
        }
        _ = syncAntigravityAccounts(updateExistingUsage: false)
        async let currentCLIRefresh: Void = refreshCurrentAntigravityUsage()

        let startingUsage = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.usage) })
        await withTaskGroup(of: (Provider, UUID, Usage?, Error?).self) { group in
            let fetch = fetchUsage
            let agyStore = antigravityStore
            let agyCoordinator = antigravityCoordinator
            // Eligibility is decided for every account up front, exactly as before limiting;
            // only the start time of each read is staggered.
            var pending: [Provider: [(account: Account, accepted: Usage?)]] = [:]
            for account in accounts {
                let accepted = antigravityAccountState.acknowledgement(
                    for: account, now: antigravityCoordinator.validationTime)
                if await isRefreshBlocked(account) { continue }
                pending[account.provider, default: []].append((account, accepted))
            }
            func startNext(_ provider: Provider) {
                guard var queue = pending[provider], !queue.isEmpty else { return }
                let (account, accepted) = queue.removeFirst()
                pending[provider] = queue
                group.addTask {
                    do {
                        if account.provider == .gemini,
                            AntigravityUsageStore.isAntigravityAccountID(account.accountID),
                            let agyStore
                        {
                            let usage = try await UsageService.fetchAntigravity(
                                account, store: agyStore, coordinator: agyCoordinator,
                                acceptedSample: accepted)
                            return (account.provider, account.id, usage, nil)
                        }
                        return (account.provider, account.id, try await fetch(account), nil)
                    } catch {
                        return (account.provider, account.id, nil, error)
                    }
                }
            }
            for provider in Provider.allCases {
                for _ in 0..<Self.maxConcurrentUsageRequestsPerProvider { startNext(provider) }
            }
            for await (provider, id, usage, error) in group {
                startNext(provider)
                if let usage, let index = accounts.firstIndex(where: { $0.id == id }) {
                    if AntigravityUsageStore.isAntigravityAccountID(accounts[index].accountID) {
                        guard
                            antigravityAccountState.accept(
                                usage, for: &accounts[index],
                                now: antigravityCoordinator.validationTime)
                        else { continue }
                    } else {
                        accounts[index].usage = usage
                    }
                    if let plan = usage.discoveredPlan, plan != .unknown {
                        accounts[index].plan = plan
                    }
                    refreshErrors.removeValue(forKey: id)
                    rejectedCredentials.removeValue(forKey: id)
                } else if let error {
                    if let account = accounts.first(where: { $0.id == id }),
                        account.usage != startingUsage[id],
                        antigravityAccountState.acknowledgement(
                            for: account, now: antigravityCoordinator.validationTime) != nil
                    {
                        continue
                    }
                    record(error, for: id)
                }
            }
        }
        await currentCLIRefresh
        lastError = refreshErrors.isEmpty ? nil : "Some usage data could not be refreshed"
        persist()
    }

    /// Observe the official CLI context independently from saved accounts, using the shared
    /// bounded/coalesced reader. Failure retains the previous sample and time in memory only.
    /// Never creates an account, infers identity, switches credentials or persists this observation.
    private func refreshCurrentAntigravityUsage() async {
        guard queryCurrentAntigravity else { return }
        currentAntigravityUsage.beginRefresh()
        do {
            let report = try await antigravityCoordinator.read()
            currentAntigravityUsage.complete(.success(report))
        } catch {
            currentAntigravityUsage.complete(.failure(error as? GoogleUsageError ?? .commandFailed))
        }
    }

    /// Store a localized failure; Claude terminal results can latch only their actual failed request.
    /// - Parameters: `error` is the completed operation's result; `id` is its managed account ID.
    /// - Side effects: Updates in-memory errors/holds only. A mismatched account or replaced Claude
    ///   generation is ignored, preserving concurrent imports. Unbound legacy errors never latch.
    private func record(_ error: Error, for id: UUID) {
        guard accounts.contains(where: { $0.id == id }) else { return }
        if let authError = error as? CodexAuthError {
            refreshErrors[id] = authError.displayMessage
        } else if let authError = error as? ClaudeAuthError {
            if case .loginRequiredForRequest(let requestAccountID, let fingerprint) = authError {
                guard requestAccountID == id,
                    let account = accounts.first(where: { $0.id == id && $0.provider == .claude }),
                    claudeStore.snapshotFingerprint(account.credentialSnapshot) == fingerprint
                else { return }
                rejectedCredentials[id] = fingerprint
            }
            refreshErrors[id] = authError.displayMessage
        } else if let googleError = error as? GoogleUsageError {
            refreshErrors[id] = googleError.displayMessage
        } else if let authError = error as? GeminiAuthError {
            refreshErrors[id] = authError.displayMessage
            if case .loginRequired = authError,
                let account = accounts.first(where: { $0.id == id })
            {
                rejectedCredentials[id] = credentialGeneration(of: account)
            }
        } else {
            refreshErrors[id] = error.localizedDescription
        }
    }

    /// Whether this stored generation was already classified as requiring a replacement login.
    ///
    /// Claude usage never exchanges shared refresh tokens. An access-only 401 with
    /// renewable/unknown login lifetime is retryable; only a known ended or missing
    /// refresh credential is latched. Check related live storage before the latch,
    /// so a CLI replacement can recover automatically without user intervention.
    /// No provider request is made by this check, and unrelated accounts remain isolated.
    private func isRefreshBlocked(_ account: Account) async -> Bool {
        guard let rejected = rejectedCredentials[account.id] else { return false }
        if account.provider == .claude {
            let store = claudeStore
            _ = await Task.detached(priority: .utility) { try? store.auth(for: account) }.value
        }
        guard credentialGeneration(of: account) == rejected else {
            rejectedCredentials.removeValue(forKey: account.id)
            return false
        }
        return true
    }

    /// Identify the credential generation an account currently holds.
    /// Unreadable storage collapses to one sentinel rather than a missing value,
    /// so a rejection can never be latched under a key that silently disappears.
    private func credentialGeneration(of account: Account) -> String {
        switch account.provider {
        case .claude:
            return claudeStore.snapshotFingerprint(account.credentialSnapshot) ?? "unavailable"
        case .gemini:
            return geminiStore.snapshotFingerprint(account.credentialSnapshot) ?? "unavailable"
        case .codex:
            guard let filename = account.credentialSnapshot,
                let auth = codexStore.loadSnapshot(filename)
            else { return "unavailable" }
            return CodexCredentialStore.fingerprint(auth)
        }
    }

    /// Consume one confirmed Codex reset credit and reconcile the provider snapshot.
    ///
    /// - Parameters:
    ///   - account: Managed account selected by the reset row.
    ///   - creditID: Optional earliest-expiring credit identifier from the last refresh.
    /// - Returns: Explicit provider outcome; callers decide which localized message to show.
    /// - Throws: Credential, transport, HTTP, or decoding failures from `UsageService`.
    /// - Side effects: May irreversibly consume one credit. Duplicate taps are coalesced;
    ///   after any recognized outcome, fresh usage is fetched and persisted best-effort.
    func consumeResetCredit(
        for account: Account,
        creditID: String?
    ) async throws -> UsageService.ResetOutcome {
        guard !resettingAccountIDs.contains(account.id) else {
            throw UsageService.FetchError.network("A reset request is already in progress")
        }
        guard let storedAccount = accounts.first(where: { $0.id == account.id }) else {
            throw UsageService.FetchError.noCredentials
        }

        resettingAccountIDs.insert(account.id)
        defer { resettingAccountIDs.remove(account.id) }

        let outcome = try await UsageService.consumeResetCredit(
            for: storedAccount,
            creditID: creditID
        )

        do {
            let usage = try await UsageService.fetch(for: storedAccount)
            if let index = accounts.firstIndex(where: { $0.id == account.id }) {
                accounts[index].usage = usage
                refreshErrors.removeValue(forKey: account.id)
            }
        } catch {
            // Redemption may already have succeeded. Preserve that outcome and the
            // last-known-good snapshot while surfacing only the follow-up refresh error.
            record(error, for: account.id)
        }
        lastError = refreshErrors.isEmpty ? nil : "Some usage data could not be refreshed"
        persist()
        return outcome
    }

    // MARK: Persistence

    private func persist() {
        guard !ephemeral else { return }
        let snapshot = PersistedSnapshot(
            accounts: accounts,
            activeID: activeAccountID,
            activeIDs: Dictionary(
                uniqueKeysWithValues: activeAccountIDs.map { ($0.key.rawValue, $0.value) }
            ),
            providerOrder: Self.normalizedProviderOrder(providerOrder).map(\.rawValue)
        )
        do {
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: persistenceURL, options: .atomic)
        } catch {
            NSLog("AISwitcher: persist failed: \(error)")
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: persistenceURL),
            let snapshot = try? JSONDecoder().decode(PersistedSnapshot.self, from: data)
        else {
            return
        }
        apply(snapshot)
    }

    /// Apply the current multi-provider persistence schema, while migrating the
    /// single `activeID` stored by previous versions.
    private func apply(_ snapshot: PersistedSnapshot) {
        accounts = snapshot.accounts
        providerOrder = Self.normalizedProviderOrder(
            snapshot.providerOrder?.compactMap(Provider.init(rawValue:))
        )
        activeAccountIDs = Dictionary(
            uniqueKeysWithValues: (snapshot.activeIDs ?? [:]).compactMap { key, value in
                guard let provider = Provider(rawValue: key),
                    accounts.contains(where: { $0.id == value && $0.provider == provider })
                else { return nil }
                return (provider, value)
            }
        )
        if activeAccountIDs.isEmpty,
            let legacyID = snapshot.activeID,
            let legacyAccount = accounts.first(where: { $0.id == legacyID })
        {
            activeAccountIDs[legacyAccount.provider] = legacyID
        }
        repairStoredCodexMetadata()
        repairStoredGeminiMetadata()
    }

    /// Rebuild automatically generated Codex labels and plan metadata from every
    /// saved snapshot. This repairs inactive accounts without requiring a switch.
    private func repairStoredCodexMetadata() {
        for index in accounts.indices where accounts[index].provider == .codex {
            guard let snapshot = accounts[index].credentialSnapshot,
                let auth = codexStore.loadSnapshot(snapshot)
            else { continue }
            accounts[index].label = Self.preferredCodexLabel(email: auth.email, name: auth.name)
            accounts[index].email = auth.email ?? accounts[index].email
            let plan = PlanTier.parse(auth.planType)
            if plan != .unknown { accounts[index].plan = plan }
        }
    }

    /// Rebuild automatically generated Gemini labels from saved snapshots when identity exists.
    private func repairStoredGeminiMetadata() {
        for index in accounts.indices where accounts[index].provider == .gemini {
            guard let snapshot = accounts[index].credentialSnapshot,
                let auth = geminiStore.loadSnapshot(snapshot)
            else { continue }
            let label = GeminiCredentialStore.preferredLabel(email: auth.email, name: auth.name)
            if label != Provider.gemini.displayName
                || accounts[index].label == Provider.gemini.displayName
            {
                accounts[index].label = label
            }
            accounts[index].email = auth.email ?? accounts[index].email
        }
    }

}

/// Version-tolerant persisted state. `activeID` remains readable for migration;
/// new builds store the provider-keyed `activeIDs` map and `providerOrder`.
private struct PersistedSnapshot: Codable {
    var accounts: [Account]
    var activeID: UUID?
    var activeIDs: [String: UUID]?
    var providerOrder: [String]?
}

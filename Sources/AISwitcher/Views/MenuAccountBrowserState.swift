import Foundation
import Observation

/// Transient menu projection. UUIDs identify saved accounts; the unbound CLI is a separate target.
/// No preference, credential, quota or account-order writes occur during browsing.
@MainActor
@Observable
final class MenuAccountBrowserState {
    /// The live menu keeps command guards across close/reopen; isolated hosts create their own state.
    static let live = MenuAccountBrowserState()
    enum Target: Hashable {
        case account(UUID)
        case currentCLI, top
    }
    struct ScrollRequest: Equatable {
        let id = UUID()
        let target: Target
    }

    var layout: MenuAccountLayout = .grid
    var query = ""
    var provider: Provider?
    var expandedAccountID: UUID?
    private(set) var pending: [Provider: UUID] = [:]
    private(set) var switchErrors: [UUID: String] = [:]
    private(set) var scrollRequest: ScrollRequest?
    private var navigationQuery: String?
    private var navigationProvider: Provider?

    var hasSearch: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Reset only presentation choices on open. A still-running explicit switch keeps its guard
    /// and eventual error; closing the menu must not allow a duplicate provider activation.
    func resetPresentation() {
        layout = .grid
        query = ""
        provider = nil
        expandedAccountID = nil
        navigationQuery = nil
        navigationProvider = nil
        scrollRequest = nil
    }

    /// Filter the saved display order using only already available public identity fields.
    /// A nil provider means all; matching is localized/case insensitive and never infers usability.
    func filtered(_ accounts: [Account]) -> [Account] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return accounts.filter { account in
            (provider == nil || account.provider == provider)
                && (text.isEmpty
                    || [account.displayLabel, account.label, account.email ?? ""].contains {
                        $0.localizedStandardContains(text)
                    })
        }
    }

    /// Toggle one detail without retaining a stale Account copy or issuing an account action.
    func toggleDetails(_ id: UUID) {
        navigationQuery = nil
        expandedAccountID = expandedAccountID == id ? nil : id
        scrollRequest = ScrollRequest(target: .account(id))
    }

    /// Clear hidden details on filter changes and move the native list to its first result.
    func projectionChanged(accounts: [Account]) {
        if let id = expandedAccountID, !filtered(accounts).contains(where: { $0.id == id }) {
            expandedAccountID = nil
        }
        if navigationQuery != query || navigationProvider != provider {
            scrollRequest = ScrollRequest(target: .top)
            navigationQuery = nil
        }
    }

    /// Drop removed targets and errors resolved by the model's actual provider-active UUIDs.
    /// - Parameters:
    ///   - accounts: Current saved models; surviving detail identity is preserved across reordering.
    ///   - activeAccountIDs: Authoritative active slots, when available. An omitted map performs
    ///     deletion reconciliation only; unrelated failures and in-flight command guards remain.
    /// - Side effects: Updates transient presentation state only; never activates or refreshes.
    func reconcile(accounts: [Account], activeAccountIDs: [Provider: UUID] = [:]) {
        let ids = Set(accounts.map(\.id))
        let activeIDs = Set(accounts.filter { activeAccountIDs[$0.provider] == $0.id }.map(\.id))
        if let id = expandedAccountID, !filtered(accounts).contains(where: { $0.id == id }) {
            expandedAccountID = nil
        }
        switchErrors = switchErrors.filter { ids.contains($0.key) && !activeIDs.contains($0.key) }
    }

    /// Explicitly clear search and select a provider before locating its real active account.
    /// This is navigation only; missing active UUIDs leave the projection unchanged.
    func locateCurrent(_ provider: Provider, manager: AccountsManager) {
        guard let id = manager.activeAccountIDs[provider],
            manager.accounts.contains(where: { $0.id == id && $0.provider == provider })
        else { return }
        locateAccount(id, manager: manager)
    }

    /// Reveal an existing UUID explicitly, including a failed switch hidden by the current scope.
    /// This clears search and changes scope only; no credential or quota action is invoked.
    func locateAccount(_ id: UUID, manager: AccountsManager) {
        guard let account = manager.accounts.first(where: { $0.id == id }) else { return }
        query = ""
        provider = account.provider
        navigationQuery = query
        navigationProvider = provider
        scrollRequest = ScrollRequest(target: .account(id))
    }

    /// CLI is visible in All/Google only. Explicit navigation clears search and reveals its scope.
    /// This changes presentation only, never account activation, sampling or ordering.
    func locateCLI() {
        query = ""
        if provider != nil { provider = .gemini }
        navigationQuery = query
        navigationProvider = provider
        scrollRequest = ScrollRequest(target: .currentCLI)
    }

    var showsCLI: Bool { provider == nil || provider == .gemini }

    /// Keep the current browse UUID/scroll destination while changing only transient layout.
    func changeLayout() {
        selectLayout(layout == .grid ? .single : .grid)
    }

    /// Choose a layout without changing projection, model, or pending provider commands.
    func selectLayout(_ value: MenuAccountLayout) {
        layout = value
        scrollRequest = ScrollRequest(
            target: expandedAccountID.map(Target.account) ?? scrollRequest?.target ?? .top)
    }

    /// Request the existing activation command once per provider, then observe real model success.
    /// The injected action is used by isolated tests; production calls the unchanged manager API.
    /// Failures retain existing active slots and a row-local error, never an optimistic checkmark.
    /// An already-active UUID resolves only its stale error without issuing a command or changing
    /// any pending guard, including a concurrent request for another account of that provider.
    func switchAccount(
        id: UUID, manager: AccountsManager,
        action: ((Account) async -> Void)? = nil
    ) async {
        guard let account = manager.accounts.first(where: { $0.id == id }) else { return }
        if manager.isActive(account) {
            switchErrors[id] = nil
            return
        }
        guard pending[account.provider] == nil,
            !AntigravityUsageStore.isAntigravityAccountID(account.accountID)
        else { return }
        pending[account.provider] = id
        switchErrors[id] = nil
        defer { pending[account.provider] = nil }
        if let action { await action(account) } else { await manager.activate(account) }
        guard let current = manager.accounts.first(where: { $0.id == id }) else { return }
        if manager.isActive(current) {
            switchErrors[id] = nil
        } else {
            switchErrors[id] = manager.lastError ?? appLocalized("menu.switch_failed")
        }
    }
}

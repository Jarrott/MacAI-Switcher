import Foundation

/// Coalesces system-wide official quota reads; account binding is never inferred from current selection.
actor AntigravityUsageCoordinator {
    static let shared = AntigravityUsageCoordinator()
    typealias Query = @Sendable () async throws -> AntigravityCLIReport

    private let query: Query
    private let now: @Sendable () -> Date
    private var inFlight: Task<AntigravityCLIReport, Error>?
    private var recent: Result<AntigravityCLIReport, Error>?
    private var completedAt: Date?

    /// The same injected validation clock is used by synchronous entry points and async fetch.
    nonisolated var validationTime: Date { now() }

    /// Inject a query/clock for deterministic tests. Normal polling is five minutes;
    /// every caller (including manual refresh) shares a 60-second minimum query interval.
    init(
        query: @escaping Query = AntigravityUsageCommand.query,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.query = query
        self.now = now
    }

    /// Query once without exposing identity-less results as a saved account's quota.
    /// A newer valid statusLine sample can independently recover that exact account.
    /// Existing/legacy/stale cache never turns a failed or unbound query into success.
    /// An exact in-process acceptedSample can remain successful while fresh, without re-stamping it.
    func fetch(for account: Account, store: AntigravityUsageStore, acceptedSample: Usage? = nil)
        async throws -> Usage
    {
        var failure = GoogleUsageError.identityUnconfirmed
        do { _ = try await read() } catch { failure = error as? GoogleUsageError ?? .commandFailed }
        guard let email = AntigravityUsageStore.email(fromAccountID: account.accountID),
            let snapshot = store.snapshot(forEmail: email),
            let usage = AntigravitySamplePolicy.trustedUsage(snapshot, for: account, now: now())
        else { throw failure }
        guard
            AntigravitySamplePolicy.advances(usage, past: account.usage, now: now())
                || (acceptedSample == usage && account.usage == usage)
        else { throw failure }
        return usage
    }

    /// Return a bounded, coalesced official sample. Cached CLI responses retain their original time.
    func read() async throws -> AntigravityCLIReport {
        if let inFlight { return try await inFlight.value }
        if let recent, let completedAt, (0..<60).contains(now().timeIntervalSince(completedAt)) {
            return try recent.get()
        }
        let task = Task { try await query() }
        inFlight = task
        let result = await task.result
        recent = result
        completedAt = now()
        inFlight = nil
        return try result.get()
    }
}

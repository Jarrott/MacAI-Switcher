import Foundation

/// A read-only observation of the CLI context at query time, never a managed account.
/// Memory-only by design: a new process must query again and cannot restore an assumed identity.
struct CurrentAntigravityUsage {
    private(set) var report: AntigravityCLIReport?
    private(set) var error: GoogleUsageError?
    private(set) var isRefreshing = false

    var isVisible: Bool { isRefreshing || report != nil || (error != nil && error != .cliMissing) }

    /// Mark an in-flight observation without erasing the preceding sample or its timestamp.
    mutating func beginRefresh() { isRefreshing = true }

    /// Publish only valid quota observations. Failures retain prior numbers and successful time.
    /// No account identity, credential, cache file or persistence operation is involved.
    mutating func complete(_ result: Result<AntigravityCLIReport, GoogleUsageError>) {
        isRefreshing = false
        switch result {
        case .success(let report):
            guard !report.quotas.isEmpty, report.sampledAt.timeIntervalSince1970.isFinite else {
                error = .quotaUnavailable
                return
            }
            self.report = report
            error = nil
        case .failure(let error): self.error = error
        }
    }

    /// Freshness refers only to sample age, never continuity of the CLI login identity.
    func isAwaitingUpdate(at now: Date) -> Bool {
        guard let report else { return true }
        let age = now.timeIntervalSince(report.sampledAt)
        return isRefreshing || error != nil || age < 0 || age > 900
    }
}

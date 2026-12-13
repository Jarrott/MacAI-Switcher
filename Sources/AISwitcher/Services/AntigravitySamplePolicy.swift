import Foundation

/// Shared trust and ordering rules for menu/discovery and asynchronous statusLine refresh.
/// Validation is pure; old cache is never promoted by changing its recorded time.
enum AntigravitySamplePolicy {
    static func normalized(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Require matching provider/ID/email, version 2, valid metrics and a nonfuture <=15m sample.
    /// Returns the actual parsed sample, or nil without changing any account or timestamp.
    static func trustedUsage(_ snapshot: AntigravityUsageSnapshot, for account: Account, now: Date)
        -> Usage?
    {
        guard account.provider == .gemini,
            let email = AntigravityUsageStore.email(fromAccountID: account.accountID),
            normalized(snapshot.email) == email,
            account.email.map({ normalized($0) == email }) ?? true,
            snapshot.recordingVersion == 2
        else { return nil }
        let usage = AntigravityUsageParser.parseSnapshot(snapshot)
        return isTrusted(usage, now: now) ? usage : nil
    }

    static func isTrusted(_ usage: Usage, now: Date) -> Bool {
        usage.googleSource == .antigravityStatusLine && !(usage.googleQuotas ?? []).isEmpty
            && !usage.isGoogleUsageStale(at: now)
    }

    /// A poisoned future/legacy/missing baseline cannot block a genuine current event.
    /// Otherwise samples must advance monotonically, including when the old sample is stale.
    static func advances(_ usage: Usage, past old: Usage, now: Date) -> Bool {
        guard let time = usage.fetchedAt else { return false }
        guard old.googleSource == .antigravityStatusLine, let prior = old.fetchedAt,
            prior.timeIntervalSince1970.isFinite, prior <= now,
            !(old.googleQuotas ?? []).isEmpty
        else { return true }
        return time > prior
    }
}

/// Owns only evidence that a statusLine event was actually accepted in this process.
/// Memory-only acknowledgements keep menu-first refresh successful, without trusting cached equality.
struct AntigravityAccountState {
    private var accepted: [UUID: Usage] = [:]

    func acknowledgement(for account: Account, now: Date) -> Usage? {
        guard accepted[account.id] == account.usage,
            AntigravitySamplePolicy.isTrusted(account.usage, now: now)
        else { return nil }
        return account.usage
    }

    /// Accept a new trusted event or the exact already accepted event while it is still fresh.
    /// The caller clears errors only after true; stale/unknown cache cannot manufacture recovery.
    mutating func accept(_ usage: Usage, for account: inout Account, now: Date) -> Bool {
        guard AntigravitySamplePolicy.isTrusted(usage, now: now),
            AntigravitySamplePolicy.advances(usage, past: account.usage, now: now)
                || (accepted[account.id] == usage && account.usage == usage)
        else { return false }
        account.usage = usage
        accepted[account.id] = usage
        return true
    }

    /// Reconcile local account metadata and return only IDs whose trusted samples were accepted.
    /// New accounts may retain historical metrics as explicitly stale/unverified cache; existing
    /// values never change from invalid identity/version/time. No network or credential side effect.
    mutating func synchronize(
        _ file: AntigravityUsageFile, accounts: inout [Account],
        activeIDs: inout [Provider: UUID], updateExistingUsage: Bool, now: Date
    ) -> (results: [AccountsManager.ImportResult], recovered: [UUID]) {
        var results: [AccountsManager.ImportResult] = []
        var recovered: [UUID] = []
        for (key, snapshot) in file.accounts.sorted(by: { $0.key < $1.key }) {
            let displayEmail = snapshot.email.trimmingCharacters(in: .whitespacesAndNewlines)
            let email = AntigravitySamplePolicy.normalized(displayEmail)
            guard !email.isEmpty, AntigravitySamplePolicy.normalized(key) == email else { continue }
            let usage = AntigravityUsageParser.parseSnapshot(snapshot)
            guard usage.fetchedAt != nil else { continue }
            let accountID = AntigravityUsageStore.accountID(forEmail: email)
            let existing = accounts.firstIndex {
                $0.provider == .gemini && $0.accountID == accountID
            }
            if let existing, let storedEmail = accounts[existing].email,
                AntigravitySamplePolicy.normalized(storedEmail) != email
            {
                continue
            }
            var account =
                existing.map { accounts[$0] }
                ?? Account(
                    provider: .gemini,
                    label: GeminiCredentialStore.preferredLabel(email: displayEmail, name: nil),
                    email: displayEmail,
                    plan: usage.discoveredPlan ?? PlanTier.parse(snapshot.planTier),
                    accountID: accountID, usage: usage)
            let label = GeminiCredentialStore.preferredLabel(email: displayEmail, name: nil)
            if label != Provider.gemini.displayName || account.label == Provider.gemini.displayName
            {
                account.label = label
            }
            account.email = displayEmail
            if let trusted = AntigravitySamplePolicy.trustedUsage(snapshot, for: account, now: now)
            {
                if existing == nil {
                    accepted[account.id] = trusted
                    recovered.append(account.id)
                } else if updateExistingUsage && accept(trusted, for: &account, now: now) {
                    recovered.append(account.id)
                }
            }
            if let plan = usage.discoveredPlan, plan != .unknown { account.plan = plan }
            if let existing {
                accounts[existing] = account
                results.append(.updated(account))
            } else {
                accounts.append(account)
                results.append(.added(account))
            }
            if file.activeEmail.map(AntigravitySamplePolicy.normalized) == email {
                activeIDs[.gemini] = account.id
            }
        }
        accepted = accepted.filter { id, _ in accounts.contains { $0.id == id } }
        return (results, recovered)
    }
}

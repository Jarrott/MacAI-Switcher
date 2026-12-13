import Foundation

/// Synthetic preview construction extracted unchanged; no store, Keychain or transport access.
enum AccountPreviewFixtures {
    static func accounts() -> [Account] {
        func date(_ day: Int) -> Date {
            var c = DateComponents()
            c.year = 2026
            c.month = 8
            c.day = day
            return Calendar(identifier: .gregorian).date(from: c) ?? Date(timeIntervalSince1970: 0)
        }
        var a = Account(
            provider: .codex, label: "alice_dev", email: nil,
            plan: .pro, accountID: "mock-1", credentialSnapshot: nil)
        a.usage = Usage(
            fiveHour: UsageWindow(usedFraction: 0.65, resetsAt: date(8)),
            sevenDay: UsageWindow(usedFraction: 0.93, resetsAt: date(8)),
            resetsAvailable: 0, fetchedAt: Date())
        var b = Account(
            provider: .codex, label: "bob_codex", email: nil,
            plan: .pro, accountID: "mock-2", credentialSnapshot: nil)
        b.usage = Usage(
            fiveHour: UsageWindow(usedFraction: nil, resetsAt: nil),
            sevenDay: UsageWindow(usedFraction: 0.19, resetsAt: date(9)),
            resetsAvailable: 1,
            fetchedAt: Date(),
            resetCredits: [
                ResetCredit(
                    id: "mock-reset-1",
                    title: "One free rate limit reset",
                    expiresAt: date(9)
                )
            ])
        var c = Account(
            provider: .claude, label: "Claude", email: nil,
            plan: .pro, accountID: "mock-3", credentialSnapshot: nil)
        c.usage = Usage(
            fiveHour: UsageWindow(usedFraction: 0.27, resetsAt: date(9)),
            sevenDay: UsageWindow(usedFraction: 0.03, resetsAt: date(10)),
            resetsAvailable: nil,
            fetchedAt: Date()
        )
        var d = Account(
            provider: .gemini, label: "gemini-dev", email: nil,
            plan: .pro, accountID: "mock-4", credentialSnapshot: nil)
        d.usage = Usage(
            fiveHour: UsageWindow(usedFraction: 0.22, resetsAt: date(9)),
            sevenDay: UsageWindow(usedFraction: 0.08, resetsAt: date(9)),
            resetsAvailable: nil,
            fetchedAt: Date()
        )
        return [a, b, c, d]
    }
}

import Foundation

/// Synthetic Google preview fixtures; never load accounts, credentials, or provider processes.
enum GoogleUsagePreview {
    static func accounts(stale: Bool) -> [Account] {
        let now = Date()
        let sample = now.addingTimeInterval(stale ? -172_800 : -30)
        let snapshot = AntigravityUsageSnapshot(
            email: "preview@example.invalid", planTier: "Pro",
            quota: [
                "gemini-5h": .init(remainingFraction: 0.8, resetTime: nil, resetInSeconds: 7200),
                "gemini-weekly": .init(
                    remainingFraction: 0.6, resetTime: nil, resetInSeconds: 345600),
                "3p-5h": .init(remainingFraction: 1),
                "3p-weekly": .init(remainingFraction: 0.35, resetTime: nil, resetInSeconds: 432000),
            ], recordedAt: sample, recordingVersion: stale ? nil : 2)
        return [
            Account(
                provider: .gemini, label: "Antigravity account", email: snapshot.email, plan: .pro,
                accountID: AntigravityUsageStore.accountID(forEmail: snapshot.email),
                usage: UsageService.parseAntigravityQuota(snapshot)),
            Account(
                provider: .gemini, label: "Gemini account", email: "gemini@example.invalid",
                plan: .pro, accountID: "gemini-preview"),
        ]
    }
}

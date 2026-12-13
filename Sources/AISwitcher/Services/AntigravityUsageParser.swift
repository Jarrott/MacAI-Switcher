import Foundation

/// Safe, stable errors: CLI stdout/stderr and account identifiers never become UI messages.
enum GoogleUsageError: String, Error, LocalizedError, Sendable {
    case subscriptionUnavailable, cliMissing, cliOutdated, timedOut, commandFailed
    case invalidResponse, quotaUnavailable, identityUnconfirmed

    var errorDescription: String? {
        switch self {
        case .subscriptionUnavailable: return "Automatic Gemini subscription usage is unavailable"
        case .cliMissing: return "Antigravity CLI is not installed"
        case .cliOutdated: return "Antigravity CLI 1.5.22 or later is required"
        case .timedOut: return "Official quota query timed out"
        case .commandFailed: return "Official quota query failed; check access in Antigravity CLI"
        case .invalidResponse: return "Official quota response is invalid"
        case .quotaUnavailable: return "Official quota data is unavailable"
        case .identityUnconfirmed: return "Official CLI quota has no verifiable account identity"
        }
    }

    @MainActor var displayMessage: String { appLocalized("google.error.\(rawValue)") }
}

/// Noncredential quota returned by the official CLI. Its current schema carries no account identity.
struct AntigravityCLIReport: Sendable {
    let quotas: [GoogleQuota]
    let sampledAt: Date
}

/// Pure parsers shared by product refresh, tests, and opt-in real CLI verification.
enum AntigravityUsageParser {
    private struct Envelope: Decodable {
        let status: String
        let numTurns: Int
        let command: Command
        enum CodingKeys: String, CodingKey {
            case status, command
            case numTurns = "num_turns"
        }
    }
    private struct Command: Decodable {
        let name: String
        let data: Payload
    }
    private struct Payload: Decodable { let groups: [Group] }
    private struct Group: Decodable {
        let name: String
        let buckets: [Bucket]
    }
    private struct Bucket: Decodable {
        let id: String
        let window: String
        let remainingFraction: Double?
        let resetTime: String?
        let disabled: Bool?
        enum CodingKeys: String, CodingKey {
            case id, window, disabled
            case remainingFraction = "remaining_fraction"
            case resetTime = "reset_time"
        }
    }

    /// Accept a successful, zero-turn official usage envelope, never model output or text scraping.
    /// Invalid known pools fail the whole sample; unknown pools are ignored without guessing.
    /// The response's reset date is distinct from `sampledAt`, captured after command completion.
    static func parseCLI(_ data: Data, sampledAt: Date) throws -> AntigravityCLIReport {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
            envelope.status == "SUCCESS", envelope.numTurns == 0,
            envelope.command.name == "usage"
        else { throw GoogleUsageError.invalidResponse }
        var quotas: [GoogleQuota] = []
        var seen = Set<String>()
        for group in envelope.command.data.groups {
            for bucket in group.buckets {
                guard let (pool, window) = GoogleQuota.identity(bucket.id) else { continue }
                guard seen.insert(bucket.id).inserted, window.rawValue == bucket.window,
                    group.name == (pool == .gemini ? "Gemini Models" : "Claude and GPT models")
                else { throw GoogleUsageError.invalidResponse }
                if bucket.disabled == true { continue }
                guard let remaining = bucket.remainingFraction,
                    remaining.isFinite, (0...1).contains(remaining)
                else { throw GoogleUsageError.invalidResponse }
                let reset = bucket.resetTime.flatMap(ISO8601DateFormatter.parse)
                if bucket.resetTime != nil && reset == nil {
                    throw GoogleUsageError.invalidResponse
                }
                quotas.append(
                    GoogleQuota(
                        id: bucket.id, pool: pool, window: window,
                        remainingFraction: remaining, resetsAt: reset))
            }
        }
        guard !quotas.isEmpty else { throw GoogleUsageError.quotaUnavailable }
        return AntigravityCLIReport(quotas: quotas.sorted { $0.id < $1.id }, sampledAt: sampledAt)
    }

    /// Parse the supported identity-bearing statusLine contract, retaining source provenance.
    /// At least one valid known bucket is required; malformed known fields invalidate the sample.
    static func parseSnapshot(_ snapshot: AntigravityUsageSnapshot) -> Usage {
        var quotas: [GoogleQuota] = []
        for (id, bucket) in snapshot.quota {
            guard let (pool, window) = GoogleQuota.identity(id) else { continue }
            if bucket.disabled == true { continue }
            guard let remaining = bucket.remainingFraction,
                remaining.isFinite, (0...1).contains(remaining)
            else { return .empty }
            var reset = bucket.resetTime.flatMap(ISO8601DateFormatter.parse)
            if bucket.resetTime != nil && reset == nil { return .empty }
            if let seconds = bucket.resetInSeconds {
                guard seconds.isFinite, seconds >= 0, seconds <= 604_800 else { return .empty }
                if reset == nil { reset = snapshot.recordedAt.addingTimeInterval(seconds) }
            }
            quotas.append(
                GoogleQuota(
                    id: id, pool: pool, window: window,
                    remainingFraction: remaining, resetsAt: reset))
        }
        guard !quotas.isEmpty else { return .empty }
        let plan = PlanTier.parse(snapshot.planTier)
        return Usage(
            fiveHour: quotas.first { $0.id == "gemini-5h" }?.usageWindow ?? .unknown,
            sevenDay: quotas.first { $0.id == "gemini-weekly" }?.usageWindow ?? .unknown,
            resetsAvailable: nil, fetchedAt: snapshot.recordedAt,
            discoveredPlan: plan == .unknown ? nil : plan,
            googleQuotas: quotas.sorted { $0.id < $1.id },
            googleSource: snapshot.recordingVersion == 2
                ? .antigravityStatusLine : .legacyStatusLine)
    }
}

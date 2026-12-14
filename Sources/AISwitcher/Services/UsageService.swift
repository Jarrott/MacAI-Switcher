import Foundation
import os

/// Fetches provider usage, with Google restricted to supported official CLI/statusLine channels.
///
/// Endpoints and headers are taken from reverse-engineering the Codex CLI
/// (`chatgpt.com/backend-api/wham/usage`) and Claude Code
/// (`api.anthropic.com/api/oauth/usage`).
enum UsageService {

    /// Structure-only diagnostics; never log payload values, identifiers or credentials.
    private static let usageLogger = Logger(subsystem: "com.aiswitcher.app", category: "usage")

    enum FetchError: Error, LocalizedError {
        case noCredentials
        case unsupportedProvider
        case noResetCredit
        case http(Int)
        case decode
        case network(String)

        var errorDescription: String? {
            switch self {
            case .noCredentials: return "No credentials"
            case .unsupportedProvider: return "Reset credits are only supported for Codex"
            case .noResetCredit: return "No reset credit is available"
            case .http(let c): return "HTTP \(c)"
            case .decode: return "Bad response"
            case .network(let m): return m
            }
        }
    }

    /// Provider outcomes returned after an idempotent reset-credit request.
    enum ResetOutcome: Equatable {
        case reset
        case alreadyRedeemed
        case nothingToReset
        case noCredit
        case wrongProvider
    }

    // Browser UA is required for the Codex /wham/usage endpoint (else Cloudflare 403).
    private static let browserUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36"

    static let sessionWindowSeconds = 18_000  // 5h
    static let weeklyWindowSeconds = 604_800  // 7d

    private static let codexUsageURL = URL(
        string: "https://chatgpt.com/backend-api/wham/usage"
    )!
    private static let codexResetCreditsURL = URL(
        string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits"
    )!
    private static let codexConsumeResetURL = URL(
        string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume"
    )!
    // MARK: Public entry point

    /// Fetch a complete usage snapshot for one account.
    ///
    /// - Parameter account: Managed account whose saved credential is used.
    /// - Returns: Fresh provider windows and best-effort reset-credit metadata.
    /// - Throws: `FetchError` for credentials, transport, HTTP, or decoding failures.
    /// - Side effects: Codex may refresh/persist OAuth; Claude reads shared credentials.
    ///   Antigravity runs only official quota commands. Ordinary Gemini makes no requests.
    static func fetch(for account: Account) async throws -> Usage {
        switch account.provider {
        case .codex: return try await fetchCodex(account)
        case .claude: return try await ClaudeUsageCoordinator.shared.fetch(for: account)
        case .gemini:
            if AntigravityUsageStore.isAntigravityAccountID(account.accountID) {
                return try await fetchAntigravity(account)
            }
            return try await fetchGemini(account)
        }
    }

    /// Consume one manual Codex reset credit through an idempotent provider mutation.
    ///
    /// - Parameters:
    ///   - account: Codex account whose saved OAuth credential authorizes the request.
    ///   - creditID: Optional provider credit identifier, preferring the earliest expiry.
    ///   - idempotencyKey: Stable UUID for this logical attempt; reused only for the
    ///     single 401 token-refresh retry so the provider cannot consume twice.
    ///   - coordinator: Shared authentication recovery; injectable for isolated tests.
    /// - Returns: The provider's explicit reset outcome.
    /// - Throws: `FetchError` for unsupported accounts, credentials, transport, HTTP,
    ///   or an unrecognized response. The method never treats an unknown body as success.
    /// - Side effects: May consume one irreversible reset credit and refresh an expired token.
    static func consumeResetCredit(
        for account: Account,
        creditID: String?,
        idempotencyKey: UUID = UUID(),
        coordinator: CodexAuthCoordinator = .shared
    ) async throws -> ResetOutcome {
        guard account.provider == .codex else { throw FetchError.unsupportedProvider }
        guard (account.usage.resetsAvailable ?? 0) > 0 else { throw FetchError.noResetCredit }

        let body = try JSONSerialization.data(
            withJSONObject: resetRequestPayload(
                creditID: creditID,
                idempotencyKey: idempotencyKey
            )
        )

        var request = URLRequest(url: codexConsumeResetURL)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("codex-1", forHTTPHeaderField: "openai-beta")
        request.setValue("Codex Desktop", forHTTPHeaderField: "originator")
        request.setValue("https://chatgpt.com", forHTTPHeaderField: "Origin")
        request.setValue("https://chatgpt.com", forHTTPHeaderField: "Referer")
        let (data, response, _) = try await coordinator.send(request, for: account)
        guard (200..<300).contains(response.statusCode) else {
            throw FetchError.http(response.statusCode)
        }
        guard let outcome = parseResetOutcome(try decodeJSON(data)) else {
            throw FetchError.decode
        }
        return outcome
    }

    // MARK: Codex

    /// Fetch Codex usage after synchronizing credentials and applying bounded authentication recovery.
    /// Injected coordinator/transport isolate token rotation and reset-credit reads in regression tests.
    /// Authentication or storage failure throws without replacing the last successful usage snapshot.
    static func fetchCodex(
        _ account: Account,
        coordinator: CodexAuthCoordinator = .shared,
        transport: TokenRefresher.Transport = TokenRefresher.send
    ) async throws -> Usage {
        var request = URLRequest(url: codexUsageURL)
        request.httpMethod = "GET"
        request.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("https://chatgpt.com", forHTTPHeaderField: "Origin")
        request.setValue("https://chatgpt.com", forHTTPHeaderField: "Referer")
        let (data, response, auth) = try await coordinator.send(request, for: account)
        guard (200..<300).contains(response.statusCode) else {
            throw FetchError.http(response.statusCode)
        }

        let payload = try decodeJSON(data)
        if let shape = codexWindowDiagnostics(payload) {
            usageLogger.notice("Codex usage windows incomplete: \(shape, privacy: .public)")
        }
        var usage = parseCodex(payload)
        // Reset credits are intentionally best-effort. A failure here must not
        // hide otherwise valid 5h/7d usage or masquerade as zero credits.
        if let resetSummary = await fetchCodexResetCredits(
            accessToken: auth.tokens?.accessToken ?? "",
            accountID: auth.accountID ?? "",
            transport: transport
        ) {
            usage.resetsAvailable = resetSummary.count
            usage.resetCredits = resetSummary.credits
        }
        return usage
    }

    /// Structure-only summary of Codex windows, or `nil` when parsing yields a usage value for
    /// both the 5-hour and the 7-day window. Describes key presence, window lengths and the JSON
    /// kind of `used_percent` (number/null/missing/other); never percentages, reset times,
    /// account identifiers or credentials. Diagnostic only: parsing behavior is unchanged.
    static func codexWindowDiagnostics(_ obj: [String: Any]) -> String? {
        let parsed = parseCodex(obj)
        guard parsed.fiveHour.usedFraction == nil || parsed.sevenDay.usedFraction == nil else {
            return nil
        }
        let rl = obj["rate_limit"] as? [String: Any]
        var parts: [String] = rl == nil ? ["rate_limit=missing"] : []
        for key in ["primary_window", "secondary_window"] {
            guard let d = rl?[key] as? [String: Any] else {
                parts.append("\(key)=\(rl?[key] is NSNull ? "null" : "missing")")
                continue
            }
            let seconds =
                (d["limit_window_seconds"] as? Int)
                ?? (d["limit_window_seconds"] as? NSNumber)?.intValue
            let used: String
            switch d["used_percent"] {
            case nil: used = "missing"
            case is NSNull: used = "null"
            case let value where jsonNumber(value) != nil: used = "number"
            default: used = "other"
            }
            parts.append("\(key)=seconds:\(seconds.map(String.init) ?? "missing"),used:\(used)")
        }
        return parts.joined(separator: " ")
    }

    /// Codex `/wham/usage` response → Usage, classifying windows by length.
    static func parseCodex(_ obj: [String: Any]) -> Usage {
        let rl = obj["rate_limit"] as? [String: Any] ?? [:]

        func window(_ dict: Any?) -> (window: UsageWindow, seconds: Int)? {
            guard let d = dict as? [String: Any] else { return nil }
            let pct = jsonNumber(d["used_percent"])
            let seconds =
                (d["limit_window_seconds"] as? Int)
                ?? (d["limit_window_seconds"] as? NSNumber)?.intValue ?? 0
            var reset: Date?
            if let r = jsonNumber(d["reset_at"]) {
                reset = Date(timeIntervalSince1970: r)
            }
            let uw = UsageWindow(usedFraction: pct.map { $0 / 100.0 }, resetsAt: reset)
            return (uw, seconds)
        }

        var five = UsageWindow.unknown
        var seven = UsageWindow.unknown
        for key in ["primary_window", "secondary_window"] {
            guard let (uw, seconds) = window(rl[key]) else { continue }
            // Classify by the window length, not its position (backend reorders these).
            if seconds == sessionWindowSeconds {
                five = uw
            } else if seconds == weeklyWindowSeconds {
                seven = uw
            } else if seconds > 0 && seconds < 86_400 {
                five = uw
            } else if seconds >= 86_400 {
                seven = uw
            }
        }

        return Usage(fiveHour: five, sevenDay: seven, resetsAvailable: nil, fetchedAt: Date())
    }

    /// Fetch the independent manual reset-credit counter used by Codex Desktop.
    /// An unavailable endpoint returns `nil`; callers must never convert it to 0.
    private static func fetchCodexResetCredits(
        accessToken: String,
        accountID: String,
        transport: TokenRefresher.Transport
    ) async -> (count: Int, credits: [ResetCredit]?)? {
        var req = URLRequest(url: codexResetCreditsURL)
        req.httpMethod = "GET"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue(accountID, forHTTPHeaderField: "chatgpt-account-id")
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("codex-1", forHTTPHeaderField: "openai-beta")
        req.setValue("Codex Desktop", forHTTPHeaderField: "originator")

        guard let (data, response) = try? await transport(req),
            (200..<300).contains(response.statusCode),
            let payload = try? decodeJSON(data)
        else { return nil }
        guard let count = parseResetCredits(payload) else { return nil }
        return (count, parseResetCreditDetails(payload))
    }

    /// Parse the dedicated reset-credit payload.
    ///
    /// - Parameter obj: Decoded provider JSON.
    /// - Returns: A non-negative count, or `nil` for missing/non-numeric data.
    /// Negative provider values are defensively clamped to zero.
    static func parseResetCredits(_ obj: [String: Any]) -> Int? {
        guard let rawCount = jsonNumber(obj["available_count"]) else { return nil }
        if rawCount <= 0 { return 0 }
        if rawCount >= Double(Int.max) { return Int.max }
        return Int(rawCount.rounded(.towardZero))
    }

    /// Parse available manual reset credits for the compact details popover.
    ///
    /// - Parameters:
    ///   - obj: Decoded reset-credit response.
    ///   - now: Reference time used to exclude expired rows; injectable for tests.
    /// - Returns: Available rows sorted by nearest expiry, or `nil` when the
    ///   provider omitted its `credits` collection.
    static func parseResetCreditDetails(
        _ obj: [String: Any],
        now: Date = Date()
    ) -> [ResetCredit]? {
        guard let rows = obj["credits"] as? [[String: Any]] else { return nil }
        return rows.compactMap { row -> ResetCredit? in
            guard let id = row["id"] as? String,
                !id.isEmpty,
                (row["status"] as? String)?.lowercased() == "available"
            else { return nil }

            let expiresAt = (row["expires_at"] as? String).flatMap(ISO8601DateFormatter.parse)
            if let expiresAt, expiresAt <= now { return nil }
            return ResetCredit(
                id: id,
                title: row["title"] as? String,
                expiresAt: expiresAt
            )
        }.sorted { lhs, rhs in
            switch (lhs.expiresAt, rhs.expiresAt) {
            case (.some(let lhsDate), .some(let rhsDate)): return lhsDate < rhsDate
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none): return false
            }
        }
    }

    /// Build the provider body without logging credentials or mutation identifiers.
    ///
    /// - Parameters:
    ///   - creditID: Optional concrete credit to consume.
    ///   - idempotencyKey: UUID protecting the request from duplicate consumption.
    /// - Returns: JSON-compatible string dictionary used by the POST request.
    static func resetRequestPayload(
        creditID: String?,
        idempotencyKey: UUID
    ) -> [String: String] {
        var payload = ["redeem_request_id": idempotencyKey.uuidString.lowercased()]
        if let creditID = creditID?.trimmingCharacters(in: .whitespacesAndNewlines),
            !creditID.isEmpty
        {
            payload["credit_id"] = creditID
        }
        return payload
    }

    /// Parse documented app-server and private backend reset outcome spellings.
    ///
    /// - Parameter obj: Decoded provider response.
    /// - Returns: A recognized outcome, or `nil` so callers fail closed.
    static func parseResetOutcome(_ obj: [String: Any]) -> ResetOutcome? {
        let nested = obj["result"] as? [String: Any]
        let raw =
            (obj["code"] as? String)
            ?? (obj["outcome"] as? String)
            ?? (obj["status"] as? String)
            ?? (nested?["code"] as? String)
            ?? (nested?["outcome"] as? String)
            ?? (nested?["status"] as? String)
        guard let raw else { return nil }
        let normalized =
            raw
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
        switch normalized {
        case "reset": return .reset
        case "alreadyredeemed": return .alreadyRedeemed
        case "nothingtoreset": return .nothingToReset
        case "nocredit": return .noCredit
        case "resetwrongprovider", "wrongprovider": return .wrongProvider
        default: return nil
        }
    }

    // MARK: Claude

    /// Read usage from CLI-owned credentials without competing for their refresh chain.
    /// - Parameters: `account` owns the snapshot; store/clock/transport overrides isolate tests.
    /// - Returns: Current usage, after at most one retry with a newly published CLI generation.
    /// - Throws: Distinct waiting, login-required, permission, rate-limit or transport errors.
    ///   Terminal failures carry this account's ID and the final request's credential fingerprint,
    ///   including the sole new-generation retry, so delayed failures cannot reject a later import.
    /// - Side effects: May adopt a related live generation into its snapshot. Never exchanges
    ///   a refresh token or writes live credentials; imported snapshots do not prove exclusive ownership.
    static func fetchClaude(
        _ account: Account,
        store: ClaudeCredentialStore = .shared,
        now: @Sendable () -> Date = { Date() },
        transport: ClaudeOAuthService.Transport = ClaudeOAuthService.send
    ) async throws -> Usage {
        var auth = try store.auth(for: account)
        func request(_ auth: ClaudeAuth) throws -> URLRequest {
            guard let token = auth.accessToken, !token.isEmpty else {
                throw ClaudeAuthError.missingCredentials
            }
            var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
            req.httpMethod = "GET"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
            req.setValue("claude-code/2.1.206 (external, cli)", forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            return req
        }
        // A locally elapsed access TTL is not evidence that the whole login has expired.
        var (data, response) = try await transport(request(auth))
        if response.statusCode == 401 {
            let latest = try store.auth(for: account)
            if ClaudeCredentialStore.fingerprint(latest) != ClaudeCredentialStore.fingerprint(auth)
            {
                auth = latest
                (data, response) = try await transport(request(auth))
            }
        }
        switch response.statusCode {
        case 200..<300:
            guard let object = try? decodeJSON(data) else {
                throw ClaudeAuthError.invalidUsageResponse
            }
            var usage = try validatedClaudeUsage(object)
            usage.fetchedAt = now()
            return usage
        case 401:
            guard let refresh = auth.oauth?.refreshToken, !refresh.isEmpty,
                auth.refreshTokenExpiry.map({ $0 > now() }) ?? true
            else {
                guard let fingerprint = ClaudeCredentialStore.fingerprint(auth) else {
                    throw ClaudeAuthError.missingCredentials
                }
                throw ClaudeAuthError.loginRequiredForRequest(
                    accountID: account.id, credentialFingerprint: fingerprint)
            }
            throw ClaudeAuthError.waitingForCLI
        case 403: throw ClaudeAuthError.permissionDenied
        case 429:
            throw ClaudeAuthError.rateLimited(ClaudeOAuthService.retryDate(response, now: now()))
        default: throw ClaudeAuthError.usageHTTP(response.statusCode)
        }
    }

    /// Accept known quota windows with finite utilization, including real zero; null windows mean unavailable.
    /// Unknown/malformed schemas never acquire a fresh timestamp or replace cached successful usage.
    /// Provider error bodies are neither displayed nor stored.
    static func validatedClaudeUsage(_ object: [String: Any]) throws -> Usage {
        let windows = ["five_hour", "seven_day"].compactMap { object[$0] }
        guard !windows.isEmpty else { throw ClaudeAuthError.invalidUsageResponse }
        for value in windows {
            if value is NSNull { continue }
            guard let window = value as? [String: Any], let utilization = window["utilization"]
            else {
                throw ClaudeAuthError.invalidUsageResponse
            }
            if utilization is NSNull { continue }
            guard let number = jsonNumber(utilization), number.isFinite, (0...100).contains(number)
            else {
                throw ClaudeAuthError.invalidUsageResponse
            }
        }
        let usage = parseClaude(object)
        guard usage.fiveHour.usedFraction != nil || usage.sevenDay.usedFraction != nil else {
            throw ClaudeAuthError.usageUnavailable
        }
        return usage
    }

    /// Claude `/api/oauth/usage` response → Usage. Utilization is 0..100.
    static func parseClaude(_ obj: [String: Any]) -> Usage {
        func window(_ key: String) -> UsageWindow {
            guard let d = obj[key] as? [String: Any] else { return .unknown }
            let util = jsonNumber(d["utilization"])
            var reset: Date?
            if let s = d["resets_at"] as? String {
                reset = ISO8601DateFormatter.parse(s)
            }
            return UsageWindow(usedFraction: util.map { $0 / 100.0 }, resetsAt: reset)
        }
        return Usage(
            fiveHour: window("five_hour"),
            sevenDay: window("seven_day"),
            resetsAvailable: nil,
            fetchedAt: Date()
        )
    }

    // MARK: Gemini

    /// Ordinary Gemini subscription quota has no supported unattended integration.
    /// Never reads credentials, refreshes OAuth, or sends backend requests, including on retry.
    /// The optional coordinator exists only for isolated no-request compatibility tests.
    static func fetchGemini(
        _ account: Account, coordinator: GeminiAuthCoordinator? = nil
    ) async throws -> Usage {
        throw GoogleUsageError.subscriptionUnavailable
    }

    /// Parse `v1internal:loadCodeAssist` project ID and subscription tier without fabricating values.
    static func parseGeminiCodeAssist(_ obj: [String: Any]) -> (projectID: String?, plan: PlanTier)
    {
        let projectID: String?
        if let raw = obj["cloudaicompanionProject"] as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            projectID = trimmed.isEmpty ? nil : trimmed
        } else if let dict = obj["cloudaicompanionProject"] as? [String: Any],
            let raw = dict["id"] as? String
        {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            projectID = trimmed.isEmpty ? nil : trimmed
        } else {
            projectID = nil
        }

        let paidTier = obj["paidTier"] as? [String: Any]
        let currentTier = obj["currentTier"] as? [String: Any]
        let candidates = [
            paidTier?["id"] as? String,
            paidTier?["name"] as? String,
            currentTier?["id"] as? String,
            currentTier?["name"] as? String,
        ]
        var plan = PlanTier.unknown
        for candidate in candidates {
            let parsed = PlanTier.parse(candidate)
            if parsed != .unknown {
                plan = parsed
                break
            }
        }
        return (projectID, plan)
    }

    /// Parse `v1internal:retrieveUserQuota` buckets into Pro (`fiveHour`) and Flash (`sevenDay`) windows.
    ///
    /// When multiple models map to the same family (e.g. `gemini-2.5-pro` and `gemini-3-pro-preview`),
    /// the most constrained bucket (lowest `remainingFraction`, breaking ties by earliest `resetTime`)
    /// is chosen so exhaustion is never hidden. Missing or non-numeric buckets remain unknown.
    static func parseGemini(
        _ obj: [String: Any],
        discoveredPlan: PlanTier? = nil
    ) -> Usage {
        let buckets = obj["buckets"] as? [[String: Any]] ?? []

        struct Candidate {
            let remaining: Double
            let resetsAt: Date?
        }

        func pickMoreConstrained(_ existing: Candidate?, _ incoming: Candidate) -> Candidate {
            guard let existing else { return incoming }
            if incoming.remaining < existing.remaining { return incoming }
            if incoming.remaining > existing.remaining { return existing }
            switch (existing.resetsAt, incoming.resetsAt) {
            case (.some(let a), .some(let b)): return b < a ? incoming : existing
            case (.none, .some): return incoming
            default: return existing
            }
        }

        var proCandidate: Candidate?
        var flashCandidate: Candidate?
        var fallbackCandidate: Candidate?

        for bucket in buckets {
            guard let rawRemaining = jsonNumber(bucket["remainingFraction"]) else { continue }
            let remaining = min(1.0, max(0.0, rawRemaining))
            let resetsAt = (bucket["resetTime"] as? String).flatMap(ISO8601DateFormatter.parse)
            let candidate = Candidate(remaining: remaining, resetsAt: resetsAt)
            let modelID = (bucket["modelId"] as? String ?? "").lowercased()

            if modelID.contains("pro") {
                proCandidate = pickMoreConstrained(proCandidate, candidate)
            } else if modelID.contains("flash") {
                flashCandidate = pickMoreConstrained(flashCandidate, candidate)
            } else {
                fallbackCandidate = pickMoreConstrained(fallbackCandidate, candidate)
            }
        }

        if proCandidate == nil && flashCandidate == nil {
            proCandidate = fallbackCandidate
        }

        func window(from candidate: Candidate?) -> UsageWindow {
            guard let candidate else { return .unknown }
            return UsageWindow(
                usedFraction: 1.0 - candidate.remaining,
                resetsAt: candidate.resetsAt
            )
        }

        return Usage(
            fiveHour: window(from: proCandidate),
            sevenDay: window(from: flashCandidate),
            resetsAvailable: nil,
            fetchedAt: Date(),
            discoveredPlan: discoveredPlan == .unknown ? nil : discoveredPlan
        )
    }

    // MARK: Antigravity (agy)

    /// Query the official CLI, then accept a new trusted statusLine sample or the identical
    /// fresh sample explicitly acknowledged in this process. Disk-cache equality is insufficient.
    /// Unbound CLI results never inherit identity from a saved account or active marker.
    static func fetchAntigravity(
        _ account: Account, store: AntigravityUsageStore = .shared,
        coordinator: AntigravityUsageCoordinator = .shared, acceptedSample: Usage? = nil
    ) async throws -> Usage {
        try await coordinator.fetch(for: account, store: store, acceptedSample: acceptedSample)
    }

    /// Decode supported statusLine model pools without inferred windows or cross-pool aggregation.
    /// Empty/invalid quota has no successful timestamp; legacy timestamps remain visibly untrusted.
    static func parseAntigravityQuota(_ snapshot: AntigravityUsageSnapshot) -> Usage {
        AntigravityUsageParser.parseSnapshot(snapshot)
    }

    // MARK: Helpers

    private static func decodeJSON(_ data: Data) throws -> [String: Any] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw FetchError.decode }
        return obj
    }

    /// Read a finite JSON number without treating JSON booleans as 0/1 values.
    private static func jsonNumber(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let result = number.doubleValue
        return result.isFinite ? result : nil
    }
}

extension ISO8601DateFormatter {
    /// Parse an ISO-8601 timestamp with or without fractional seconds.
    static func parse(_ s: String) -> Date? {
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: s) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: s)
    }
}

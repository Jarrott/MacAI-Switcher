import Foundation

/// Safe, localized failure categories; provider bodies and credentials never enter UI errors.
enum ClaudeAuthError: Error {
    case missingCredentials
    case loginRequired
    /// Terminal usage failure bound to the account and credential used by the final HTTP request.
    /// Only a digest is retained; neither token material nor this context is displayed or persisted.
    case loginRequiredForRequest(accountID: UUID, credentialFingerprint: String)
    case network
    case refreshHTTP(Int)
    case waitingForCLI
    case permissionDenied
    case rateLimited(Date)
    case usageHTTP(Int)
    case usageUnavailable
    case invalidUsageResponse
    case invalidResponse
    case persistence
    case credentialChanged

    /// Resolve the failure in the selected application language on the UI actor.
    @MainActor var displayMessage: String {
        switch self {
        case .refreshHTTP(let status):
            return String(format: appLocalized("claude.auth.refresh_http"), status)
        case .missingCredentials: return appLocalized("claude.auth.missing")
        case .loginRequired, .loginRequiredForRequest:
            return appLocalized("claude.auth.login_required")
        case .waitingForCLI: return appLocalized("claude.auth.waiting_for_cli")
        case .permissionDenied: return appLocalized("claude.auth.permission_denied")
        case .usageHTTP(let status):
            return String(format: appLocalized("claude.usage.http"), status)
        case .usageUnavailable: return appLocalized("claude.usage.unavailable")
        case .invalidUsageResponse: return appLocalized("claude.usage.invalid_response")
        case .rateLimited(let retryAt):
            // Stored as text when the 429 arrives, so it must stay absolute (a relative
            // "in 2 minutes" would go stale); the date is only noise when it is today.
            let formatter = DateFormatter()
            formatter.locale = LocalizationManager.shared.locale
            formatter.dateStyle = Calendar.current.isDateInToday(retryAt) ? .none : .short
            formatter.timeStyle = .short
            return String(
                format: appLocalized("claude.auth.rate_limited"), formatter.string(from: retryAt))
        case .network: return appLocalized("claude.auth.network")
        case .invalidResponse: return appLocalized("claude.auth.invalid_response")
        case .persistence: return appLocalized("claude.auth.persistence")
        case .credentialChanged: return appLocalized("claude.auth.changed")
        }
    }
}

/// Claude-only OAuth exchange. Injectable transport keeps tests off real accounts and networks.
enum ClaudeOAuthService {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()

    /// Send one request without exposing transport diagnostics containing credential material.
    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else {
                throw ClaudeAuthError.invalidResponse
            }
            return (data, response)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as ClaudeAuthError {
            throw error
        } catch {
            throw ClaudeAuthError.network
        }
    }

    /// Convert a 429 Retry-After delta/date to a deadline relative to `now`.
    /// Valid zero/normal delays are preserved; missing/invalid values use one normal poll interval.
    /// Clamp future waits to 24 hours before Date arithmetic to avoid unbounded stalls/overflow.
    /// This is local robustness policy, not an HTTP rule or provider TTL; no I/O or retries occur here.
    static func retryDate(_ response: HTTPURLResponse, now: Date) -> Date {
        let maximumDelay: TimeInterval = 86_400
        if let value = response.value(forHTTPHeaderField: "Retry-After") {
            if let seconds = Double(value), seconds.isFinite, seconds >= 0 {
                return now.addingTimeInterval(min(seconds, maximumDelay))
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: value), date > now {
                return min(date, now.addingTimeInterval(maximumDelay))
            }
        }
        return now.addingTimeInterval(300)
    }

    private struct RefreshRequest: Encodable {
        let grantType = "refresh_token"
        let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
        let refreshToken: String

        enum CodingKeys: String, CodingKey {
            case grantType = "grant_type"
            case clientID = "client_id"
            case refreshToken = "refresh_token"
        }
    }

    private struct RefreshResponse: Decodable {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: Double?
        let expiresAt: Double?
        let scope: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
            case expiresAt = "expires_at"
            case scope
        }
    }

    /// Low-level OAuth exchange retained for isolated contract tests; shared-login usage never calls it.
    /// - Parameters: `auth` is the latest verified credential; `now` supplies the receipt time;
    ///   `transport` sends the HTTP request. Clock/transport overrides isolate expiry tests.
    /// - Returns: Rotated tokens, scopes and expiry; omitted expiry becomes unknown, never stale.
    /// - Throws: A sanitized authentication, HTTP, transport or response error.
    /// - Side effects: Rotates server-side tokens; the caller must durably save the result.
    static func refresh(
        auth: ClaudeAuth, now: @Sendable () -> Date = { Date() }, transport: Transport = send
    ) async throws -> ClaudeAuth {
        guard let token = auth.oauth?.refreshToken, !token.isEmpty else {
            throw ClaudeAuthError.loginRequired
        }
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(RefreshRequest(refreshToken: token))
        let (data, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode) else {
            struct Failure: Decodable { let error: String? }
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            if response.statusCode == 401
                || (response.statusCode == 400 && failure?.error == "invalid_grant")
            {
                throw ClaudeAuthError.loginRequired
            }
            throw ClaudeAuthError.refreshHTTP(response.statusCode)
        }
        guard let result = try? JSONDecoder().decode(RefreshResponse.self, from: data),
            !result.accessToken.isEmpty,
            result.refreshToken?.isEmpty != true
        else { throw ClaudeAuthError.invalidResponse }
        var updated = auth
        updated.oauth?.accessToken = result.accessToken
        updated.oauth?.refreshToken = result.refreshToken ?? token
        updated.oauth?.expiresAt = nil
        if let duration = result.expiresIn {
            guard duration.isFinite, duration > 0 else { throw ClaudeAuthError.invalidResponse }
            updated.oauth?.expiresAt = (now().timeIntervalSince1970 + duration) * 1_000
        } else if let expiry = result.expiresAt {
            guard expiry.isFinite, expiry > 0 else { throw ClaudeAuthError.invalidResponse }
            updated.oauth?.expiresAt = expiry > 10_000_000_000 ? expiry : expiry * 1_000
        }
        if let scope = result.scope {
            updated.oauth?.scopes = scope.split(separator: " ").map(String.init)
        }
        return updated
    }
}

/// Coalesces read-only usage requests per Claude snapshot and honors server rate-limit deadlines.
actor ClaudeUsageCoordinator {
    static let shared = ClaudeUsageCoordinator()
    private var requests: [String: Task<Usage, Error>] = [:]
    private var rateLimits: [String: Date] = [:]
    private let operation: @Sendable (Account) async throws -> Usage
    private let now: @Sendable () -> Date

    /// Inject the complete operation for deterministic concurrency tests; production uses HTTP/storage.
    init(
        operation: @escaping @Sendable (Account) async throws -> Usage = {
            try await UsageService.fetchClaude($0)
        },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.operation = operation
        self.now = now
    }

    /// Fetch once per managed snapshot; overlapping callers share persistence and failures.
    /// Completed tasks are removed so a later refresh can retry transient failures.
    /// A 429 deadline blocks both automatic and explicit retries until it passes.
    func fetch(for account: Account) async throws -> Usage {
        let key = account.credentialSnapshot ?? account.id.uuidString
        if let request = requests[key] { return try await request.value }
        if let retryAt = rateLimits[key], retryAt > now() {
            throw ClaudeAuthError.rateLimited(retryAt)
        }
        rateLimits.removeValue(forKey: key)
        let request = Task { try await operation(account) }
        requests[key] = request
        defer { requests.removeValue(forKey: key) }
        do {
            return try await request.value
        } catch ClaudeAuthError.rateLimited(let retryAt) {
            rateLimits[key] = retryAt
            throw ClaudeAuthError.rateLimited(retryAt)
        }
    }
}

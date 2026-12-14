# Provider API reference

These endpoints are provider-owned, undocumented backend interfaces and may
change. Callers must handle non-2xx responses, decoding changes, and missing
fields without fabricating values.

## Multi-account menu command boundary

Search, provider scope, detail expansion and locate actions operate only on existing saved
account fields/UUIDs and the separate current-CLI target. They do not call provider APIs,
read credentials, refresh usage or consume reset credits. The explicit Switch action delegates
to the existing `AccountsManager.activate` and observes its actual provider active UUID;
per-provider pending guards suppress duplicate submissions. Existing entry points' actual active
UUID updates reconcile stale menu errors without issuing another provider command; an already-active
menu retry is idempotent. Other UUID errors and pending guards are not cleared by this reconciliation. The existing confirmed reset
flow and manual Refresh All remain unchanged. No endpoint, response, credential, sample,
permission, cache or refresh-frequency contract changed for the menu redesign.

## Local Codex status display

The optional [Codex 0.159.0 display repair](CODEX_STATUS_EMAIL.md) uses the existing
app-server JSON-RPC method `account/read` on the current session's connection.
`refreshToken` is false (the protocol may omit this default). The response's
`account` is nullable; a ChatGPT account exposes `type: "chatgpt"`, nullable
`email`, and `planType`. API-key and Amazon Bedrock accounts have no ChatGPT email.

An `account/updated` notification triggers a bounded three-second read. A missing
email remains unknown; errors/timeouts use the notification's plan-only fallback.
No previous email or AI Switcher selection is used as a substitute. The repair
does not change the upstream API, initiate login, or explicitly refresh tokens.

## Codex / ChatGPT

### Local input suggestions

The optional [input extension](CODEX_INPUT.md) reuses `config/read`, `thread/start`,
`turn/start`, `turn/interrupt` and `thread/unsubscribe` through the connected
app-server. It adds no backend endpoints or response fields. The temporary thread
has `ephemeral: true` and a `prompt_suggestion` feature source; model output follows
the JSON schema `{ "suffix": string }`. Client validation limits the suffix to
120 characters and rejects terminal controls or multiline output. The shared helper
bounds startup/turn execution to 30 seconds and detaches completed/cancelled threads.

### Usage windows

`GET https://chatgpt.com/backend-api/wham/usage`

Headers include bearer authorization, `chatgpt-account-id`, browser-style
request headers, Origin, and Referer. `rate_limit.primary_window` and
`secondary_window` are classified by `limit_window_seconds`:

- `18000`: 5-hour session
- `604800`: 7-day window

When parsing yields no usage value for the 5-hour or the 7-day window, a structure-only
notice is logged (subsystem `com.aiswitcher.app`, category `usage`): which window keys are
present, missing or null, their `limit_window_seconds`, and the JSON kind of `used_percent`
(number, null, missing or other). It never
contains percentages, reset times, account identifiers or credentials, and parsing is
unchanged. View it with
`log show --last 1h --predicate 'subsystem == "com.aiswitcher.app" AND category == "usage"'`.

`used_percent` is stored as a consumed 0...1 fraction. The menu displays the
remaining value (`1 - usedFraction`) and uses the same remainder for bar width.

### Manual reset credits

`GET https://chatgpt.com/backend-api/wham/rate-limit-reset-credits`

Additional headers:

- `openai-beta: codex-1`
- `originator: Codex Desktop`

`available_count` is displayed only when the request succeeds. Missing or failed
responses remain unknown and are never shown as zero.

When present, `credits` rows with `status == "available"` are filtered to exclude
expired entries and sorted by nearest `expires_at`; their `id`, optional `title`,
and expiry are retained so redemption can prefer the earliest-expiring credit.
Redeemed rows are never presented as available.

### Consume one manual reset credit

`POST https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume`

The request uses the same bearer/account headers plus JSON content type and a
body containing a unique `redeem_request_id` UUID. When the credit listing
provided an identifier, the body also sends `credit_id`. The UUID is reused for
the single 401 token-refresh retry and is never reused for a separate user action.

Recognized result codes are `reset`, `already_redeemed`, `nothing_to_reset`,
`no_credit`, and `reset_wrong_provider`. Unknown 2xx bodies fail closed instead
of being treated as success. After every recognized result the app fetches and
persists fresh usage best-effort; a refresh failure retains last-known-good data.
The UI calls this mutation only after a separate destructive confirmation alert
with an explicit Cancel Reset action.

### Token refresh

`POST https://auth.openai.com/oauth/token`

Refresh uses the existing Codex OAuth client ID and a typed JSON request with
`grant_type`, `refresh_token`, `client_id` and `scope`. The response requires a
nonempty `access_token`; omitted `refresh_token`/`id_token` preserve their prior
values and explicitly empty values fail validation. Identity changes fail closed.
HTTP 401, `invalid_grant`, `refresh_token_reused`, `refresh_token_expired` and
`refresh_token_invalidated` become safe login-required errors; provider response
bodies are never shown or logged. Other HTTP, transport and persistence failures
remain distinguishable. Client-facing service error descriptions are English;
the application resolves UI messages through English/Chinese localization.

`CodexAuthCoordinator` is shared by usage and reset redemption. It reconciles
same-account live credentials before requests and after 401, coalesces concurrent
exchanges, and permits one exchange plus one 401 retry per operation. A rejected
refresh token is not replayed in this process until it changes; manual refresh does
not bypass this protection. 403/429 do not cause token exchange. Reset retries keep
the original JSON body and `redeem_request_id`.

`CodexCredentialStore` checks the saved generation before persisting rotated access,
refresh and ID tokens, preserving unknown provider JSON fields. Atomic writes use
0600 permissions. The live file is backed up and updated only if it still holds the
exchanged generation. A snapshot-only `aiSwitcherPreviousCredentialFingerprint`
(SHA-256 of the preceding token bundle) allows a failed live write to be repaired
on the next read or discovery instead of adopting retired tokens. If even the snapshot
write fails, the coordinator retains the exchanged generation in memory and retries
its persistence without another exchange. Restarting before storage recovers loses
that in-memory generation and may require reauthorization. This marker is stripped from
live writes and activation. The file checks detect observed conflicts but cannot
provide a transaction with independently writing CLI processes.

No provider endpoint or public response schema changes. Regression tests inject
HTTP transport and private temporary paths for 401 recovery, token rejection,
concurrent renewal, persistence failure, account isolation, reset idempotency and
same-account reauthorization without deletion.

## Claude

### Usage windows

`GET https://api.anthropic.com/api/oauth/usage`

The `five_hour` and `seven_day` objects provide `utilization` on a 0...100 scale
and ISO-8601 `resets_at` timestamps.

### Account identity

Claude's OAuth credential blob may lack an account identifier, and token rotation
can replace both tokens, so token values are not stable account identifiers. Account identity is read locally from `oauthAccount` in `~/.claude.json`,
which Claude Code maintains: `accountUuid`, `emailAddress`, `displayName` and
`organizationUuid`. The file is read-only to this app and parsed only after its
size or modification date changes.

The record describes whichever login Claude Code last wrote, so it is trusted only
when no managed snapshot already owns the live credential. Resolved identity is
persisted in the owner-only snapshot as `aiSwitcherAccountIdentity` and removed
from every live write, keeping the provider blob byte-shaped as the CLI wrote it.

### Shared login ownership and usage recovery

All current Claude login entries share Claude Code credentials: browser login runs
`claude auth login` without an isolated config directory, Import Current Login reads
its Keychain/fallback, and file import creates a copy rather than a new token chain.
An inactive account or a copied file is **not** proof of exclusive refresh ownership.

`UsageService.fetchClaude` therefore sends usage GETs only. It never calls the OAuth
exchange or writes live Keychain/fallback credentials. A process-local mutex cannot
coordinate with an independently running CLI's token exchange. User-requested account
activation still writes live credentials through the existing Keychain writer.

The app resolves related live credentials before each usage request and rereads them
on 401, with at most one retry if the credential generation changed. Concurrent
requests for a snapshot coalesce. Local access-token expiry alone does not mean the
login expired; a server-accepted token can still return usage. On 401:

- Nonempty refresh material with unknown/future `refreshTokenExpiresAt` means
  **waiting for Claude Code**, not a confirmed revoked login. No refresh POST follows.
- Missing refresh material or an explicitly elapsed refresh lifetime means a
  replacement login is required. This generation is held in memory; the next poll
  checks related live credentials before applying the hold, including manual refresh.
- The optional `expiresAt` and `refreshTokenExpiresAt` metadata use Unix milliseconds.
  No one-day/8-hour/30-day lifetime is invented or extended by the app.

Terminal usage errors carry the managed account UUID and a fingerprint of the
credential actually used by the final failed HTTP request, including the sole
new-generation retry. `loginRequiredForRequest` contains no raw credential. The
manager records the localized error and process-local hold only if both the account
and its current snapshot still match that context. A delayed g2 failure is ignored
after an import has saved g3; the next ordinary refresh can GET g3. It does not cause
a third internal request or clear an unchanged generation's hold. The unbound
`loginRequired` case is retained for legacy low-level helpers and cannot create a
manager hold without request context. No new error/credential state is persisted.

A 403 is a permission failure. A 429 honors `Retry-After` seconds or HTTP-date in the
per-snapshot coordinator. Future waits are capped at 86,400 seconds (24 hours) on
both parsing paths, before adding an extreme numeric value to a Date. This cap is
local robustness policy, not a provider TTL or HTTP requirement. Zero remains valid
under [RFC 9110 §10.2.3](https://www.rfc-editor.org/rfc/rfc9110.html#name-retry-after):
the next poll/manual request may run immediately, but a 429 does not start an
internal retry loop. Normal delays are unchanged; missing, negative, malformed and
non-finite values use the existing 300-second fallback.
Manual refresh shares that deadline. Other HTTP, transport, invalid-schema and
storage failures have separate localized categories. Response bodies and credentials
are never copied into errors. Backoff and login holds are process-local.
After a cold restart, an unchanged ended-login generation may receive one read-only
GET probe; another 401 restores its hold. This is not refresh-token replay (POST=0).
The prior error is not persisted or displayed before that first refresh; the saved
last-success timestamp remains visible. Restart also resets a 429 deadline.

### Snapshot consistency and identity boundary

Related CLI generations are saved atomically into owner-only snapshots, preserving
unknown provider metadata. Missing snapshots never fall back to unrelated live
accounts. An empty live OAuth block cannot replace a usable snapshot.
`aiSwitcherPreviousCredentialFingerprint` identifies one known preceding generation,
not an account. Discovery retains it when observing the same successor via a fallback
file, so a stale Keychain becoming readable cannot overwrite that successor. This
also supports snapshots written by earlier versions after a failed live write.
Usage reads keep the successor without writing back to shared live storage.

Ownership uses token continuity, an owning snapshot, or the existing local recorded
account UUID rule. It never uses display labels or active checkmarks. If both tokens
change with no recorded identity, the app cannot safely merge the new login into an
old row; token-derived IDs may differ. Local profile metadata is not a provider-signed
binding, and arbitrary external writers or unknown older generations are outside the
verified lineage. No cross-process transaction or general account-identity proof is
claimed. The predecessor field records one generation, not a full history.

The old `ClaudeOAuthService.refresh` / `persistRefreshedAuth` helpers remain solely
for isolated compatibility regressions; there is no product caller. Their token
endpoint was `https://platform.claude.com/v1/oauth/token`; the app's usage path no
longer relies on being allowed to exchange Claude Code's client credentials.

### Successful usage and cache semantics

A successful HTTP response must contain at least one supported quota window with
finite numeric `utilization` in 0...100 before it receives a new `fetchedAt`. Actual
zero is valid; an absent/explicitly null other window remains unknown. Explicitly
null quota windows produce `usageUnavailable`, 403 produces `permissionDenied`, and
`{}`, unknown schemas, malformed windows or invalid JSON produce
`invalidUsageResponse`. None erases the previous successful cache or clears its error.
The UI shows last-success time and cached/awaiting-update state in English and Chinese.
Persisted `fetchedAt` uses Swift's default JSON Date encoding (seconds since 2001-01-01),
not Unix seconds.

When Claude Code is idle and the saved access token is rejected, usage can remain
stale until the CLI publishes a usable related replacement or the existing authorized
login/import flow provides one. This safety policy cannot promise autonomous updates
for inactive shared logins. It avoids consuming a refresh generation another process
may already be exchanging. A synthetic strict-rotation server tests that race; it is
not evidence of Anthropic's universal token-rotation or family-revocation behavior.

The usage endpoint remains an undocumented provider backend. The
[official authentication docs](https://code.claude.com/docs/en/authentication)
describe shared credential storage and finite sign-in lifetime, while the
[official login-expired errors](https://code.claude.com/docs/en/errors#login-expired)
distinguish actual server rejection from another Claude process holding a refresh
lock. These do not give this app a supported cross-process refresh protocol.
See [verification and limits](CLAUDE_SESSION_RECOVERY.md).

## Google usage (official channels)

### Ordinary Gemini CLI subscription

Automatic subscription usage is unavailable in this integration. `UsageService.fetchGemini`
returns `GoogleUsageError.subscriptionUnavailable` before credential access or transport.
Automatic refresh, manual refresh, import-triggered refresh and retries cannot send
`loadCodeAssist`, `retrieveUserQuota`, token exchange or another private quota request.
Credential discovery, snapshot import and explicit switching remain supported; existing
login files are retained. Old pure parsers/OAuth helpers are kept only for isolated
compatibility tests and have no product usage caller.

The official [quota guide](https://geminicli.com/docs/resources/quota-and-pricing/#check-usage-and-limits)
provides interactive `/stats model`. The documented headless JSON interface reports
model-turn statistics, not a supported unattended subscription quota command. No suitable
official machine-readable subscription interface was found in the command/headless docs
reviewed on 2026-12-11. The card links to the official guide. API-key quota is a different
product and is never substituted. See [Gemini terms](https://geminicli.com/docs/resources/tos-privacy/).

### Antigravity CLI

The supported [official command](https://antigravity.google/docs/cli/commands/usage/) is
`agy usage --json` (>= 1.5.22). The app checks `--version` with a 3-second deadline,
then executes exactly `["usage", "--json"]` with a 15-second deadline. It uses direct
Direct posix_spawn argv, closed stdin, no TTY, an empty temporary working directory, bounded 1 MiB
in-memory stdout, discarded stderr and a browser-disabled environment. It never runs a
prompt, login, shell command or direct OAuth/backend request. Missing/old/unrecognized
versions fail closed; there is no print-mode fallback. The normal timer remains five
minutes; all accounts and manual calls share one in-flight query and a 60-second minimum
interval after success or failure. No retries occur inside a failed query.

Each spawn atomically creates a dedicated process group (`POSIX_SPAWN_SETPGROUP`, group 0)
and confirms the leader/group ID before permitting negative-PID signals. The leader is
observed with `waitid(...WNOWAIT)` and not reaped until cleanup signals are finished,
preventing PID/group-ID reuse. Normal completion, timeout, overflow and direct query
cancellation send TERM then KILL only to that owned group, with a bounded cleanup wait.
No process-name matching, shared-parent-group signals or user CLI termination is used.
Cancellation of one coalesced observer does not cancel other observers' shared read.

Expected JSON: `status: "SUCCESS"`, `num_turns: 0`, `command.name: "usage"`, and
`command.data.groups[].{name,buckets}`. Supported bindings are:

| Group | Bucket ID | Explicit window |
| --- | --- | --- |
| Gemini Models | gemini-5h | 5h |
| Gemini Models | gemini-weekly | weekly |
| Claude and GPT models | 3p-5h | 5h |
| Claude and GPT models | 3p-weekly | weekly |

`remaining_fraction` must be finite, numeric and within 0...1; optional `reset_time`
is ISO-8601. Disabled buckets are excluded. Duplicate IDs, inconsistent group/window,
malformed known values and non-usage/model-turn output fail closed. Unknown bucket IDs
are ignored; an empty supported set is unavailable. Count-only quotas cannot imply a
percentage. No minimum across pools and no reset-horizon window inference remain.

**Identity boundary:** actual 1.5.29 output contains quota groups but no account identity.
`AccountsManager.currentAntigravityUsage` publishes this response independently from
`accounts` during the production `refreshAll` path. Its report contains validated
`quotas` and `sampledAt`; its optional error and in-flight flag describe the latest
attempt. It has no account ID, is never encoded in persisted account data, and cannot
authorize a switch/import. Empty/error results preserve its previous successful report.
The same coordinator enforces the 60-second minimum interval and shares reads with
saved-account refreshes. Reused results retain their original `sampledAt`. A fresh
manager starts empty; observation age never establishes identity continuity.

Parsed CLI data therefore cannot update any saved account. Neither an active checkmark,
previous cache email nor matching numbers can establish ownership. Successful command
execution is not successful saved-account refresh. The UI retains cache and explains
that account attribution is unavailable; no sign-in switching is attempted.

### Identity-bearing statusLine samples

The separately documented [statusLine contract](https://antigravity.google/docs/cli/statusline/)
includes `email`, `plan_tier`, and `quota` in the same event. Its minimal recorder remains
available as a passive supported source. It accepts the four exact bucket IDs above,
valid numeric fractions and reset metadata. Empty, malformed, disabled-only or unknown-only
quota does not replace the previous sample or `recorded_at`. A valid new sample writes
`recording_version: 2` and Unix-seconds `recorded_at` atomically with mode 0600. Concurrent
recorder processes serialize their read/modify/write with an owner-only `.lock` file.
A known installed AI Switcher hook is upgraded idempotently without changing settings or
its chained command. No new recorder is silently installed.
Recorder parsing/directory/lock/write exceptions are contained before the chained command;
the latter still receives original stdin and retains its stdout and exit-code behavior.
The lock is closed in finally; recording remains locked and atomic rather than bypassing locks.

Menu synchronization, startup/discovery, import and refresh share `AntigravitySamplePolicy`.
They accept a statusLine sample independently of an unbound/failed CLI query only
when its normalized email matches the managed `agy-` ID (and any account email), version
is 2, it has valid quota, time is not in the future, age is <= 15 minutes, and time is
strictly newer than the account last-success time. An old future/legacy/missing baseline
is not a valid ordering barrier: a trusted current event can recover it using the event's
actual timestamp. New account discovery may retain historical metrics, explicitly stale
or unverified; invalid events cannot replace existing usage or clear its error.
After genuine acceptance, an in-memory acknowledgement of the exact Usage lets later
refresh retain success for that identical still-fresh event. Equality to disk cache alone
is insufficient, and acknowledgements do not survive restart. Adoption and account-specific
error clearing happen together; stale/removed-UUID callbacks cannot undo it.
The 15-minute threshold is local freshness policy, not a provider quota window or TTL.

`Usage.googleQuotas` and `googleSource` are additive optional persisted fields. Existing
`fiveHour`/`sevenDay` hold only the corresponding Gemini pool for older readers; all pools
are separately rendered by the new Google card. Legacy hook timestamps remain visible
but explicitly unverified because older recorders could re-stamp stale quota. Plain Gemini
historical values remain stored but are not presented as current subscription measurements.
Older decoders ignore these additive fields; no SQLite migration is required. Deployment
and recovery replace only the app bundle, never account files, Keychain or CLI login data.
The old Claude-r4 executable re-enables private Gemini usage, and Google r1/r2 retain known process/hook
defects; these are recovery materials, not verified compliant fallback releases. If a new
candidate fails and no verified compliant fallback exists, stop that candidate and report
the blocker while preserving data instead of silently restarting old private requests.

## Local menu sizing

The main menu uses a full-strength behind-window native material and adaptive light/dark
mist. Reduce Transparency, increased contrast and unavailable/hidden native surfaces use
an opaque fallback. The single native viewport and gutter are clear above that shared
backing view. This is UI-only and changes no provider API.
`MenuAccountLayout` chooses 584 pt grid or 420 pt single-column content; available widths
below 560 pt use single-column safely. `MenuAccountBrowserState.layout` is transient,
preserves query/scope/UUID on toggling and resets only presentation on reopening.

`CurrentAntigravityUsageView` remains read-only, with an optional internal disclosure
environment override for deterministic native previews (nil in production). It shows
every validated pool/window and unbound status by default;
`GoogleQuotaRows.showsResetTimes` lets the enclosing disclosure present complete
reset metadata without duplicating the quota meters. `GoogleUsageView` accepts the existing
account error for its details, while pending status remains visible. No account mutation,
fetch, credential access, cache write or timestamp change is performed by these controls.
Native disclosure controls and text follow system appearance. This changes no system setting.

`MenuPanelScrollView(content:scrollerStyle:contentWidth:transparentBackground:onSizeChange:)` accepts a local native
scrollbar style (overlay by default). `measuredSize` and its callback include the
actual difference between scroll-view width and clip width; no scrollbar width is
hard-coded. AppKit preference notifications restore the configured local style after
native observers complete, without writing system defaults. Actual style changes
still trigger native tiling and measurement.

`MenuPanelLayout.frame` constrains the requested size to `visibleFrame` on both axes.
The internal `menuPanelContentWidth` SwiftUI environment supplies the available clip
width to the production menu, preserving fonts/rows while remeasuring natural height.
These APIs only affect local layout; provider/credential/usage contracts are unchanged.

## Local runtime persistence

Runtime does not call a provider or expose a new HTTP endpoint. `AppRuntime` reads
an in-memory duration for the menu; `RuntimeTracker` computes unsaved monotonic time;
`RuntimeStore` persists integer milliseconds in local SQLite. See
[DATABASE.md](DATABASE.md) for the internal data contract, migration and rollback.

### Menu visual revision checkpoint

The card presentation changes no service/model API or request cadence. Existing samples drive
wide remaining-only overview rows; Google details retain complementary used/remaining and
full source/sample/reset values. Search reveal, scope and navigation are presentation-only.
The existing UUID recovery reconciliation and pending-provider guard are unchanged.

The shared `MenuQuotaRow` uses `SegmentedUsageBar.segmentFill(fraction:at:)` for exact
14-block remaining values. Its geometry moves reset dates below constrained rows. Grid
account detail is a full-width focused view; it resolves the same UUID and existing actions.
CLI scope/locate and layout controls never issue provider commands.

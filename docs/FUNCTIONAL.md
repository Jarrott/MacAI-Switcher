# Functional specification

## Menu bar

The menu defaults to a 584 pt two-column overview, with a transient toolbar choice for
420 pt grouped single-column browsing. Below 560 pt available width it safely falls back
to the single column. Both share fixed navigation, four equal 37 pt scope tabs, one native
scroll document and fixed Add/Settings/Refresh actions. Natural height is capped at
`min(640, visibleFrame.height - 8)`. Actual native gutter occupancy is measured, never
hard-coded. Font sizes remain readable; no horizontal scrolling or account-count-driven
layout is introduced. See [MULTI_ACCOUNT_MENU.md](MULTI_ACCOUNT_MENU.md).

Opening starts with all saved accounts, no search and no expanded account. Search matches
already available display labels and email; provider scope combines with search and keeps
canonical order. Counts exclude the independent current CLI. Empty storage, no matching
saved account and CLI-only states are distinct. The CLI is visible in All/Gemini scope; its header shortcut clears search and reveals
Gemini scope if needed before scrolling to its real position. It retains all four pool/window readings.

Account title/chevron buttons only expand details (at most one UUID). Only the explicit
**Switch** button invokes activation; true active state remains provider-specific. If an existing Settings/import entry point really activates a formerly
failed UUID, the open or reopened menu clears only that UUID's old failure; unrelated failures
and in-flight provider guards stay intact. An already-active retry issues no activation.
The fixed footer uses short localized Settings text with the full accessible name. Details
resolve the current model by UUID and show full names, plan, used/remaining, reset timestamps,
source/sample information and full errors. Cached errors remain visible in the summary;
unknown quota is never zero. Codex freshness uses the existing `Usage.fetchedAt`.
**Locate current** clears search and scopes to the chosen provider without switching.

Grid Order opens the single-column layout without changing scope or search. Only its trailing grips start a reorder. Search disables reorder; all-provider/no-search allows
provider and account ordering, and a single-provider/no-search scope contains the complete
canonical group so account UUID mapping remains valid. Filter changes cancel drag snapshots.
Account Settings retains accessible movement controls. Saved order is never sorted by quota.

The default header has a title/tools row and provider scope. The search icon or `⌘F` reveals
search in place of the title; a nonempty query remains visible with clear controls.
Projection counts appear only when search or provider scope is active. The navigation menu contains locate-current
and unbound CLI destinations. Small official marks, account names and plans identify cards.
Every window uses a stacked label/14-block/remaining-percent/reset row; narrow cells move
reset dates below, retaining all blocks and the complete percentage. A reset within the next
24 hours shows its 24-hour clock time (14:30); later or already-passed resets show the short
date, and unknown stays `--`. Exact partial fills
are retained (69% = nine full blocks plus 66% of the tenth); unknown and zero differ.
Full freshness/source metadata is in one-action details; cache errors remain visible. Bottom common actions use quiet text/icon controls.
The More menu contains total runtime, Launch at Login (`⌘L`) and Quit (`⌘Q`).
Trial metadata, including near-expiry status, stays visible in the header. Native text input
handles Escape before the menu clear-search/close fallback; Return/Space execute only the
focused control. The hover **Switch account** submenu retains immediate switching semantics
with a bounded native account list and fixed management action; recorded Antigravity rows
remain read-only. Layout is transient and resets to grid on reopen; no persistent UI preference or new provider request policy is introduced.

Runtime is checkpointed to `~/Library/Application Support/AISwitcher/runtime.sqlite`
every 60 seconds and during normal application termination. Each transaction adds
only the unsaved interval; repeated saves do not double-count time. An abnormal exit
retains the latest successful checkpoint (normally losing less than one minute,
assuming the timer runs and storage remains writable). Lock or write failures retain
the pending interval for retry and log a non-sensitive diagnostic. If the database
cannot initially be opened, only the current process interval is available for display
until storage recovers; existing data is never deleted or reset as error recovery.

Older versions kept runtime only in process memory, so previously closed sessions
cannot be reconstructed. Accumulation begins with the first launch of this version.
Preview mode shows zero runtime and neither opens nor modifies the runtime database.
The schema, migration and rollback contract are in [DATABASE.md](DATABASE.md).

The status item uses a monochrome vector switch glyph at an 18-point logical
size. AppKit rasterizes the SVG at the current display scale and applies native
template tinting, avoiding bitmap enlargement on Retina screens.

Codex, Claude, and Gemini are separate CLI providers. One account can be active
for each provider at the same time. Pressing its explicit Switch action replaces only that
provider's live credential; browsing never activates.

Available menu actions are:

- Add Account / Import Current Login (`⌘N`)
- Account Settings
- Launch at Login (`⌘L`)
- Refresh Now (`⌘R`)
- Quit (`⌘Q`)

There are no purchase actions until a real StoreKit product and restore flow are
configured. Placeholder actions must not be presented as working features.

## Account discovery and switching

- Codex reads `~/.codex/auth.json`.
- Gemini supports both **Antigravity CLI (`agy`)** usage recording (via its
  documented `statusLine` hook in `~/.gemini/antigravity-cli/settings.json`,
  recording per-account `email`, `plan_tier`, and 5-hour/7-day Gemini quota into
  `antigravity-usage.json` without touching the keyring) and **Gemini CLI** OAuth
  (`~/.gemini/oauth_creds.json` + `~/.gemini/google_accounts.json`). Activating a
  Gemini CLI snapshot backs up the live credential, writes stripped `oauth_creds.json`
  (`0600`), and updates `google_accounts.json` best-effort; `agy` accounts manage
  login switching via `/logout` in `agy`.
- Claude reads the `Claude Code-credentials` Keychain item, with
  `~/.claude/.credentials.json` as fallback. If several items share that service,
  the one holding a `claudeAiOauth` login is used (current user's account first,
  then newest).
- The current login is snapshotted under Application Support before it becomes a
  managed account.
- Discovery reconciles the live credential with the persisted account and marks
  the matching account active for its provider.
- Startup reconciles and persists the file-backed Codex login before reading the
  Claude Keychain, so a delayed Keychain response cannot suppress the Codex
  active checkmark.
- Startup discovery begins from AppKit's launch-completion lifecycle instead of
  SwiftUI value initialization, ensuring credential reconciliation runs reliably
  for a menu-bar-only application.
- Claude identifiers come from the account UUID Claude Code records in
  `~/.claude.json`, because Claude's credential carries no account identifier and
  can replace both of its tokens during renewal. A token-derived identifier would
  change under an unchanged account and show the same login twice. The switcher only
  reads that file; it never writes it.
- The recorded account is authoritative exactly when Claude Code produced the live
  credential. When a managed snapshot already owns the live tokens, the switcher
  wrote them, and that snapshot's identity and identifier are kept instead — right
  after a switch the CLI's record still names the account it replaced.
- Without a recorded account, identifiers fall back to a deterministic SHA-256
  credential digest. Legacy snapshots created with Swift `hashValue`, and snapshots
  predating identity resolution, are reconciled by credential equality.
- Resolved identity is stored only in the owner-only snapshot, as
  `aiSwitcherAccountIdentity`. It is stripped from every write back to the Keychain
  or the CLI's fallback file.
- The Claude account label is the local part of the recorded email, so two logins
  are distinguishable. It stays "Claude" until an identity resolves, and a resolved
  label is never downgraded back to the placeholder.
- Switching snapshots the live credential before replacing it, so a rotation the CLI
  performed since discovery is not lost with the slot. A live login the switcher does
  not recognize is kept as its own account instead of being discarded.

For Codex shared-server login caching, local terminal integration, identity
verification and safe session recovery, see [CODEX_TERMINALS.md](CODEX_TERMINALS.md).
The active checkmark represents the selected live credential, not proof that an
already-running CLI or background server has reloaded it.
The optional [Codex 0.159.0 email-display repair](CODEX_STATUS_EMAIL.md) restores
the native `/status` email using the session backend's identity. It does not
change the selected credential or synchronize running sessions. Utilities and
newer upstream CLI versions continue to use the official executable.
The optional [input extension](CODEX_INPUT.md) adds a rounded four-sided input frame,
terminal-matched background, balanced padding and AI ghost-text suggestions. Completion uses the current backend in an
isolated temporary thread; Tab accepts text and Enter never implicitly accepts it.

## Add account

- Add Account opens a dedicated utility window and lets the user select Codex or
  Claude.
- The window shows the provider login command (`codex login` or
  `claude auth login`), can copy it, and can open Terminal.
- Sign In with Browser locates the installed provider CLI, runs its official
  OAuth login process without requiring a Terminal window, waits for the browser
  flow to finish, imports the CLI credential, and refreshes usage. Missing CLIs,
  failed launches, cancellations, and missing post-login credentials show
  distinct errors.
- Browser login prepends the resolved CLI directory and common Homebrew/system
  directories to the GUI process PATH. This lets NVM-installed Codex scripts
  resolve their adjacent `node` runtime. Closing the window or choosing Cancel
  terminates the in-flight CLI process.
- Application shutdown terminates every registered browser-login wrapper and its
  direct provider CLI child before exit, preventing orphaned `codex login` or
  `claude auth login` processes.
- Codex browser OAuth runs with a unique owner-only temporary `CODEX_HOME`.
  Closing the browser, cancelling, or a failed CLI exit therefore cannot delete,
  replace, or log out the currently selected Codex account. The staged
  `auth.json` is validated and atomically activated only after OAuth succeeds;
  its temporary directory is removed on success, failure, and cancellation.
- Before OAuth starts, the current live credential is reconciled and securely
  snapshotted. Cancellation, browser closure, CLI failure, or a successful CLI
  exit without a usable new credential restores both the previous live credential
  and its active marker. A different account explicitly selected while OAuth is
  open is never overwritten by rollback.
- Import Current Login validates the provider's live credential, creates an
  owner-only managed snapshot, reconciles duplicates, marks that provider account
  active, and refreshes usage.
- Import Credential File accepts one JSON file, validates it against the selected
  provider, and creates an owner-only managed snapshot without replacing the live
  CLI credential. Invalid, unreadable, or identity-less files show an error.

## Codex login recovery (401)

- Refresh Now and the timer resolve the managed account ID against the live Codex
  credential before using a saved snapshot. A matching CLI token rotation is saved
  automatically; a different account is never used as fallback.
- Expired access tokens are renewed proactively. Each operation exchanges tokens
  at most once and retries a 401 at most once. A 403/429 response does not trigger
  renewal. Concurrent usage and reset requests share an in-flight exchange.
- New tokens must be saved before the retry. Snapshot conflicts and secure-write
  failures are visible errors. A snapshot-only predecessor digest lets a subsequent
  attempt repair a failed live write without reusing the retired refresh token.
  If snapshot storage fails, the exchanged generation is retained in memory for
  another save attempt; restarting before storage recovers can require authorization.
- Definitively rejected refresh tokens are held in memory until the token changes,
  including during manual refresh. Transient failures remain retryable. This state
  is cleared on app restart; it does not change persisted account data.
- The error text directs the user to Add Account. Import Current Login reuses a
  valid current CLI login without another browser flow. Sign In with Browser to
  the **same account** updates its existing UUID, custom name and usage in place.
  No deletion is required, including for an active account. A different login
  remains a separate account.
- Revoked/expired refresh credentials still need valid replacement credentials or
  a new browser authorization. Last successful usage remains visible during failure.
- This recovery uses the existing file-backed Codex store. It does not read Codex
  OS-keyring-only credentials or custom `CODEX_HOME` locations. External CLI writes
  are rechecked but are not part of an atomic cross-process transaction.
- `AISWITCHER_SCENARIO=codex-auth-error` with `AISWITCHER_RENDER` displays synthetic
  error-state previews in English and Chinese without credential access or HTTP.

## Account settings

- Hovering Account Settings immediately opens a submenu containing every managed
  login, grouped under provider headings when more than one provider is present. Each row
  shows the same provider mark as the cards (Codex keeps its dark tile so it stays visible
  in light mode), and each provider's active account shows a checkmark; selecting a row switches that provider credential and
  dismisses the submenu. A short dismissal delay lets the pointer cross from the
  parent row without closing the submenu.
- Clicking Account Settings, or choosing Manage Accounts from its submenu, opens
  the dedicated utility window.
- Native popover dismissal, application focus loss, and menu closure immediately
  cancel delayed hover work and clear the parent-row highlight. Clicking Account
  Settings closes its submenu before the management window opens.
- Account names can be customized; provider discovery updates generated metadata
  without overwriting the custom name.
- Inactive accounts can be activated from the list. Activation replaces only the
  selected provider's live credential.
- Accounts are grouped into draggable provider sections in Account Settings. Users
  can drag account rows within each section, drag provider section headers, or use
  keyboard-accessible up/down section buttons to reorder sections. Reordering
  persists immediately to `accounts.json` and updates the menu bar and submenu.
- Inactive accounts can be removed after confirmation. The active account is
  protected from deletion, and successful removal also deletes its managed
  credential snapshot.
- Usage can be refreshed from the settings window. Empty, refreshing, and error
  states are visible.

## Menu interaction regions

- Only the explicit account Switch button activates; title/chevron controls browse details.
- The 5-hour and 7-day bars, percentages, and reset dates are display-only and do
  not trigger account switching.
- A positive Codex reset-credit count is a separate full-width action row. Its
  default surface is subtle and its hover state uses the same neutral translucent
  light-gray surface as the other interactive rows. Zero or unavailable counts
  remain non-interactive text.
- The first reset-row click never consumes a credit. It opens a strong warning
  naming the account, stating that one credit is consumed immediately and that
  the action cannot be undone. The alert provides destructive Confirm Reset and
  explicit Cancel Reset actions; only confirmation starts the provider request.
- Reset confirmation and result dialogs use independent AppKit alert windows,
  not SwiftUI presentation state attached to the transient `MenuBarExtra` host.
  Cancel, Escape, and alert dismissal therefore close the modal window completely
  and cannot leave an orphaned overlay or trigger redemption.
- Confirmed reset requests are idempotent, coalesce repeated taps, prefer the
  earliest-expiring provider credit, and refresh the account snapshot after a
  recognized outcome. Unknown responses are errors and are never inferred as
  successful. Success, already-redeemed, nothing-to-reset, no-credit, and failure
  outcomes receive distinct user-visible messages.
- Action rows, account titles, and account-submenu rows use a neutral translucent
  light-gray surface while hovered instead of the system accent color. The Account
  Settings row remains highlighted while its account submenu is open.
- One full-strength `NSVisualEffectView` with `.behindWindow` material covers header,
  content, footer and native gutter. Window, material and text alpha stay at 1; an adaptive
  mist and light card surfaces protect readability. No wallpaper is embedded.
- Reduced transparency, increased contrast or an unavailable/hidden window uses an opaque
  adaptive fallback. Offscreen images verify that fallback; controlled Gaussian-blurred
  synthetic backdrops are separately labeled references, not WindowServer evidence.
- Scope selection animates for 160 ms only when Reduce Motion is off. Native Button focus
  and selected accessibility semantics remain; arrow navigation is local to focused tabs.
- Main account titles, usage values, reset metadata, actions and submenu indicators retain
  their existing font sizes and regular weights; no global theme or system settings change.

## Google quota display

Short menus keep their natural size. Tall menus cap at 640 pt or the screen's available
height minus 8 pt. Only the account document scrolls; scope, common actions and search when
expanded stay fixed, while Quit remains reachable in More. Both axes are clamped, including
bottom anchors and external screens. No quota rows or actions are removed.
The menu keeps its local overlay default after AppKit's first preference notification;
it does not write the user's scrollbar preference. Actual legacy scrollbar occupancy,
when present, is added to the panel's requested width. If the screen constrains that
width, menu content reflows to the real clip width and its height is measured again.
Style changes and short/long content transitions retain visible right edges and bottom actions.

The independent **Antigravity · Current CLI** read-only subsection follows the saved
Google accounts, preserving all saved provider/account ordering. If no Google account is
saved, a separate Google section follows the existing providers without creating an account.
The subsection shows
official quota even when the CLI response has no identity and no saved accounts exist.
It always says the account is unconfirmed and unbound to saved accounts. It has no
selection/import controls and is outside account ordering. Its sample belongs only to
the CLI context at query time; subsequent login changes are not inferred or tracked.
All four validated pool/window rows remain visible by default with remaining percentages
and meters. A concise unconfirmed/unbound label and source/sample/pending summary stay
visible. A native keyboard-accessible **Source & time details** disclosure contains complete
**Used X% / Remaining Y%**, full successful sample and reset dates, source, context boundaries
and any detailed error. Saved Google cards similarly keep their pending/confirmed state
visible while moving repeated long explanations into details.
Disclosure indicators match the existing dark surface in both system appearances.
Errors retain the preceding values/time and show awaiting update;
15-minute-old/future samples are also pending. The observation is memory-only and starts
empty on restart. Normal five-minute and manual refreshes share the existing bounded
official reader and 60-second minimum query interval, without changing saved-account
values or timestamps from an identity-less CLI result.

Google cards identify Antigravity versus Gemini CLI explicitly. Antigravity shows each
official Gemini and Claude/GPT pool independently, with its exact 5-hour or weekly window
and remaining percentage/meter by default. Details retain complete **Used X% / Remaining Y%**,
reset date/time and separate sample source/time.
Codex and Claude keep their existing remaining-meter semantics. Missing values stay unknown.
Snapshots older than 15 minutes, future timestamps and old recorder versions are shown as
cached / awaiting update; old hook timestamps are explicitly unverified.

Refresh first uses official `agy usage --json` with coalescing and bounded execution. The
current response (verified with 1.5.29) lacks account identity, so it cannot be assigned
to any saved account. A newer valid version-2 statusLine event with its own matching email
can independently update only that account; otherwise the last values and time remain.
All local entry points apply this trust rule, including opening the menu. Newly accepted
events clear their own usage error immediately; manual/automatic refresh retains success
for the exact acknowledged sample while fresh, without changing its sample time.
Acknowledgements are memory-only. A contaminated future cache cannot block a trusted
current event; invalid incoming records remain pending and never replace existing data.
The app does not log in, switch agy accounts or start inference to fill missing quota.
Ordinary Gemini keeps discovery/import/switching but no longer requests internal quota or
refreshes OAuth for usage. Its card links to the official `/stats model` instructions.
See [the exact source and cache contract](API.md#google-usage-official-channels).

## Usage refresh

- Usage refresh runs once at application launch, every five minutes while the
  application remains active, and only when the user explicitly chooses Refresh
  Now. Opening or reopening the menu is display-only and never starts a request.
- Accounts refresh concurrently, with at most two usage reads in flight per provider;
  the next account of that provider starts as soon as one finishes. Providers never
  wait on each other and every account is still read in every refresh, so a round
  takes about ceil(accounts / 2) request latencies for the largest provider. This
  spreads same-endpoint reads that previously fired all at once and drew 429s.
- Results for removed account UUIDs are ignored, including late errors.
- A failed refresh retains the last successful snapshot and displays an error;
  it does not silently replace unknown values with zero.
- Provider payloads report consumed percentages; the menu displays and fills bars
  with `100 - used_percent`, matching the reference switcher’s remaining quota.
- Remaining-quota bars use compact, partially fillable segments. Each usage window
  is red below 10%, yellow from 10% through 50%, and green above 50%. Unknown
  provider values keep a neutral track and `--%` label instead of becoming zero.
- A window the provider confirms the plan does not have (currently a Codex response with
  only a weekly window) shows "No limit" without a meter. It is neither unknown nor zero.
- Codex access tokens are renewed before expiry and once after HTTP 401.
  Claude shared-login usage follows the read-only policy below. HTTP 403 does not
  trigger refresh-token rotation.

### Claude shared-login recovery

- Browser login, current-login import and file import all use or copy a CLI-owned
  login. None establishes exclusive refresh ownership, including inactive accounts.
- Usage polling reads credentials and performs GETs only. It never exchanges shared
  refresh tokens or writes live credentials. A local mutex cannot protect against an
  external CLI concurrently renewing the same chain.
- Before usage and once after 401, the app adopts a related CLI replacement into its
  snapshot. Existing token continuity/recorded identity rules remain in force; labels
  and active state cannot establish ownership. Missing snapshots and empty live OAuth
  material never authorize using another account's login.
- A saved successor survives stale live discovery, including after restarting with
  fallback storage and then regaining access to an older Keychain value. Same-generation
  discovery preserves its known predecessor. Background reads do not repair live
  storage; user-requested activation retains the existing Keychain write flow.
- A locally elapsed access TTL does not prove login expiry. Usage 401 with a present
  refresh token and unknown/future refresh lifetime shows **waiting for Claude Code**.
  Missing refresh material or a known elapsed login limit shows replacement guidance.
  The latter hold checks related live credentials before blocking, so an externally
  published replacement restores automatic usage without clearing locks or replaying tokens.
- A terminal result belongs to the account and credential generation used by its
  final failed request, including the one permitted retry. The manager ignores that
  result if an import has already saved a different generation, so a delayed old
  401 cannot label or lock the new login. The next normal refresh fetches new usage;
  unchanged rejected generations remain held for both automatic and manual refresh.
- If Claude Code is idle, expired shared access can leave cached usage pending. The app
  cannot promise autonomous renewal of those logins. Actual revocation requires valid
  replacement credentials via the existing authorized import/login flow; no deletion
  or repeated sign-in experiment is needed for diagnosis.
- English and Chinese show permission errors (403), rate limits with retry time (429),
  transport errors, HTTP failures and unknown/no-quota payloads separately. Empty 200
  responses do not become successful readings. Last-success timestamps remain visible
  with **cached / awaiting update** state, and the spinner remains visible with cached data.
- Automatic/manual requests share per-account request coalescing and 429 Retry-After
  deadlines. Future numeric/date delays are capped at 24 hours as a local robustness
  policy, without shortening ordinary delays. Zero allows the next poll or manual
  request with no internal retry loop; missing/invalid/negative/non-finite values
  retain the five-minute fallback. While refresh is running, the existing menu action is disabled and says
  Refreshing; overlapping manager calls join that busy state rather than queueing more work.
- Login holds, 429 backoff and prior errors are memory-only. A cold restart can probe
  the unchanged ended generation with one GET, then hold it again after another 401;
  POST remains zero. Before the first refresh, the previous error is unavailable,
  while the persisted last-success time remains visible. No new database state is added.
- Access and optional refresh expiry use CLI metadata without local extension. Test
  clocks model long sleep gaps and clock skew; no actual 24-hour run is claimed. See
  [session recovery verification](CLAUDE_SESSION_RECOVERY.md) and
  [API semantics](API.md#shared-login-ownership-and-usage-recovery).

### Claude Keychain recovery

Claude's `Claude Code-credentials` item is shared with the installed CLI. Both
its trusted-application ACL and partition ACL must permit `/usr/bin/security`.
On the affected macOS version, native secret updates (including `SecItemUpdate`)
replace the partition with the writer's identity even when the trusted-app list
survives. This is why clicking Always Allow can add the system reader to the
trusted-app list while repeated password prompts continue.

The app now uses the CLI's Apple-signed system tool for reads and writes. A
short-lived metadata-only helper avoids stale legacy Keychain references and
checks that the unique item is unlocked and already authorizes the system
reader. It exits before account discovery, runtime persistence or networking.
Blocked items are not passed to the reader. Commands have a five-second deadline;
a failed access state is not retried until permission metadata changes or the app
restarts. Credential bytes use pipes, never command-line arguments or logs.
Every write is verified by reading back the exact bytes. An external lock or ACL
change between preflight and execution can still fail the command.

Existing affected items require a one-time repair. Inspect only the exact Claude
service/account in its actual Keychain, retain its current partition identifiers,
and append `apple-tool:` with `security set-generic-password-partition-list`.
Use exact `-s`, `-a` and Keychain-path selectors. Omit `-k`: enter the login
Keychain password only in the tool's terminal prompt. Retain the existing
trusted-app list, including `/usr/bin/security`; do not enable all applications,
delete/recreate the credential, or apply a blanket partition change to a whole
Keychain. The fix does not require reading or exporting the OAuth credential.

The app deliberately does not create a missing third-party Keychain item. Run
Claude's browser login once to initialize it. Denied or missing Keychain writes
fail activation without changing the fallback file or active marker. Reopen the
app after repairing permissions if a previous command failure was latched.

Optional system integration check (the login Keychain must already be unlocked):

```bash
swiftc Sources/AISwitcher/Services/ClaudeKeychainStore.swift \
  scripts/verify-claude-keychain.swift -o /tmp/aiswitcher-verify-keychain
/tmp/aiswitcher-verify-keychain
```

This opt-in check creates and removes one uniquely named **synthetic** item in
the default Keychain, without reading existing credentials. It verifies system
reader access, production writes/readback, preserved partitions, service names
with spaces, missing-item refusal and preflight rejection of the original broken
ACL. Regular `swift test` uses synthetic files and injected credential operations.

# Changelog

## Codex "No limit" 5-hour window; diagnostics removed (2026-12-14)

- Codex plans without a 5-hour limit return only the weekly window. Such a response now
  stores the 5-hour window as "no limit" and the menu shows "No limit" instead of an empty
  `--%` meter. Failed or window-less responses stay unknown; the value never becomes zero.
  Older saved snapshots decode unchanged.
- Remove the temporary Codex window diagnostics: the missing 5-hour window turned out to be
  the plan having no such limit, and the log would have fired on every refresh.

## Menu polish: cached time, Antigravity caption and Codex window diagnostics (2026-12-14)

- Show a cached/updated time from today without its date, matching the rate-limit retry text.
- Drop the per-card "Remaining" caption on compact Antigravity cards; the list header now
  appears in both grid and single-column layouts. Expanded details keep the caption.
- Log a structure-only notice when parsing a Codex usage response yields no value for the
  5-hour or 7-day window, to diagnose accounts whose 5-hour window shows `--%`. The notice
  also reports the JSON kind of `used_percent`, so a present but null value is covered. No values,
  identifiers or credentials are logged; parsing is unchanged.

## Menu polish: remaining-quota header and More tooltip (2026-12-14)

- Replace the lone "Remaining" caption above the account list with an explicit sentence,
  "Percentages show remaining quota", and show "Remaining NN%" when hovering a percentage.
- Add the missing hover tooltip to the More (…) header menu; search, locate and layout
  already had one.
- Unknown percentages intentionally stay `--%` (distinct from `--` and from 0%), as
  documented in the READMEs and locked by tests.

## Menu polish: reset times, errors and account switcher (2026-12-14)

- Show a quota reset within the next 24 hours as its clock time instead of today's date;
  later or passed resets keep the short date.
- Card refresh errors show only the specific message; the redundant, non-clickable
  "Awaiting update · Open details" prefix is removed.
- Show the Claude rate-limit retry time without the date when it is today. It stays an
  absolute time because the message is stored when the 429 arrives.
- Account switcher: group rows under provider headings, use the card provider mark so the
  Codex icon is visible in light mode, and make the divider follow the appearance.

## Usage refresh fan-out cap (2026-12-14)

- Cap usage refresh at two in-flight reads per provider instead of firing every account
  at once; the next account starts when one finishes. Providers stay independent, every
  account is still read each round, and eligibility checks, coalescing, 429 deadlines and
  credential re-verification are unchanged.
- Add a regression proving the per-provider peak, cross-provider parallelism and that
  every account is read exactly once.

## Native frosted dual-layout candidate (2026-12-12, not installed)

- Add adaptive full-strength behind-window material with safe opaque accessibility/hidden-host fallback.
- Add equal native platform tabs and transient 584 pt grid / 420 pt grouped layout controls;
  narrow screens fall back safely and a single account detail occupies the grid's full width.
- Unify every quota window as a stacked 14-block remaining row with precise partial fills,
  full percentages and reset metadata; unknown remains distinct from zero.
- Keep real production callbacks, UUID/pending/recovery guards, saved ordering and independent
  official CLI semantics. CLI appears in All/Gemini; explicit locate reveals that scope.
- Add callback-driven native, segment, scope and material regressions. Hidden previews are
  fallback captures or labeled controlled-blur references, not live WindowServer proof.

## Brand-card visual checkpoint (2026-12-12, not installed)

- Restore company/product headers, 30 pt official artwork, plan capsules and wide separate
  remaining-quota meters. Use quiet explicit switch and fixed toolbar controls.
- Reveal search from its icon or ⌘F, retain active-query clearing, and combine current-account
  and unbound CLI destinations in navigation; remove redundant default counts/rows.
- Keep pending/cache/error distinctions, full detail metadata and Google four-window values.
  Services, models, R1 recovery and command guards are unchanged.
- Compare actual native 1x 600 pt viewports against preserved r5/r2 source renders, with
  related UI/state checks; visual approval and real input verification remain separate.
- Clarify current documentation: Antigravity's four quota rows show remaining by default;
  details retain full used/remaining and source/sample/reset metadata. Search expands via
  its icon or ⌘F and keeps nonempty queries visible.


## Multi-account menu candidate r2 (2026-12-12)

- Resolve only a recovered account's stale menu switch error when its real provider active
  UUID changes through Settings or another existing entry point, on reopen, or on an
  idempotent active-account retry; keep other failures and in-flight provider guards.
- Use short localized Settings labels with the full accessible name in the fixed footer.
- Add real isolated recovery/interleaving tests and callback-driven native panel convergence
  coverage; document host measurement and scroll-task behavior. No credential/service changes.

## Multi-account menu candidate (2026-12-12)

- Adopt a 400 pt compact grouped menu with fixed search/provider scope and common actions,
  one native scrolling document, natural short height and a 640 pt/screen bound.
- Separate UUID-based browsing from explicit per-provider switching; add Locate current,
  an independent CLI scroll shortcut, pending guards and row-local switch failures.
- Preserve remaining/unknown/cache/sample semantics and all four official Google windows;
  show full metadata and confirmed Codex reset actions in one expanded account detail.
- Restrict drag to grips, disable it during search, bound the existing explicit switcher
  submenu and let native text/IME responders consume Escape before clear/close.
- Keep r5 opaque surfaces and native gutter handling. Add real native-host geometry and
  isolated command tests; physical input/AX coverage remains separately blocked under the
  background-only constraint. No service, model, credential or network contract changes.

## Menu readability candidate r5 (2026-12-12)

- Use the existing opaque dark menu fill in both the live main menu and its native
  scrolling viewport, preventing background text from leaking through partial material alpha.
  Keep the existing palette/font sizes and cover legacy scrollbar gutters too.
- Move the independent current CLI observation into the Google section after saved accounts;
  keep all four pool/window readings and a visible unconfirmed/unbound label by default.
- Put full source/sample/reset metadata, context and detailed Google errors in native
  accessible disclosures; keep pending status visible without repeated long orange warnings.
  Match disclosure chevrons to the existing dark surface in either system appearance.
- Preserve provider/account order, account selection, quota semantics, official readers,
  identity isolation and all credential/cache behavior. No account data migration.
- Add native panel/scroll/hosting backdrop-composition, compact-default and disclosure
  remeasurement tests. These use local high-contrast fixtures and controlled disclosure
  state; they are not normal-menu WindowServer capture or hardware-input verification.

## Official Google usage candidate r4 (2026-12-12)

- Keep the first native menu's local overlay style after AppKit's delayed preference
  notification, without changing system scrollbar preferences.
- Measure actual legacy scrollbar occupancy when sizing the panel; reflow menu width
  and remeasure height if the screen constrains it. Preserve full right edges, dates,
  shortcuts and bottom actions across style changes and short/long content.

## Official Google usage candidate r3 (2026-12-12)

- Unify statusLine identity/version/value/age checks across menu, discovery, import and
  refresh. Reject future/stale/legacy updates and recover poisoned future cache with a
  genuinely trusted current event; clear only that account's corresponding usage error.
- Keep exact accepted events successful on subsequent refresh using memory-only
  acknowledgements, without re-stamping cache or trusting arbitrary equal disk values.
- Cap menu placement to the screen visible frame on both axes and scroll tall content;
  short menus keep their natural size and no quota rows or actions are removed.
- Spawn official quota commands in a dedicated process group and clean up resistant
  descendants on normal exit, timeout, overflow and cancellation, without name-based kills.
- Isolate recorder errors from the original chained command; retain locked atomic writes.
  Ignore removed-account callbacks and extract related state/models/fixtures so the
  manager satisfies the 1000-line limit without deleting documentation.

## Official Google usage candidate r2 (2026-12-11)

- Publish identity-less official CLI readings in a separate read-only current-session
  card, with explicit unconfirmed identity, individual pools/windows, used/remaining
  percentages, source and successful sample/reset times. Saved accounts remain isolated.
- Keep this observation in memory only; failed/empty queries retain its previous sample
  and mark it pending. A new process starts without an assumed CLI identity or sample.
- Cover manager refresh, concurrent reads, consecutive contexts, failure/recovery and
  restart. Extend opt-in real-response verification through the manager and bilingual
  offscreen product components without reading real saved accounts.

## Official Google usage candidate (2026-12-11)

- Stop all ordinary Gemini subscription usage requests to private Google services,
  including OAuth refresh/fallback; preserve account discovery, import and switching.
  Link to official `/stats model` guidance and keep API-key quota separate.
- Query official `agy usage --json` with safe argv, version gate, deadlines, bounded
  output and global coalescing/cooldown. Current 1.5.29 output lacks identity, so
  command success cannot update a saved account. Preserve cache with explicit guidance.
- Render Antigravity model pools/windows independently with used/remaining values,
  source, last-success time, stale/pending state and separate reset timestamps.
- Fix empty/invalid statusLine events re-stamping old quota; version new recordings,
  safely upgrade installed hooks and require newer matching-email samples for recovery.
- Add isolated red/green regressions, optional allowlisted official CLI verification,
  bilingual Google previews and preference-safe offscreen rendering. Claude r4 recovery
  and existing Codex/Claude percentage behavior are retained.

## Unreleased

### Added

- Add Antigravity CLI (`agy`) Gemini usage recording via its documented
  `statusLine` hook in `~/.gemini/antigravity-cli/settings.json` (one-click
  setup from Add Account → Gemini, preserving existing settings and built-in
  status line, recording only sanitized `email`, `plan_tier`, and 5h/7d Gemini
  quota per account with `0600` permissions).
- Add Gemini CLI OAuth provider support: discover, import, snapshot (`0600`),
  activate, and refresh `~/.gemini/oauth_creds.json` accounts (syncing active
  email with `~/.gemini/google_accounts.json` and isolating browser OAuth via
  `GEMINI_CLI_HOME`).
- Fetch Gemini Pro and Flash daily model quota buckets and plan tiers via
  `cloudcode-pa.googleapis.com` (`v1internal:loadCodeAssist` and
  `v1internal:retrieveUserQuota`), with coalesced token refresh resolved from
  local CLI OAuth configuration and synthetic parser/auth regression tests.
- Add persistent drag-and-drop reordering for all accounts (within each provider
  section) and provider sections in both the menu-bar dropdown and Account
  Settings window (with keyboard-accessible section move controls), synced across
  the hover account submenu and persisted in `accounts.json`.

### Fixed

- Bind terminal Claude usage failures to the actual failed request's account and
  credential generation, including its single retry. A delayed old 401 no longer
  locks a valid login imported during that request; unchanged rejections remain held.
- Clarify README recovery: Codex/Gemini CLI renew tokens automatically, while Claude
  usage follows CLI-renewed shared credentials without exchanging their refresh tokens.
- Cap excessive Claude Retry-After numeric/date waits at 24 hours before Date arithmetic,
  preventing extreme headers from stalling usage for years. Keep valid zero and normal
  delays, the existing invalid-header fallback, and process-local backoff/login holds.
  Add manager/coordinator regressions proving capped recovery updates payload/time and clears errors.
- Make Claude usage read shared CLI credentials without exchanging their refresh
  tokens or writing live storage. All current Claude login/import paths share a chain;
  inactive snapshots are not exclusive. A 401 now distinguishes pending CLI renewal
  from known ended/missing refresh credentials, preserving cached readings honestly.
- Recover automatically when related CLI replacements appear, including after a
  prior login hold. Preserve known predecessor metadata across same-generation startup
  discovery so delayed stale Keychain reads cannot roll a saved successor backward.
- Reject empty/unknown successful usage payloads; preserve the last reading and its
  timestamp. Distinguish unavailable quota, permission, rate limit, network and schema
  errors with English/Chinese text, visible cached/busy state and Retry-After backoff.
- Add a separate-process synthetic shared-refresh counterexample and regressions for
  fallback/Keychain recovery, four simulated 8-hour TTLs with CLI publications, restart,
  clock skew, account isolation and cache correctness. These are not live 24-hour tests.

- Recover Codex usage from stale credential snapshots by adopting matching live CLI
  rotations before requests and after 401. Share token exchanges between usage and
  reset redemption; never exchange the old refresh token again after proactive renewal.
- Persist rotated Codex credentials before use, preserve unknown provider fields,
  detect observed credential conflicts, and repair failed live writes from the saved
  rotation. Stop replaying a rejected refresh token until it changes in this process.
- Replace bare Codex 401 errors with English/Chinese recovery guidance. Document and
  test importing or signing in to the same account without deleting its row, custom
  name or cached usage; keep reset retries on the original idempotency key.

- Stop Claude accounts from multiplying and from signing themselves out. Claude's
  credential may lack an account identifier and can replace both tokens on refresh,
  so the switcher's token-derived identifier changed under an unchanged account:
  each rotation produced a new snapshot and a second identical "Claude" row, while
  the stale row kept presenting a retired refresh token every five minutes. Accounts
  are now identified by the account UUID Claude Code records in `~/.claude.json`,
  a rotation performed by the CLI is adopted into the owning snapshot, and a
  credential the provider has rejected is not presented again until it changes.
  Claude rows now show the account's email instead of a generic label.
- Snapshot the live provider credential before a switch overwrites it, so an account
  giving up the slot keeps the generation the CLI rotated to since discovery, and an
  unrecognized live login is kept rather than discarded.

- Restore Claude usage when the Keychain holds several `Claude Code-credentials`
  items. The app now picks the item containing the `claudeAiOauth` login (current
  user's account first, then newest) instead of treating duplicates as unavailable,
  which had left stale snapshot tokens failing to refresh.
- Size the AppKit menu panel from the content measurement reported before it opens,
  instead of a fixed 200-point fallback that clipped the dropdown under the menu bar.

### Changed

- Allow `build-app.sh release` to forward SwiftPM options such as `--scratch-path`
  and `--cache-path` to keep candidate build products and caches in chosen directories.
- Add the synthetic `AISWITCHER_SCENARIO=claude-usage-error` preview for English and
  Chinese renewal/usage recovery messaging.

- Give the optional Codex client a rounded four-sided input border, terminal-matched
  background and balanced padding. Preserve editing behavior and keep AI hints
  clear of the border corners.
- Add opt-out AI draft suggestions through the connected Codex backend, with
  debouncing, cancellation, Tab acceptance and no automatic submission.
- Persist accumulated application runtime in local SQLite instead of resetting the
  menu timer on every launch. Save once per minute and during normal termination;
  application downtime is excluded, and preview rendering leaves saved runtime alone.
- Add a versioned one-row runtime schema, atomic delta updates, storage-failure retries,
  migration/backup guidance and regression tests for restart and crash recovery.
- Rename the menu header to "Total runtime" / "累计运行" in English and Chinese.
- Grouped menu accounts into branded OpenAI/Codex and Anthropic/Claude glass
  sections with official provider artwork, distinct low-opacity accents, compact
  plan badges, and matching icons across the switcher and account windows.
- Added one-click browser OAuth login through the installed Codex or Claude CLI,
  followed by automatic credential import and usage refresh.
- Limited account switching to the account title rows; usage metrics are now
  display-only, while positive reset-credit counts use their own full-width action.
- Added confirmed Codex reset-credit redemption with a neutral translucent hover row,
  irreversible-action warning, explicit Cancel Reset action, idempotent request,
  outcome-specific feedback, and post-result usage refresh.
- Replaced the blurry bitmap-style status item with a custom vector switching
  glyph and Retina-safe AppKit loading, retaining PNG and SF Symbol fallbacks.
- Replaced the Add Account placeholder and unreliable settings selector with
  dedicated SwiftUI windows.
- Added validated import of current Codex/Claude logins and credential JSON
  files, with duplicate reconciliation and usage refresh.
- Use Claude's authentication command (`claude auth login`) instead of opening a
  regular Claude chat session from the Add Account guide.
- Added account rename, activation, refresh, and confirmed removal controls;
  active account credentials are protected from deletion.
- Reworked the menu to a compact 320-point layout with native translucent
  material, reduced overlay opacity, day-first English reset dates, keyboard
  shortcuts, and explicit loading/empty/error states.
- Replaced continuous usage capsules with compact segmented meters and color each
  usage window by remaining quota: red below 10%, yellow through 50%, and green
  above 50%, independent of reset-credit availability.
- Removed non-functional purchase placeholders from the production menu.
- Track active accounts independently for Codex and Claude, including migration
  from the previous single-active-account persistence schema.
- Reconcile Claude accounts with a deterministic SHA-256-derived identifier instead of
  process-randomized Swift `hashValue`.
- Added an Account Settings hover submenu with active checkmarks, immediate
  account switching, and a retained entry to the full management window.
- Refined the shared glass material, cool contrast tint, border/shadow treatment,
  neutral translucent hover states, and typography across account and action rows.
- Increased main/submenu translucency by using a lighter native popover material
  and substantially reducing the dark tint and bottom gradient.
- Reduced the visual-effect layer itself to partial opacity, allowing backdrop
  contours—not only averaged colors—to remain visible through the menu.
- Clear the SwiftUI presentation window backing layer and use native menu
  material, preventing the glass from collapsing the backdrop into a flat
  brown/gray fill.

### Fixed

- Add a version-scoped Codex 0.159.0 client repair for `/status` losing its email
  after a plan-only account notification. Re-read identity from the same backend
  without refreshing tokens; never carry an old email across account changes.
- Route interactive launches to the optional repaired client only when upstream
  is exactly 0.159.0. Preserve utility commands and automatically bypass the
  repair after an upstream version change.
- Add optional zsh integration for Codex local interactive launches, resume and
  fork. Use `--no-daemon` to avoid reusing a shared server's cached old account;
  preserve utility commands, explicit remote connections and CLI exit statuses.
- Document existing-session limits, lock handling, missing empty-session history,
  account-identity verification and shell-integration installation/rollback.

- Prevent repeated Claude Keychain password prompts caused by native credential
  writes rebinding the partition ACL to AI Switcher's ad-hoc code hash. Use the
  same Apple-signed system reader/writer as Claude, preflight permissions in a
  fresh metadata-only process, bound operations, and verify writes by readback.
- Stop retrying an unchanged failed Keychain access state. Fail account activation
  when authoritative Keychain persistence fails instead of treating a fallback
  file write as a successful macOS switch. Leave initial item creation to the CLI.
- Document scoped repair for existing affected items and add synthetic regression
  coverage for activation failure and actual system-tool read/write compatibility.
- Fix Claude renewal using the current `platform.claude.com/v1/oauth/token` endpoint.
- Reconcile newer related Claude CLI credentials before usage/401 retries, coalesce
  overlapping refreshes, and avoid reusing an already-exchanged refresh token.
- Preserve unknown CLI credential metadata, surface snapshot/Keychain write errors,
  and retry failed live writes from the saved rotated credential. Missing snapshots
  no longer fall back to another Claude account's live login.
- Add localized Claude authentication failure categories and isolated regression
  coverage for expiry, retry limits, credential ownership and persistence recovery.
- Replace the reset confirmation's transient SwiftUI alert with a lifecycle-owned
  AppKit modal alert, so Cancel/Escape work reliably and no orphaned overlay
  survives after the menu closes.
- Ensure browser OAuth launched from the menu-bar app can resolve NVM/Homebrew
  runtimes, report actual CLI failures instead of labeling every exit as a user
  cancellation, and terminate the login subprocess when its window closes.
- Make browser OAuth transactional: snapshot the current provider credential
  before login and restore its credential plus active selection whenever the
  browser is closed or the new login does not complete.
- Isolate Codex browser OAuth in a private temporary `CODEX_HOME`; only a
  successfully validated staged credential is committed, so closing the browser
  can no longer clear or log out the currently selected account.
- Restore the active Codex marker before attempting Claude Keychain discovery,
  preventing a delayed Keychain read from leaving all accounts unchecked.
- Start account discovery from AppKit's launch-completion callback so existing
  live credentials reliably repair persisted active-account state after restart.
- Load packaged localization and menu artwork from standard app resources first,
  avoiding SwiftPM bundle enumeration that could hang menu-bar startup.
- Terminate registered browser-login wrappers and their provider CLI children on
  cancellation and app shutdown, preventing orphaned login processes.
- Clear Account Settings hover, delayed-dismissal, and accent-highlight state on
  native popover dismissal, menu closure, and application focus loss.
- Stop treating menu presentation as a refresh trigger; opening the status-item
  panel now displays cached state without issuing provider network requests.
- Reapply transparent window backing after SwiftUI's presentation lifecycle and
  let native menu material own the blur, fixing a compositor mismatch where the
  menu appeared black live but translucent only in screenshots.
- Set glass intensity through AppKit's native visual-effect alpha and reduce the
  remaining tint/gradient overlays, so the live menu preserves backdrop shapes
  instead of becoming an opaque black panel.
- Lower the native menu-material alpha to 30% for a visibly lighter glass panel.
- Reduce that material strength by a further 30%, from 30% to 21%, while keeping
  the existing tint and text-contrast treatment.
- Lower native material strength from 21% to 16% and reduce the remaining tint
  and gradient treatment by 20% for a clearer backdrop.
- Lower native material strength from 16% to 10% and reduce the remaining tint
  and gradient treatment by another 20%.
- Add a monotonic, minute-updating process runtime line to the menu header without
  coupling it to provider refreshes, and reduce menu typography weights for a
  lighter native appearance.
- Standardize all main-menu and account-submenu text plus indicator symbols on
  regular font weight; no usage, title, reset, or action row remains bold.
- Display remaining Codex/Claude quota (`100 - used`) instead of incorrectly
  presenting the provider's consumed percentage as available capacity.
- Prefer the email local-part for Codex account labels and repair existing saved
  labels, matching the reference switcher's account names.
- Fetch Codex manual reset credits from the dedicated backend endpoint.
- Preserve an unknown reset-credit count instead of reporting it as zero and
  incorrectly coloring the usage bar red.
- Fail closed on unknown reset-redemption responses and reuse the same UUID only
  for the single OAuth-refresh retry, preventing duplicate credit consumption.
- Clamp invalid provider percentages before display.
- Preserve and display per-account refresh failures instead of silently ignoring
  them.
- Refresh and persist expired Claude OAuth credentials.
- Import both Codex and Claude credentials from the Add Account flow.
- Restrict generated credential snapshots and fallbacks to owner-only file
  permissions.
- Reject persisted snapshot paths that escape the app-managed credential
  directories before reading, activating, overwriting, or deleting them.
- Derive Codex snapshot filenames from a SHA-256 digest so account identifiers
  cannot inject path components.

### Documentation and tests

- Reorganize the English README around setup and everyday account management,
  add a matching Simplified Chinese guide, and document supported credential
  stores, local data, troubleshooting, development checks, and optional extensions.
- Added project-level development instructions, functional/API documentation,
  and parser tests for Codex and Claude usage payloads.

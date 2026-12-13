# Claude shared-login recovery verification

## Baseline and source identity

The main checkout and isolated child started clean at
`d8510d665f5ae3b0801c998ba44244a1b89ccb89`; there were no dirty source files to copy.
That revision already included OAuth renewal, CLI rotation adoption, per-snapshot
coalescing, atomic snapshots and a rejection latch. Those existing mechanisms did
not coordinate with an independent Claude process.

Candidate r1 remains frozen separately: patch SHA-256
`fe9177059f385660220fa11cc12b0ebaa79dd617907d238f1bc04573b09c43c6`.
Its original 17-file manifest, red logs, 113-test result, bundle and archive are not
replaced by r2. R2 changes the product policy: shared CLI chains are observed rather
than renewed by usage polling. It also addresses independent empty-payload and
fallback/Keychain recovery findings. Historical r1 tests expecting app-driven renewal
remain historical evidence, not r2 acceptance criteria.

Candidate r2 is frozen at patch SHA-256
`0f5aa62aa8fdb86601d6b678bceca1b6d7c583041fb05b3065a4accd08d287d5`.
R3 changes only excessive Retry-After deadline handling, its regressions and directly
related documentation. GET-only usage, no background live writes, identity boundaries
and the persistence schema are unchanged.

A separate read-only installation audit identified the running app under the main
checkout, with executable SHA-256
`415e7ecf002ab24510c52ee669984eb512961ffe4df99bdedf7600d64ffd05f5`.
It reports 1.0 (1), as do the candidates, but has no trustworthy source-to-binary
binding. File modification dates do not prove which fixes it contains. The existing
older backup executable has a different SHA and is not a backup of that running
binary. Archive the actual current app before any later approved installation.
This task does not install, stop the app, sign out, or modify real credentials.

## Falsifiable hypotheses

| Hypothesis | Prediction and result |
| --- | --- |
| Stale live storage overwrites a durable successor | Discovering an old live credential after a denied write would roll back the snapshot. Original red tests and independent R1 confirmed this; the predecessor match now preserves the successor. Independent C1 further showed same-generation fallback discovery erased that marker; the new regression fails six assertions before the fix, and now passes for both legacy saved rotations and passive CLI adoption. |
| Login rejection prevents observing CLI replacements | A timer run after an external same-account replacement would make zero usage requests if the latch ran before storage resolution. Independent R2 confirmed this. The latch now checks related live storage first; an external replacement restores usage automatically. |
| App-only coalescing cannot protect a shared refresh chain | A separate synthetic process that has acquired a new generation but not published it would be raced by an app refresh POST. The r1 policy failed two assertions; r2 makes only usage GETs, then automatically adopts the published replacement. This is a controlled strict-rotation counterexample, not Anthropic's documented universal rotation policy. |
| Status/schema classification causes false success or permanent expiry | Empty HTTP 200 would erase valid cache and clear the error; the real manager regression failed two assertions and now retains the last successful value/time. Usage 401 alone no longer implies refresh rejection; 403, 429, transport, unavailable quota and unknown schema have distinct states. |
| A fixed one-day expiry is the underlying rule | Moving synthetic time across TTLs while publishing valid CLI generations should fail if the app hard-codes one day. Four 8-hour fixture TTLs pass across recreated storage; no one-day limit was found or lengthened. This does not establish actual provider TTL or real multi-day stability. |

## Reachable safety policy

Browser login invokes the installed `claude auth login` in its shared context.
Import Current Login reads that context; importing a file copies the same credential
chain. None proves exclusive ownership, including inactive accounts. Product usage
therefore never invokes `ClaudeOAuthService.refresh` or `persistRefreshedAuth`; those
legacy helpers remain only for isolated compatibility tests. Background usage does
not write Keychain/fallback, even to repair a known older live copy. Explicit account
switching retains its existing backup/write behavior.

The app reads the current managed credential, performs a usage GET, rereads on 401,
and retries once only if a related generation changed. It stores verified external
updates in the managed snapshot. A prior-generation digest survives same-generation
discovery, preventing a known stale Keychain value from superseding the saved copy.
This is a single known predecessor, not unbounded history or a distributed transaction.

A 401 with refresh material and unknown/future refresh lifetime means waiting for the
CLI, not confirmed revocation. Missing refresh material or explicitly ended refresh
metadata means replacement login guidance. Access-token expiry alone never declares
logout. The latter hold observes related live storage before blocking and is not
bypassed by manual refresh. Neither state exchanges tokens.

When the CLI is idle, waiting can persist. The UI shows the last successful reading's
time and awaiting-update state rather than claiming fresh usage. Unknown identities
are not merged by label/active flag: if both tokens change without a recorded identity,
a token-derived account ID may change. The local CLI profile is not a provider-signed
binding; arbitrary writers and identity-less rotations remain outside the verified
identity chain. Do not weaken account isolation merely to hide duplicate rows.

## Unattended verification

Run from the candidate source root, choosing explicit build/cache directories:

```sh
swift test --filter ClaudeSharedCredentialTests
swift test --filter ClaudeSessionRecoveryTests
swift test --filter 'ClaudeAuthenticationTests|AccountSwitchingTests|UsageParsingTests'
swift format lint --strict --configuration .swift-format --recursive Sources Tests Package.swift
swift test
./build-app.sh release --scratch-path '/path/to/build' --cache-path '/path/to/cache'
```

The final suite includes a separate Python peer process, isolated synthetic files,
mock HTTP and injected clocks. It covers four published CLI generations beyond
fixture TTL, storage recreation, long gaps and a backward clock; per-account request
coalescing/isolation; stale fallback/Keychain generations; network recovery;
401/missing/expired/unknown refresh metadata; 403/429/5xx; Retry-After seconds and
dates; empty/invalid/null/zero quota; cache timestamps and localized state text.
The timestamp encoding regression establishes Swift JSON's 2001 reference epoch.

For UI inspection, run the candidate executable with `AISWITCHER_RENDER` set to a PNG,
`AISWITCHER_SCENARIO=claude-usage-error`, and `AISWITCHER_LANG=en` or `zh-Hans`.
This preview uses synthetic data and exits before normal startup. The existing
refresh menu row is disabled and displays Refreshing while a manager request is
running; a second click does not silently offer an apparently idle retry control.

R2 evidence is stored outside the checkout under the separate `claude-session-fix-r2`
build directory: red/green logs, final all-tests and format/build output, bilingual
previews, base-to-r2 and r1-to-r2 patches, complete source-input/package manifests,
Mach-O UUID and archive SHA. Original r1 artifacts stay in `claude-session-fix`.

## R3 bounded Retry-After and accepted restart boundaries

Independent r2 QA reported 19 cases: 16 passed, 3 failed with 12 assertions. Those
original reports, tests and red logs remain unchanged; they are not relabeled green.
The coordinator resolved their acceptance expectations as follows:

- **B1 accepted boundary:** unchanged ended-login generations stay held within one
  process. Each cold restart may issue one read-only GET probe; a new 401 restores
  the hold. No refresh POST occurs. Holds, 429 deadlines and error text are not
  persisted. Before the first refresh the previous error is unavailable; the stored
  last-success timestamp still identifies the age of the cache.
- **B2a accepted zero behavior:** [RFC 9110 §10.2.3](https://www.rfc-editor.org/rfc/rfc9110.html#name-retry-after)
  permits zero delay. The old QA expectation that zero must wait 300 seconds was a
  proposed local policy, not an HTTP violation or the accepted product requirement.
  Zero allows the next manual/poll request; the 429 path has no internal retry loop,
  and the ordinary timer still uses its existing interval.
- **B2b fixed:** both extreme finite numeric delays and far-future parsed HTTP dates
  are capped at `now + 86_400` seconds. This 24-hour ceiling is product robustness
  policy, not a supplier TTL or HTTP maximum. Numeric values are clamped before Date
  arithmetic. Zero, 120 seconds, HTTP-date +180 seconds and ordinary waits retain
  their meanings; missing/negative/invalid/non-finite headers keep the 300-second fallback.

New r3 tests on frozen r2 product code produce 24 assertion failures across the cap
and parsing matrix; the zero/no-loop control already passes. After the fix, the same
tests require automatic and manual entry points to make no extra GET before the cap,
then obtain a different payload and new `fetchedAt`, clearing the error after the cap.
They also check the maximum finite Double without constructing an unbounded Date.
These new expectations are reported separately from the original QA's 12 failures.

R3 full/delta patches, complete source-input/package manifests, red/green logs and
candidate archive binding are stored separately under `claude-session-fix-r3`.
The new red test source can be copied over the same test file in an isolated frozen
r2 export and run with the filter recorded in `red-provenance.json`. R1/r2 evidence
is not overwritten. Real-account behavior and actual elapsed 24 hours remain untested.

## R4 request-generation ownership (AR-1)

R3 remains frozen at patch SHA-256
`3acae752fb7914551e4e892539c42d30fb104f71f561456cc6409c67663739bc`.
The independent auth review found a reachable import race: g1 receives 401 and
retries once with g2; while g2 is awaiting its response, importing g3 updates the
managed snapshot. The old unbound terminal error then read that current snapshot
and incorrectly held g3, which had never been requested. The original fixture on
fixed r3 fails four assertions; omitting only the import is a passing control.

R4 carries the account UUID and final request's credential fingerprint in the
terminal result. The manager records it only while that same account/snapshot
generation remains current, using the failed fingerprint rather than a newly read
generation as the rejection key. Stale failures do not overwrite the imported
login's error state. The next refresh can obtain g3's 90% used reading, new success
time and cleared error; no third internal request or unconditional unlock is added.

Long-term regressions cover the import race, no-import control, g2 staying held when
no replacement exists, and healthy/unknown/unrelated-account isolation through real
manager/store/coordinator/usage entry points. All manager fixtures explicitly inject
each provider's isolated storage; a shared test-only factory supplies missing fixture
stores without touching real defaults. This changes no product storage architecture.
The README's general automatic-renewal claim is narrowed to match the existing
Claude read-only policy. Retry-After, B1/B2a, UI and persisted schemas are unchanged.

R4 red/green logs, complete/delta patches, source-input and package manifests are
stored under `claude-session-fix-r4`; independent originals and r1/r2/r3 artifacts
remain unchanged. The first long-term test build's missing temporary-directory
binding is recorded separately as a fixture compile error, not a product red case.
No real credential, account, sleep/wake or continuous 24-hour validation is claimed.

## Current authority and runtime limits

The [official authentication documentation](https://code.claude.com/docs/en/authentication)
describes credential storage and a separate finite sign-in lifetime that ordinary
usage does not extend. The [official login-expired errors](https://code.claude.com/docs/en/errors#login-expired)
distinguish actual rejection from refresh-lock contention. Neither establishes a
fixed universal 8-hour/30-day lifetime or a third-party shared-refresh protocol.
The [Orca v1.4.305 usage implementation](https://raw.githubusercontent.com/stablyai/orca/v1.4.305/src/main/rate-limits/providers/claude/claude-active-usage-fetch.ts)
is a comparison for observing CLI-owned credentials, not evidence of AI Switcher's
installed runtime or a provider guarantee. The usage endpoint remains undocumented.

**All cross-period results are simulations, not a real 24-hour authenticated run.**
No real provider request, sleep/wake test, OAuth exchange, or Keychain payload was
captured for this fix. The installed app's actual failure chain remains unproven;
the verified defects and safety policy must not be reported as a traced live incident.
Real sustained behavior requires a later approved candidate rollout using the normal
product login, recording only non-sensitive version/time/status metadata.

If existing valid related credentials appear, automatic polling adopts them. For a
revoked or ended login, use the existing authorized login/import flow. Rollback means
restoring the archived prior app binary, never old credential snapshots that might
contain superseded tokens. Preserve this child and its patches until integration
review has accepted the result; do not clean the main tree or delete unmerged work.

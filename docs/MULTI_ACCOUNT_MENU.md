# Multi-account menu contract

The frosted native candidate uses a 584 pt two-column overview and an explicit 420 pt
single-column choice, with automatic single-column fallback below 560 pt available width.
Both share fixed controls, equal 37 pt All/Codex/Claude/Gemini tabs and one native document.
The available screen still bounds natural height to `min(640, visibleFrame.height - 8)`;
measured native gutter occupancy is added without hard-coding its width.

Small official marks, account names, plans and real current markers establish hierarchy.
Five-hour/seven-day quota windows are stacked, each with fourteen rounded blocks, exact
partial fill, full remaining percentage and optional short reset (clock time within the
next 24 hours, otherwise date). Narrow cells move only
the reset below first. Zero remains distinct from unknown. Search is revealed by its icon
or ⌘F; active queries stay visible. Trial and errors are always visible when applicable.
A full-strength behind-window material covers all chrome and gutter. Opaque adaptive
fallback protects Reduce Transparency/increased contrast and hidden/unavailable surfaces.

## State and commands

| Action | Presentation state | Provider/persistence effect |
| --- | --- | --- |
| Open/reopen | Grid (or narrow single), All scope, empty query, no detail | Existing open-time Google synchronization only |
| Search/scope | Filter existing public labels/email; cancel drag; reset result position | None |
| Title/chevron | Toggle one account UUID; full-width grid detail or single-column inline detail reads current model | None |
| Locate current | Clear query, select provider, scroll to real active UUID | None |
| Current CLI | Clear query, reveal All/Gemini and scroll to separate target | None |
| Layout / Order | Preserve scope/query/UUID; Order opens single-column grips | None |
| Switch | Pending guard per provider; error retained on failure | Existing `activate`; checkmark follows actual active UUID |
| Drag grip | Full group mapping only; disabled during search | Existing reorder API, never quota sort |
| Reset credit | Existing explicit detail confirmation | Existing confirmed reset API only |
| Refresh | Existing busy/disabled state | Existing Refresh All; no single-account retry API |

Deletion clears the expanded UUID and its error; rename/refresh/reorder preserve surviving
identity. Filter-hidden details close. Actual provider-active UUID changes, including recovery
through Settings, resolve only that account's old menu switch failure. A reopened menu reconciles
current active slots; an already-active switch retry performs the same targeted cleanup without
issuing activation. Other UUID failures and all pending provider guards remain intact.
No transient browser preference is persisted.
Unknown usage remains unknown. Codex/Claude summaries explicitly show remaining capacity;
full details retain available used/remaining/reset values. Successful sample timestamps remain in one-action details; current CLI keeps its compact
source/sample status. Cached/pending/errors
remain explicit. Google default rows also say remaining; details retain both percentages.
Freshness uses existing samples.
Ordinary Gemini unavailable usage stays separate from verified bound Antigravity four-bucket
samples and the independent unbound official CLI. The CLI is not counted, reordered or switched.

More contains runtime (minute updates), Launch at Login and Quit. Trial information stays
visible; near expiry is highlighted. Native TextField/Button controls retain responder
semantics. `⌘N/R/L/Q` retain their existing commands and `⌘F` reveals and focuses search. No double-click,
percentage-click or selected-row Return switching exists. Escape follows native text/IME and
local controls first, then clears search or closes. No global keyboard interceptor is installed.
The hover submenu is explicitly titled Switch account; its bounded native list preserves
immediate switching semantics, with Antigravity recorded rows disabled and explained.

## Verification and limitations

- Pure presentation/command tests cover stable ordering, browsing without file writes,
  UUID reconciliation, actual isolated activation success/failure and pending duplicate suppression.
- Callback-driven native tests resize the panel only through the production host's size callback
  after initial placement. They check a 350 ms settling interval plus 150 ms stable observation,
  callback/document growth, filter/detail long-short transitions and both initial scrollbar styles.
  The separate older forced-layout helper remains geometry coverage, not convergence evidence.
- Native hidden hosts exercise 0/2/4/12/30, one provider with 30, mixed Google records, long
  bilingual labels, no match, CLI-only, cached/unknown/error/loading and detail state.
- Geometry covers 600/1014 pt screen heights, 300 pt constrained screen width, overlay/legacy
  scrollbars, first preference notification, short/long transitions, negative screen coordinates,
  fixed controls, complete right edge, bottom reachability and one central scroll document.
- The previous whole-menu scrolling tests now measure fixed chrome plus the inner viewport;
  their native gutter, clipping, opacity and Google disclosure guards remain. Full-document
  captures are not presented as viewport evidence. Snapshot data is synthetic.
- Controlled state and command invocation are **not physical input tests**. Earlier hidden
  non-key hosts did not accept product or standard-control injected events; AX exposed only
  the host group. This candidate does not repeat that ineffective route or activate/order
  a window, take global mouse/keyboard control, or change permissions to bypass the constraint.
  Actual key/IME/AX presses, grip dragging and user-visible first opening remain pending a
  permitted foreground review. Standard controls and stable accessibility identifiers make
  that follow-up possible; they do not establish that it already passed.

No backend, credential, model, cache, sampling cadence or authentication contract changes.
No new dependency, persistent UI setting or installed-app modification is required by this layout.

## Visual checkpoint scope

Native 1x bitmap captures use the real SwiftUI/AppKit viewport and synthetic accounts.
The old r5 and rejected r2 are rendered from preserved full source archives with the same
four-account fixture, locale, 600 pt screen bound and point-to-pixel scale; widths remain
those of each version. The comparison page does not stretch them to equal widths.
This isolated candidate is not an installed release or aesthetic approval.
Only active tab selection animates (160 ms, disabled with Reduce Motion); no layout or
continuous decorative animation is added. Hidden native hosts cannot verify real
WindowServer blur or physical input. Controlled blurred synthetic reference images use
the production foreground, are clearly labeled, and do not ship a wallpaper in the app.

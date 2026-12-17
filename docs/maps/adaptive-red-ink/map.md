# Adaptive red ink · Review a whole design without losing the conversation

**TL;DR** Brainstorm in Excalidraw. Scroll the details in Neovim. Edit or
ask questions where needed. Generate from the settled Markdown alone.
Margin preserves the work. Pi brings feedback back to the right conversation.

    Shipped: bp3 Pitch v0.52.0 · Margin sender v0.4.0 · Snapshots v0.5.0
    Proposed: Margin Diffs and bp3 Pi receiver in parallel · optional Live Canvas
    This is a cross-repo reading guide, not an executable map.json.

## 1. Review index

**TL;DR** Each repo keeps its own plans. References below are relative to the named repo. Live Canvas is not in the required delivery waves.

- bp3: docs/pitches/2026-12-14-pitch/quest.md (landed)
- margin: docs/pitches/2026-12-15-review-snapshots/quest.md (landed)
- margin: docs/pitches/2026-12-15-review-diffs/quest.md
- margin: docs/quests/2026-12-14-notify-pi-on-write/quest.json (landed)
- margin: docs/pitches/2026-12-15-live-canvas/quest.md
- bp3: docs/pitches/2026-12-15-pi-review-receiver/quest.md (proposal; see bp3 docs/maps/adaptive-red-ink/map.json)

## 2. The whole experience

**TL;DR** The manual review works before the automation. Disconnecting Pi
must never cost a drawing or redirect feedback to a different session.

    /pitch in the target repo
       │
       ├─ Excalidraw   brainstorm, try an example, Send
       │       └─ optional Live Canvas keeps the same tab
       │
       ├─ quest.md     full design, TL;DRs and Margin threads
       │       └─ :w   signal the attached Pi session, not approval
       │
       └─ reviewed quest.md + target repo → proposed quest.json

    Saved handoff ────→ Snapshots ────→ Diffs on request
                           │
                           └──→ Pi receives a canvas handoff if attached

Example: a frame called “loop” becomes “flywheel”. Reopen both revisions.
See which ID changed, not just “18 modified”. Edit the requirement to show
both names and ask a question in Margin. Pi receives a notice about the save.
Resolve the question in Markdown. Generate a quest with the corrected proof
without using the drawing, chat, history, log or threads as design inputs.

A Book Eater user can do the first two operations on a study note without
starting a bp3 quest. Margin knows what changed. The caller decides whether
that change is a software requirement, a learning insight or neither.

## 3. Scope, names and ownership

**TL;DR** One repo owns each quest. A prerequisite is not containment.
This view does not move Margin's work into bp3's execution state.

- Pitch is the bp3 core skill. All managed repos can use it. Pitch uses
  current Margin operations and manual feedback; the rest are not v1 gates.
- Review is a body of work the owner can return to. A handoff passes saved
  material between people or agents. It is distinct from a keystroke.
- Snapshot means saved evidence. Diff means a comparison of two snapshots.
  Neither interprets consent. History and Snapshots are the same quest.
- Sender is a Margin editor action. Receiver is a session-owned Pi component.
  They meet at a small event. Ticket #103 needs both for a working demo.
- Live Canvas is an optional improvement in Margin, not a rewrite of the
  existing canvas contract and not a prerequisite for Diffs or /pitch.
- Speedrun is reading pace, not another quest. Full details are present by
  default. No separate /auto-pitch, voice, agy, concurrent drawing or new
  general-purpose compiler in the core plan.

## 4. Inputs, outputs and the handoff contract

**TL;DR** Keep four events distinct: persist, compare, notify and approve.
Failure downstream must never invalidate a completed upstream save.

    Saved Markdown    → :w sender → margin.review_saved {attachment_id}
    Explicit handoff  → Snapshots → review ID + revision + parent receipt
    Two revisions     → Diffs     → report + links to both originals
    Markdown shortcut → Pi        → one reply about the selected saved set
    Human Send        → Pi        → one reply about the verified revision
    Reviewed Markdown → /pitch    → proposed v1 JSON + actual check results

A Markdown write is a notification, not an immutable revision. The message
contains no file contents and no prompt. A user who retrieves its packet
later sees the current saved file. An explicit canvas handoff instead names
a specific saved revision. Duplicate receipt delivery must not duplicate it.

Owner choice C: save freely. Only the dedicated Markdown shortcut
(proposed `<leader>mh`) or an opted-in human canvas Send requests one
review reply in the attached Pi conversation. The shortcut captures the
explicitly selected saved review set, not every open file. Never invoke
Margin send. Wait while busy; discard stale requests, suppress replays
and do not authorize tools, edits or approval. A toast is not an answer.
Pitch's current `margin canvas` path returns no history receipt. In bp3,
receive.4 owns opt-in use of the snapshot-aware launch and Markdown binding.
Manual review remains the default. Saving, archiving, promoting a board and
delivering a notice are separate outcomes. A receipt cannot approve a design.

## 5. Data and storage boundaries

**TL;DR** The review workspace, immutable evidence, live connection and
executable specification have different owners and lifetimes.

- bp3 working copy: ignored, untracked .bp3/pitches/<id>/ under the target
  main checkout, after verifying its safety. Resume in a different desk.
- Margin v0.5.0 history: explicit Lua handoffs only. Private local Markdown,
  native scenes and related discussion; 64 listed artifacts, 20 MiB each,
  64 MiB total per revision. Retain until the owner deletes a review with
  writers stopped. No raw chats, credentials or PNGs. A moving session
  baseline is not history. Ordinary writes do not archive anything.
- Pi: ephemeral attachment and session lifetime only. Never store live
  connection identifiers in a design, saved scene or approval record.
- Clean design: docs/pitches/<slug>/quest.md in the owner repo. This is the
  only reviewed source of intent for generation. No private notes required.
- Execution proposal: docs/quests/<slug>/quest.json in that same repo. Use
  current cross-repo dependency syntax for real prerequisites at generation.
  Never simulate a provider quest by creating a duplicate consumer quest.

Review copies belong to their own repository. Use the paths in §1. The
Margin map tracks landed Snapshots and proposed Diffs. The sender remains
a regression boundary. The bp3 map lists only the proposed receiver
to validate external prerequisites. Run it standalone, not as a second
map activation or release. Recheck for missing, unlanded or canceled
prerequisites first.

## 6. Prerequisites and proposed delivery order

**TL;DR** Diffs and the receiver have their provider prerequisites. Each
still needs its own decisions and proof. Neither blocks the other.

    Margin    Snapshots (landed) ────→ Diffs (manual)
                    ├────────────────→ Live Canvas (optional, unscheduled)
                    └────────────────┐
    Margin    Markdown sender ───────┤
    bp3       Pitch (landed) ────────┴→ Pi receiver incl. Pitch opt-in (manual)

### Parallel work and joint proof

**TL;DR** Margin compares saved inputs; bp3 connects an explicit session.
Only the two-session walkthrough can establish actual Pi delivery for #103.

1. Margin: settle diff.0 before coding. Store.compare_saved reads both
   manifests and independent members in lua/margin/store.lua; pure
   lua/margin/core/diff.lua compares evidence and formats the report.
   Keep existing CLI behavior and compare without Pi.
2. bp3: confirm receiver home and prove the real editor protocol before
   shipping a listener. Install it, then test Markdown, receipt-backed
   canvas delivery and Pitch's opt-in path. Verify manual fallback.
3. Keep M1–M6 as a cross-repo walkthrough, not a requirement to ship
   Diffs before notices. Test M3 when Diffs exists. No joint release or
   map activation follows from a successful provider check.

## 7. Failure behavior and acceptance

**TL;DR** Test wrong recipients, closed sessions, stale edits and incomplete
handoffs. The owner's original work must survive every one of them.

- M1 · Resume. Leave a Markdown-only draft in repo A and open an identically
  named one in B. No crossover. Reopen A without the canvas.
- M2 · History. Save two versions of the drawing and notes. Reopen both after
  restart. Inject a partial save. The previous complete pair remains readable.
- M3 · Meaning. Rename a frame alongside unrelated text notes, then redirect
  an arrow. Look for the correct IDs and endpoints. A broken comparison is
  not “no changes”. Open both versions without the report.
- M4 · Markdown. Bind A with B open. Repeated saves notify only A, zero model turns. One explicit shortcut hands back the selected saved set; A answers once. No rerouting on close.
- M5 · Canvas. One opted-in human Send gets one reply about the exact revision even without Diffs. Replay while busy or after completion: no extra turn. Cancel, close or missing receipt: no new run; preserve saved work.
- M6 · Fidelity. Change the requirement in Markdown after brainstorming. A
  fresh reader sees only that text and the target repository. The candidate
  must contain the corrected inputs, outputs, node proofs and negative cases.
- M7 · Optional continuity. Two explicit turns in one browser tab preserve
  viewport and local edits. Old one-shot behavior still passes its checks.

## 8. Status and decisions that remain

**TL;DR** Diffs and the receiver are proposed, not active. Live Canvas
still needs a separate feasibility result and explicit approval.

Open: Diffs’ Lua report boundary, ignored reconciliation fields and size
bounds, and the result when no member verifies. Confirm the receiver home,
protocol and manual fallback before relying on integration. Only explicit handoffs request
a review turn; ordinary writes never do. Do not reopen settled storage policy.

The map and local quest files are planning inputs, not activation. Keep the
joint M1–M6 walkthrough separate from provider checks. Only a real receiver
demo can close ticket #103. M7 is optional.

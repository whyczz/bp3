# Adaptive red ink · Review a whole design without losing the conversation

**TL;DR** Brainstorm in Excalidraw. Scroll the details in Neovim. Edit or
ask questions where needed. Generate from the settled Markdown alone.
Margin preserves the work. Pi brings feedback back to the right conversation.

## 1. Release status and review index

**TL;DR** All five required quests shipped (18/18 nodes). Next: verify
delivery in two live Pi sessions for Margin ticket #103. Live Canvas is
optional and unscheduled.

| Quest | Repo | Release | Review source in that repo |
|---|---|---|---|
| Pitch | bp3 | v0.52.0 | `docs/pitches/2026-12-14-pitch/quest.md` |
| Notify on write | Margin | v0.4.0 | `docs/quests/2026-12-14-notify-pi-on-write/quest.json` |
| Snapshots | Margin | v0.5.0 | `docs/pitches/2026-12-15-review-snapshots/quest.md` |
| Diffs | Margin | v0.6.0 | `docs/pitches/2026-12-15-review-diffs/quest.md` |
| Pi review receiver | bp3 | v0.53.0 | `docs/pitches/2026-12-15-pi-review-receiver/quest.md` |
| Live Canvas | Margin | Proposed only | `docs/pitches/2026-12-15-live-canvas/quest.md` |

## 2. The whole experience

**TL;DR** Manual review is the default. Use `/bp3 review` to connect
an existing editor to this Pi conversation. Saving never asks for a reply.

    /pitch in the target repo
       │
       ├─ Excalidraw   brainstorm on a private copy
       │   └─ opted-in Send → verified snapshot → one Pi review reply
       │
       ├─ quest.md     full design, TL;DRs and Margin threads
       │   ├─ :w / :wa     → save notices only
       │   └─ <leader>mh   → one Pi reply about the selected saved set
       │
       └─ reviewed quest.md + target repo → proposed quest.json

    Two saved snapshots → Diffs on request, independent of Pi

Example: a frame called “loop” becomes “flywheel”. Reopen both revisions.
See which ID changed, not just “18 modified”. Edit the requirement to show
both names and ask a question in Margin. Pi receives a notice about the save.
Press `<leader>mh` to request an answer. Resolve the question in Markdown.
Generate a quest with the corrected proof without using the drawing, chat,
history, log or threads as design inputs.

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
    Snapshot capture  → Snapshots → review ID + revision + parent receipt
    Two revisions     → Diffs     → report + links to both originals
    Markdown shortcut → Pi        → one reply about the selected saved set
    Human Send        → Pi        → one reply about the verified revision
    Reviewed Markdown → /pitch    → proposed v1 JSON + actual check results

- **Save:** After anchor sync, Margin sends only the attachment ID. No
  contents, snapshot, prompt or model turn.
- **Markdown:** Choose **Attach** in `/bp3 review`. In normal mode, press
  `<leader>mh` (Space m h with a Space leader). Pi reviews the selected
  saved files and discussions as captured at that moment. Dirty or unstable
  sets are refused, not auto-saved. Later edits need a new handoff.
- **Canvas:** Use **Select private turn**, then **Launch canvas**. Only a
  human Send with a verified receipt requests a reply. Plain `margin canvas`
  has no history receipt. A saved drawing survives a failed handoff.
- **Reply:** Submitted evidence goes to the attached model and can remain
  in the transcript. One request may wait while busy. Never redirect or
  replay it into another session. No tools, edits, approval or automatic
  board promotion. For manual review use `margin emit` and `margin thread`,
  not `margin send`, which invokes a separate agent.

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

## 6. Shipped dependencies and verification

**TL;DR** The quests shipped independently. Both map files still say
`proposed` because neither map was released as a unit. No execution wave
remains. Do not start another map to repeat the releases.

    Margin Snapshots ──────────→ Margin Diffs
            ├──────────────────→ Live Canvas (optional proposal)
            └──────────────────┐
    Margin Markdown sender ────┤
    bp3 Pitch ─────────────────┴→ bp3 Pi receiver with Pitch opt-in

Margin’s `review-handoffs` map tracks Snapshots and Diffs. bp3’s
`adaptive-red-ink` map tracks the receiver and checks its prerequisites.
The sender and Pitch shipped separately. These maps coordinate work;
the release status in §1 comes from each repo’s own Quest Books and tags.

### Evidence and remaining live check

**TL;DR** The demos exercise the implementation. They do not establish
what the owner saw in a live Pi conversation.

- **Margin:** `Store.compare_saved` reads saved revisions; the pure Lua
  comparison reports changes and incomplete evidence without Pi. See
  `docs/quests/2026-12-15-review-diffs/demo/demo.sh` for the frame rename,
  arrow redirection and discussion edits.
- **bp3:** The receiver tests exercise real Neovim and Pi with scripted
  model responses. See `docs/quests/2026-12-15-pi-review-receiver/demo/demo.sh`.
  Keep #103 open until the owner verifies M4 below in two live sessions.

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

## 8. Next steps

**TL;DR** Try the shipped workflow before deciding whether to extend it.
No implementation decision is pending for Diffs or the receiver.

1. With the owner’s consent to share a non-sensitive example with the
   model, run M4. Record which session received each notice and reply,
   then disconnect A and confirm B receives nothing. Use that evidence
   to decide whether to close #103.
2. Try M5 on a private drawing. Check that the reply describes the exact
   submitted revision. Keep M1–M6 as the joint regression walkthrough.
3. If reopening the board between turns still interrupts design work,
   consider M7. Live Canvas needs a successful feasibility experiment
   and separate owner approval before production work.

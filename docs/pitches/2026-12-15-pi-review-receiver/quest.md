# Notify Pi · Return the review to its originating conversation

**TL;DR** Two inputs, one session boundary. A reviewed Markdown write raises
a notice. An explicitly submitted drawing returns one review handoff. Neither
may start a closed session, target a different chat or grant approval.

    Proposed home    bp3 · extensions/bp3/ · alpha · minor
    Review ID        pi-review-receiver · draft 2 · refreshed 2026-12-17
    Delivery         receive.0 owner → receive.1 bridge → receive.1b install
                      → (receive.2 Markdown + receive.3 canvas) → receive.4 Pitch
    Caller contract  reusable by bp3 and Book Eater; no quest required

## 1. Product behavior and scope

**TL;DR** Pi A owns the review. Pi B can be active, busy or in the same
repo and must still receive nothing. Notifications must not imitate the user.

    Pi A opens a review            Pi B discusses an unrelated issue
      ├── :w → “Review saved”                         no event
      └── Send → “Drawing returned · revision <short hash>”       no event

If A closed before the handoff, the file or snapshot remains saved. Do not
start Pi, choose the most recent session or silently reattach B. Reopening
Pi alone does nothing. The owner explicitly resumes the review.

The receiver is independent of /pitch. Pitch is its first opt-in caller. The proposed
home is the existing bp3 Pi extension because it already handles session
lifecycle. Confirm that location permits non-bp3 consumers without requiring
quest state. No agy, new daemon, global filesystem watcher or auto-approval.

## 2. Inputs, outputs and the decision that matters

**TL;DR** A UI notification tells the owner. It does not itself give the
model a turn. Do not conflate those two outcomes in tests or product claims.

### Markdown write

**TL;DR** Ticket #103 asks for a notification. A normal :w does not spend
model tokens or submit a prompt.

Input: one margin.review_saved message from a dedicated Neovim RPC channel,
with exactly one object containing attachment_id. The sender does not include
the file path, text, thread contents, sequence number or an instruction.

Output: show a local notice in the matching Pi UI. Offer the existing review
packet on explicit inspection. Read from the pre-bound path, not from an
incoming message. A packet fetched later describes the latest saved content,
not necessarily the exact bytes at notification time. Label it accordingly.
Repeated writes are real events; a busy UI may summarize the pending count.

### Excalidraw Send

**TL;DR** Explicit Send returns a durable reference. Comparison is optional
and must never delay the save or the notice.

Input: successful canvas result for a launch owned by the live session, plus
a complete snapshot receipt from Margin. Correlate the launch with the
attachment; never accept an arbitrary path supplied by the drawing.

Output: one visible handoff in A referencing the saved revision. If available,
include the diff summary; otherwise link to the original. A failed comparison
is not a failed save. Retry of the same receipt must not duplicate a handoff.

The proposed pilot is notice-only for both inputs. A model turn would
require separate approval. A toast does not tell the LLM to start work.

## 3. Names, data model and storage

**TL;DR** Bind an explicit route to a live session. Keep routing out of the
review files. The two inputs intentionally have different identities.

    Session generation   current Pi lifecycle instance, not just a repo
    Attachment           opaque ID + generation + source + approved target
    Markdown source      dedicated editor peer + reviewed buffer identity
    Canvas source        launch identity + review ID + handoff/revision ID
    Pending              bounded session-local notices waiting for display

Keep live bindings and transient duplicate protection in memory only. The
sender owns its buffer binding; the receiver owns its session binding.
No session keys, prompts or channel IDs go in Markdown, snapshots, SQLite
quest rows or deployment configuration. Persisted content belongs to Margin
or the caller's own working directory. Shutdown discards pending routes.

Never infer attachment from editor focus, terminal title, current working
directory, stored agent profile or last-used conversation. An attachment ID
correlates messages; it does not authenticate an unrelated connection.

## 4. State transitions and functions

**TL;DR** The lifecycle, not the saved path, decides who may hear a notice.

    Start session → detached → explicit bind → listening
                                   ↓             ↓
                            failed bind       validate event
                                   ↓             ↓
                                detached     display or queue
    switch / reload / fork / shutdown → invalidate → close → detached

- Bind after startup to an explicitly selected review. Reject conflicting
  live ownership. Verify file, editor and session. No automatic discovery
  by scanning sockets. On attach failure, leave normal manual review usable.
- Validate source and generation before accepting, and again before showing
  queued work. Drop wrong, stale or malformed events. An old disconnect must
  not remove a new binding that reused the same path.
- Render a bounded local notice. No interaction if there is no appropriate
  UI; return a clear unavailable status to the caller rather than a false
  delivery claim. Never automatically type a fake “sent” message.
- Keep at most 64 distinct canvas keys per attachment (review, handoff). Pin the revision to each key; reject conflicting replays.
  Reserve a slot before queuing. Collapse pending duplicates. Mark dispatched
  only if the current generation has a UI and notify returns without
  throwing. Release on missing UI or exception. Pi returns void, not proof
  of visibility; a live walkthrough must establish that separately.
  Never evict dispatched keys to admit new ones. On saturation report missed
  delivery and leave manual pickup available. Count busy Markdown saves
  separately up to 255, then show “255+”; never deduplicate by content.
- Release resources idempotently on session shutdown and failed setup.
  Switching to a new session invalidates callbacks immediately, even when
  the process, file and terminal survive.

## 5. Transport, errors and constraints

**TL;DR** Prove a compatible receiver before promising live integration.
There is no demonstrated end-to-end bridge in the current trial.

The Markdown sender expects a positive Neovim MessagePack-RPC channel.
A socket connection alone does not implement that protocol. The existing bp3
extension has a restricted TypeScript stack and no declared MessagePack
runtime package. Prove the exact custom notification using Neovim and a
dedicated peer in the signed stack, not a raw socket connection or a
presumed arbitrary-method Lua dispatcher. Bound input before allocation,
including queues and frame size. Do not execute inbound instructions.
Do not add a Lua helper in bp3, npm dependency, service, global listener
or editor setup. If the proof needs another dependency or Margin changes,
stop and return for a separate decision. The shipped sender is not proof.

Canvas uses Margin v0.5.0's Lua API, **not** the ordinary CLI envelope.
Use the explicitly selected Margin host and caller-owned task. Invoke
`Margin.capture_handoff` for the saved agent baseline and
`Margin.canvas_handoff` for the human turn on that same private copy.
No second launch or chat-blocking wait. Prove the host can keep saving
independently of the Pi UI **before** production wiring. Margin's selected
host owns the one-shot task until Send, Cancel, timeout or failure, then
cleans up. Pi owns only its peer, callbacks and queue. Closing Pi must not
terminate the saving host. If unsupported, stay manual before launch.

    Request   review, handoff, role (agent | human), parent, members[]
    Member    id, kind, name, path (chosen by caller, not inbound)
    Receipt   review, handoff, revision, parent, entries[], thread_count

Keep stable opaque review and member IDs across turns; unique handoff IDs
within a review. Start with no parent only for a new history. Use the exact
previous 64-lowercase-hex revision thereafter. Record non-routing IDs and
the expected history parent in the private guarded pickup note **before**
launching. Also persist the original board_version from before copying
(including an absent board) and exact private turn identity. Never infer a
fresh starting version on resume. Never store credentials or session identity. Inspect the exact receipt via
`Store.lookup_receipt(review, handoff)`, not a guessed head or a recapture.
Verify the parent, revision and expected membership against the launch and
open the original with `Store.read_revision`. A lost response is uncertain
until verified. An absent receipt after interruption is not Cancel. Reject
a mismatched or missing receipt; no automatic retry.

    saved=false              No accepted handoff; keep existing board.
    saved=true, no receipt   Preserve returned copy; show capture error.
    saved=true, receipt      Validate; announce exact revision if attached.
    warning on success       Preserve the receipt and surface the warning.

Only the explicit handoff includes listed, non-sensitive native members.
No directory scans, chat, secrets or PNGs. A write is never an archive.
Unbind only the route on shutdown; the saving task owns its lifetime.

Failures: missing bridge → manual check; bad event → ignore and record only
safe diagnostics; queue overflow → bounded summary or visible missed-notice
status; unavailable diff → saved original; failed save → no success notice.
Do not retry delivery into another session. No new public error codes proposed.

## 6. Nodes and acceptance

**TL;DR** Test session isolation first. Then wire each real source separately.
Only the Markdown path is required to close ticket #103.

### receive.0 · Confirm the pilot boundary

**TL;DR** The owner decides where the listener belongs before code starts.

    ID        node-receive-0-confirm-boundary · human-actor / micro
    Requires  released Margin sender and Snapshots, released Pitch

R0.1 Record owner confirmation of the proposed bp3 extension home, scoped
transport proof and notice-only pilot with explicit Pitch opt-in. If declined
or changed, stop for revision. Neither the draft nor map unlock is consent.

### receive.1 · Prove a session-scoped bridge

**TL;DR** A trusted producer reaches one live receiver across start, switch
and teardown without launching a second conversation.

    ID        node-receive-1-bind-review · code / standard
    Requires  receive.0
    Proposed  extensions/bp3/review.ts · extensions/bp3/test/review.test.ts

Inputs → outputs: two isolated fake Pi sessions and a local test event →
notice in A only. Tie every handler and resource to the current generation.
Do not add a global listener or another agent profile.

- R1.1 Bind A with B open on the same path. Reject unsolicited messages,
  malformed payloads, conflicting attachment and mismatched generation.
- R1.2 Switch, reload, fork and shut down with a pending event. No stale
  notice appears in the replacement. Repeat teardown without leaks.
- R1.3 Demonstrate a bounded transport with the actual editor protocol.
  If that requires a new library or host configuration, return for signoff.

Done when the bridge demonstration works under the signed stack and fake
clients prove session isolation. Trace: §§3–5, ownership and lifecycle.

### receive.1b · Install the proven receiver

**TL;DR** Register only after a real bridge works. Test the installed copy.

    ID        node-receive-1b-install-review · code / standard
    Requires  receive.1
    Proposed  extensions/bp3/index.ts · extensions/bp3/test/fsm.test.ts
              src/skills/skills.ml · test/pi-e2e.sh · test/skills.sh

- R1.4 Register through index.ts, not a second package entry. Check actual
  lifecycle hooks, installer allowlist, installed byte parity and load in
  an isolated home. Exercise attach, display and teardown outside a repo
  without creating a database. Reject an installation missing review.ts.

### receive.2 · Show a Markdown save in the intended Pi session

**TL;DR** Close the loop on #103 with a live editor and two actual sessions.

    ID        node-receive-2-notice-write · code / standard
    Requires  receive.1b and Margin's notify-on-write sender
    Proposed  extensions/bp3/review.ts · extensions/bp3/test/review.test.ts
              integration demonstration notes (run test/pi-ext.sh unchanged)

Input → output: bound channel and valid attachment ID → local UI notice.
Use the existing notification API, not a synthetic user message. A real
recipient must observe it; a successful sender enqueue is insufficient.

- R2.1 Attach A, edit a line with an anchored question and save. Observe
  one notice at A and none at B. Inspect the saved packet with its new anchor.
- R2.2 Save twice, including unchanged text. Verify two signals and no model
  turn, explicit send, editor rewrite or approval transition.
- R2.3 Disconnect A then save. Verify intact bytes, no launched session and
  no notice at B. Reattach only on an explicit action. Test a busy receiver.

Done when both standalone sides pass and a two-session walkthrough proves
the owner-visible feature. Only then consider closing #103. Trace: §2, :w.

### receive.3 · Deliver canvas Send without typing “sent”

**TL;DR** Receive the saved scene exactly once per handoff while attached.

    ID        node-receive-3-notice-canvas · code / standard
    Requires  receive.1b and Margin Snapshots; Diffs optional
    Proposed  extensions/bp3/review.ts · extensions/bp3/test/review.test.ts
              run test/pi-ext.sh unchanged

Input → output: a session-owned successful Send and snapshot reference →
visible handoff with the right revision. No shared mutable “latest” link.
Serialize edits with receive.2 on the same desk. The shared module does
not make either input a prerequisite for the other.

- R3.1 Send a rename with no diff available. Open the exact revision from
  the notice. Retry the same receipt while busy: no duplicate follow-up.
- R3.2 Fail comparison, cancel a separate edit and let a third expire. Only
  the accepted save is announced. The baseline remains accessible.
- R3.3 Terminate an isolated real Pi during editing. Complete Send, verify
  host cleanup, no forwarding and exact pickup without relaunch. Also test
  an uncertain outcome with no receipt.
- R3.4 Force saved-but-unarchived, warning, wrong parent, conflicting replay,
  queue saturation, no UI, thrown and successful dispatch, pending and
  dispatched duplicates. Preserve the private copy and successful warnings,
  never claim false delivery and allow retry after a failed dispatch.

Done when a real Send reaches the attached conversation without a chat nudge
and the agreed follow-up policy is verified. Trace: §2, Excalidraw Send.

### receive.4 · Connect Pitch without making Pi mandatory

**TL;DR** Opt in per review. Keep plain canvas and manual “check” usable.

    ID        node-receive-4-connect-pitch · code / standard
    Requires  receive.2, receive.3 and shipped Pitch; no Diffs or Live Canvas
    Proposed  skills/pitch/SKILL.md · test/skills.sh · extensions/bp3/test/review.test.ts

Before launching, explicitly choose the session, reviewed buffer or private
turn and whether to preserve that turn in Margin history. A Markdown-only
review may attach without a drawing. No automatic reattachment on resume.
Opted-in canvas requires the exact baseline and human handoff from §5.
The caller selects a single board member with stable logical name and ID
despite changing turn filenames. Preserve the caller’s existing exclusive
copy, pitch_dir, starting board_version and guarded promote_board checks.
Never promote on a notification. Verify Send, the native bytes and the
original board version separately; conflicts retain both copies. If a save
outlives Pi, inspect the saved turn explicitly before resuming.

- R4.1 Run installed /pitch on a private turn, capture a baseline, rename
  the frame and Send. Observe one notice while attached. Recover both exact
  revisions after restart. Separately exit Pi and replace the board before
  pickup. Refuse missing starting version or turn identity, stale board or
  bytes differing from the verified returned member. Preserve both copies.
- R4.2 Default, opted-out, missing bridge or unsupported host: plain manual
  path, no implicit history. Cancel, timeout, archive failure and disconnect
  never auto-relaunch, overwrite the board or cause a model turn.
- R4.3 Resume Markdown-only; :w signals only A. Inspect with margin emit
  and margin thread, never margin send. Preserve buffer/disk checks and
  generate from approved Markdown alone. No private metadata in the Book.

## 7. Evidence and open decisions

**TL;DR** Confirm ownership, prove transport and test real UI delivery.
Pitch integration is opt-in. No agy changes or new CLI are proposed.

Read extensions/bp3/index.ts for current session hooks and UI notifications,
subagent.ts and goal.ts for shutdown cleanup, package.json and context.json
for runtime limits. Recheck the installed Pi extension docs and examples in
full before implementing lifecycle changes. Use Neovim :help rpcnotify().

Use fake peers for automated tests. Run test/pi-ext.sh and the repo's make
check and make check-full gates before delivery. Do not claim a live result
from a simulation. The owner walkthrough needs no live LLM call for :w.

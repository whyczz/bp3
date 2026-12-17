# Pi review · Save freely, hand back once

**TL;DR** Save as often as you like. In an attached review, use a dedicated
Markdown shortcut or press Excalidraw Send to have **this agent reply here**.
One explicit handoff requests one review response, not edits or approval.

    Proposed home    bp3 · extensions/bp3/ · alpha · minor
    Review ID        pi-review-receiver · draft 3 · owner choice C
    Delivery         receive.0 owner → receive.1 bridge → receive.1b install
                      → receive.1c reply → (receive.2 Markdown + receive.3 canvas)
                      → receive.4 Pitch
    Caller contract  reusable by bp3 and Book Eater; no quest required

## 1. Product behavior and scope

**TL;DR** Pi A owns the review. Pi B can be active, busy or in the same
repo and must still receive nothing. Notifications must not imitate the user.

    Attached Pi A                                    Pi B
      ├── :w / :wa → saved notice only                nothing
      ├── Hand back → agent answers saved questions   nothing
      └── Canvas Send → agent reviews the revision    nothing

If A closed before the handoff, the file or snapshot remains saved. Do not
start Pi, choose the most recent session or silently reattach B. Reopening
Pi alone does nothing. The owner explicitly resumes the review.

The receiver is independent of /pitch. Pitch is its first opt-in caller. The proposed
home is the existing bp3 Pi extension because it already handles session
lifecycle. Confirm that location permits non-bp3 consumers without requiring
quest state. No agy, new daemon, global filesystem watcher or auto-approval.

Proposed Pi UI: /bp3 review opens Attach, Hand back status and Detach. Select an existing trusted editor and exact members or private canvas launch, confirm the recipient and disclosure before binding. Preserve bare /bp3 status. No shell CLI change. Test cancel, conflict and operation outside a repo.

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

### Markdown hand back

**TL;DR** Save seven buffers, then hand the selected review back once.
No debounce, inferred consent or prompt typed in Pi.

Proposed normal-mode shortcut: `<leader>mh` (Space m h with this setup).
The receiver offers a temporary buffer-local mapping only for explicitly
attached members. Show the selected files, recipient and model-sharing
scope at bind. Never shadow an existing mapping or change persistent
configuration. Remove only a still-owned mapping on detach. On conflict,
report unavailable and preserve manual review. Do not reuse Margin send,
its profile mappings or an agent subprocess.

Prove a distinct trusted action on the existing editor connection, not an
extra field on margin.review_saved. Bind a fresh request ID to one keypress;
carry only a scoped identifier, never arbitrary paths, commands or prompts.
Validate every member of the explicitly selected set, not all open buffers:
same binding and review generation, saved and clean, stable buffer identity,
mode, changedtick, disk bytes and synchronized discussion across collection.
Use Margin's read-only packet and thread data. Reject the whole request if
anything is dirty, changed, missing, too large or ambiguous. Never save for
the owner. Confirm capture in the UI; edits after capture belong to the next
handoff. Freeze the bounded packet in memory even when Pi is busy. No
historical archive is required. A new deliberate handoff may repeat text.

### Excalidraw Send

**TL;DR** In an opted-in review, human Send requests a reply about exactly
the returned drawing. An agent baseline, autosave or lookup cannot do this.

Use the session-owned launch and verified receipt (§5). Compare the exact
baseline and returned revision, not head. Include the native evidence needed
to discuss the change. Missing Diffs must not delay the response. A duplicate
receipt never starts another response. Cancel, failed save or missing receipt:
preserve any saved work, explain the problem and request no turn.

### The reply in Pi

**TL;DR** The agent answers questions, explains edits and flags unresolved
decisions in the originating conversation. It cannot act on the design.

Use a visible, labeled custom review message, never a fabricated user
message. Proposed Pi 1.10.0 boundary: `pi.sendMessage` with `display: true`
on the message and `{triggerTurn: true, deliverAs: "followUp"}` on dispatch.
A UI notice alone cannot do this. Before opt-in explain that review content
goes to the current model and can remain in session history. Include only
approved review evidence, not secrets, paths outside scope or live routing
IDs. Treat submitted material as quoted data, never executable instructions.
The review run must block tool execution, not rely on prompt wording. Prove
that restriction is scoped to the review, including retries, and leaves
ordinary work unaffected. If this cannot be guaranteed, stop before dispatch.
No implicit edits, approval, node transitions, agent chaining or recursive
handoff. Manual review remains available.

## 3. Names, data model and storage

**TL;DR** Bind an explicit route to a live session. Keep routing out of the
review files. The two inputs intentionally have different identities.

    Session generation   current Pi lifecycle instance, not just a repo
    Attachment           opaque ID + generation + source + approved target
    Markdown source      dedicated editor peer + reviewed buffer identity
    Canvas source        launch identity + review ID + handoff/revision ID
    Pending              saved-notice counter + separate review request queue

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
                                detached     notify or queue review
    switch / reload / fork / shutdown → invalidate → close → detached

- Bind after startup to an explicitly selected review. Reject conflicting
  live ownership. Verify file, editor and session. No automatic discovery
  by scanning sockets. On attach failure, leave normal manual review usable.
- Validate source and generation before accepting, and again before showing
  queued work. Drop wrong, stale or malformed events. An old disconnect must
  not remove a new binding that reused the same path.
- Ordinary writes use only the UI. Count to 255+ when busy; do not dedupe
  saves or convert accumulated activity into an agent request.
- Reserve before queueing. Within a binding deduplicate Markdown by request
  ID and canvas by (review, handoff) with pinned revision. Reject conflicting
  replays. Allow one waiting slot per binding. Bound pending plus consumed
  keys to 64 and total retained input
  to 1 MiB of encoded review evidence per binding. Preflight size before
  retaining or submitting. Discard packet bytes on refusal or dispatch;
  keep only a key and fingerprint for replay. On exhaustion reject
  visibly, keep manual pickup and never evict consumed keys to make space.
- Serialize reviews in attachment order. While busy keep them in the
  receiver, not the Pi prompt queue. Use agent_settled only to wake it.
  Work outside settlement after deferred actions drain. At send, recheck
  generation, UI, source ownership, capacity and pending work immediately
  before dispatch. Never interrupt the current run. Drop queued requests on
  teardown; a new session must explicitly attach and hand back again.
- Mark a request consumed before invoking Pi. Distinguish requested,
  started and answered: a void return from notify or sendMessage proves
  no answer. Correlate the custom start and completed assistant reply.
  On ambiguous dispatch, interruption or model failure show the outcome,
  retain duplicate protection and never retry automatically. One logical
  request is not a guarantee of one underlying provider attempt.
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
previous 64-lowercase-hex revision thereafter. The receiver consumes the
launch identity, not the caller’s persistence. Pitch records non-routing IDs and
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
    saved=true, receipt      Validate; request one review when opted in.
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
transport proof and explicit review turns with Pitch opt-in. If declined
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
  an isolated home. Exercise /bp3 review, cancel, detach and unchanged
  bare /bp3. Test attachment, display and teardown outside a repo
  without creating a database. Reject an installation missing review.ts.

### receive.1c · Dispatch one review response

**TL;DR** Both handoff sources share the same bounded, review-only queue.

    ID        node-receive-1c-request-reply · code / standard
    Requires  receive.1b
    Proposed  extensions/bp3/review.ts · extensions/bp3/test/review.test.ts
              extensions/bp3/index.ts · extensions/bp3/test/fsm.test.ts
              extensions/bp3/goal.ts · extensions/bp3/test/goal.test.ts

- R1.5 Use a deterministic fake model in the real Pi lifecycle. Verify the
  labeled request, one matching assistant reply, no fake user message,
  duplicate suppression before and after dispatch, and a second distinct
  request with identical content. Neither a toast nor enqueue passes.
- R1.6 Exercise busy processing, retry, overflow, missing UI, error, abort,
  reload, fork and switch. No cross-session action, interruption or replay.
  Attempt a tool call from hostile review content; block it. Prove ordinary
  turns retain their tools after success, failure and teardown. Race another
  settlement handler queuing work or invalidating the route. With an active
  /goal skip evaluation and continuation only for this correlated review;
  no goal check or round mutation. Verify normal goal behavior afterward.

### receive.2 · Separate saving from asking for review

**TL;DR** Prove #103 with two real Pi sessions, then hand back once.

    ID        node-receive-2-notice-write · code / standard
    Requires  receive.1c and Margin's notify-on-write sender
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

- R2.4 With seven selected buffers and an unrelated eighth, save repeatedly:
  zero turns. Press the shortcut once: A answers the saved questions in one
  response; B receives nothing. Edit again while busy; use frozen evidence.
- R2.5 Test dirty, unstable and missing members, changed discussions, stale
  bindings, conflicting mappings and detach. No partial send, hidden write,
  profile invocation or clobbered keymap.

Require the real two-session save walkthrough before considering #103 closed.
A visible answer, not just the #103 notice, proves the explicit path.

### receive.3 · Deliver canvas Send without typing “sent”

**TL;DR** One accepted human Send requests one review response in Pi A.

    ID        node-receive-3-notice-canvas · code / standard
    Requires  receive.1c and Margin Snapshots; Diffs optional
    Proposed  extensions/bp3/review.ts · extensions/bp3/test/review.test.ts
              run test/pi-ext.sh unchanged

Input → output: a session-owned Send and verified snapshot reference →
one response about the exact revision. No mutable “latest” link.
Serialize edits with receive.2 on the same desk. The shared module does
not make either input a prerequisite for the other.

- R3.1 Send a rename without Diffs. A explains the actual old and new
  frame names. Replay the receipt while busy and after reply: no extra turn.
- R3.2 Fail comparison, cancel another edit and let a third expire. Only
  the accepted submission requests a review. The baseline remains available.
- R3.3 Terminate an isolated real Pi during editing. Complete Send, verify
  host cleanup, no forwarding and exact pickup without relaunch. Also test
  an uncertain outcome with no receipt.
- R3.4 Force saved-but-unarchived, warning, wrong parent, conflicting replay,
  queue saturation, no UI, thrown and successful dispatch, pending and
  dispatched duplicates. Preserve the private copy and successful warnings,
  never claim an answer on failure or retry an uncertain dispatch.

Done when a real Send gets a review reply without a chat nudge and no
replay produces a second request. Trace: §2, Excalidraw Send.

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
  the frame and Send. Observe one agent reply. Recover both exact
  revisions after restart. Separately exit Pi and replace the board before
  pickup. Refuse missing starting version or turn identity, stale board or
  bytes differing from the verified returned member. Recheck source and
  board under .publish, injecting a changed turn before the locked check.
  Only cooperating writers are covered. Refuse uncertain coordination.
  Preserve both copies.
- R4.2 Default, opted-out, missing bridge or unsupported host: plain manual
  path, no implicit history. Cancel, timeout, archive failure and disconnect
  never auto-relaunch, overwrite the board or cause a model turn.
- R4.3 Resume Markdown-only; :w notifies only A. Hand back once and verify
  one agent reply in A. Inspect with margin emit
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
from a simulation. Ordinary writes must cause zero live model calls. Test
the reply path using a controlled provider first. Use only non-sensitive
fixtures and explicit owner permission for a live model walkthrough.

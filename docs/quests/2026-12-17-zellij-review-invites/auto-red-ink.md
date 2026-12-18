# Zellij review invitations — automatic review

2026-12-17 · bp3 draft/quest-zellij-review-invites · baseline 99aed438

**Automatically adopted, not owner-signed.** All Decide entries are shadow decisions. The original three owner quotations are unchanged. The quest remains proposed. This walk neither authorizes a directory nor launches an editor.

Relative to `docs/quests/2026-12-17-zellij-review-invites/`:

- Original and adoption target: `quest.json`.
- Working copy: `quest.auto-red-ink.json`, consumed by `mv` after copying the original to the recovery path.
- Recovery: `quest.before-auto-red-ink.json` (the source was untracked), SHA-256 `6dcd3d1ee8c33be9e2e77b68b785c840ec2316b097bee94d6aeaf00c59cefabb`.
- Automatic adoption SHA-256 (before the design rebase): `961d5a8e94d968ced08022fa8787ba4cf127c497ade904af20b50fc6fb59fad7`.
- After the 2026-12-18 design rebase: `a9b877d0404d5e3fa3eccfef6dd6d58abfdf65e574c77d2a3affb9dc4d006a42`.
- After the induction rebase: `12e12a3acddde5990662baef801f50bd37bf02aabf1db76e1f81195ddcc1258e`.

## Active tiling induction — 2026-12-18

This supersedes the first rebase below. Reference: `osx-layouts@000cf83` (the revised Quest Book) and `0f554d9` (landed tiling.1 on the induction branch), not an assumed release or the in-progress test edits.

- One client starts on **💬 chat** (Pi), with **📝 editor** (Neovim) and **⚙️ service** (idle repo shell). These are fixture defaults only. Split chat to run a second Pi. A push adds one review tab, a pull floats, and neither operation repairs closed tabs or starts a service.
- The public Zellij CLI gives point-in-time routing observations within the inherited private namespace, not a server-process fingerprint. Refuse known mismatches before launch and stop on uncertain effects. Only the current Pi generation and bound Neovim route can accept a handback. Never recreate a route by name.
- The optional Ghostty activity title is separate from the Zellij session and invitation labels. Neither a status refresh nor a client reconnect is an invitation. No dependency on the title hook, host switch or release.

## First design rebase — 2026-12-18 (historical)

Reference: `osx-layouts@707076c:docs/quests/2026-12-18-zellij-owns-tiling-and-tabs/quest.json`. This is a proposed contract, not a released prerequisite. The user selected the bp3 invitation design, not a Git history rewrite or a change to the osx-layouts quest. The eight shadow rounds below remain the historical review.

The managed reference is **one client, multiple Pi panes**. The starter has one work tab with Pi and nvim. A user can rename it and split it; the launcher assumes neither its name nor the presence of another editor tab. Only an invitation adds a review. Client reconnection neither spawns a review nor restores a dead Pi route. Standalone Zellij still works; bp3 never takes over session acquisition or reads the ol lease store or Zellij index.

Lenses: **expert-ui** for the terminal interaction and **expert-cli** for the Pi tool and its lifecycle. Zellij and Neovim own rendering. Narrow and wide terminal examples are presentation checks, not a requirement to build a web UI or intercept editor keys.

## 1. Shape — the tab list is a convenience, not an authority

- **Observe:** Pi A invites while the human types in Pi B. The visible tab label can be hidden or duplicated. The same receiver serves a foreground float.
- **Orient:** UI plane separation and primary-task-first; `extensions/bp3/index.ts:335–347` already separates inspection from Detach. The tool must also serve skills other than Pitch.
- **Decide (shadow):** A special inbox could recover hidden labels but would duplicate the controller. Keep the native tab bar and expose the current invitation through existing read-only status, independent of the caller skill.
- **Act:** `design.diagrams[0]`: wide-only happy path → narrow, tablet and wide views with explicit focus, status and mutation boundaries. No repair or delivery on read.

## 2. Output — make retries unambiguous

- **Observe:** The old optional label and reason allowed an ambiguous response. The old definition of existing also implied a clean buffer, although a duplicate must preserve dirty edits.
- **Orient:** CLI verdict and refusal rules. `extensions/bp3/review.ts:339–359` rejects modified buffers for capture. That is not evidence that the editor no longer exists.
- **Decide (shadow):** Reopening or refusing merely because of unsaved text risks a competing editor. Verify the binding without requiring a clean snapshot on reuse. A timeout before possible creation is not the same as losing the acknowledgement after dispatch.
- **Act:** `contract.outputs[0..1]` and `error_codes[1]`: loose fields → label on ready/existing, reason on refused/uncertain. Distinguish clean initial readiness from existing presentation. Inspect a busy or uncertain result; never retry it by launching blindly.

## 3. Inputs — distinguish consent to open from consent to share

- **Observe:** Opening is automatic only after opt-in. A user can cancel a selection or replace a scope. The editor uses a configurable leader.
- **Orient:** UI keyboard ownership; CLI explicit judgment. `index.ts:252–272` confirms disclosure; `review.ts:299–317` installs a unique buffer-local Normal-mode mapping; `skills/pitch/SKILL.md:214–221` explains model sharing.
- **Decide (shadow):** Asking on every authorized push defeats the interaction, but enabling presentation cannot submit content. Show the exact recipient, selected file, consequences and real keys locally before enabling handback. Cancel must preserve the prior selection.
- **Act:** `contract.inputs[0]`: general confirmation → default off, non-mutating Esc/decline, explicit disclosure and no key interception in unrelated contexts. Scope granularity remains an owner preference below.

## 4. Data — identify a grant independently of its path

- **Observe:** One live Pi can disable and re-enable the same folder while old work completes. A directory can also be replaced at the same path.
- **Orient:** CLI smallest sufficient record and UI lifetime authority. The receiver already uses object identity to reject stale sessions (`review.ts:425–441`).
- **Decide (shadow):** A path plus Pi identity cannot distinguish two grants in that same session. Use a new volatile grant identity and check the authorized directory's filesystem identity. An established binding has a separate lifetime.
- **Act:** `design.data_models[0]`: implicit grant lifetime → captured revocable identity, one-shot pull confirmation and distinct attempt, file reservation and binding. No new durable store.

## 5. State — cancel an attempt without cancelling a successor

- **Observe:** Concurrent callers share a launch. A pending request can outlive its authorizing grant; an editor can outlive Pi.
- **Orient:** CLI explicit legal transitions; UI symmetric teardown. `review.ts:496–523,875–885` invalidates routes and pending work separately from editor lifetime. The shortcut code explicitly accounts for a dead channel.
- **Decide (shadow):** Letting any waiter cancel the shared launch or cleaning up a disconnected editor as though it exited can destroy valid work. Only the owning attempt can abort startup. A dead peer cannot promise that an editor mapping was removed.
- **Act:** `design.state_machine[1,3]`: generic join and teardown → creator/joiner results, pre/post-dispatch cancellation, grant replacement test and a route-free but file-reserved surviving editor. Clean exit permits fresh invitation; never silently redirect.

## 6. Functions — make readiness a commit point

- **Observe:** The earlier pseudocode verified the target before binding. But `stamp` checks both the attached route ID and its channel. During setup a user might press the shortcut.
- **Orient:** CLI observation → judgment → commit. `review.ts:339–359,436–494` shows that a full bound stamp cannot exist before bind. `review.ts:392–421` distinguishes validation from an actual request.
- **Decide (shadow):** Publishing immediately on bind is too early. Verifying the full stamp before bind is impossible. Verify the surface, bind provisionally, check bound evidence and disclosure, install and verify the shortcut, then commit only if current. Ignore premature handback; never manufacture one for testing.
- **Act:** `design.functions[3]` and corresponding pseudocode: single verify-then-attach → staged verification with partial unwind. No active delivery before commit. Handback still revalidates later edits.

## 7. Names — distinguish stopping invitations, detaching and quitting

- **Observe:** A tab title can be renamed with no change in review identity. Naming a different file in the buffer changes that identity.
- **Orient:** CLI one name per operation; UI discoverability. `index.ts:335–351` already has Hand back status and Detach. `review.ts:262–271` verifies the actual file, not a tab name.
- **Decide (shadow):** One generic Close action would hide three different consequences. Preserve native labels, clarify their scope and distinguish cosmetic rename from changed membership.
- **Act:** `design.names[1]`: implicit controls → Hand back status observes; Disable stops pushes; Detach ends delivery; :q follows Neovim's normal modified-buffer guard. Test both renames.

## 8. Concepts — integrate Pitch without creating a second opener

- **Observe:** Pitch's existing overview says no new editor; its opening step preserves the baseline and reuses an existing editor. A new tool mention alone would contradict both.
- **Orient:** `skills/pitch/SKILL.md:214–221,257–265,312–321` separates manual review, consent and comparison. The skill must remain usable without Pi or Zellij.
- **Decide (shadow):** Replacing every manual path would break canvas and non-Pi workflows. Limit the exception to authorized Markdown invitations and keep the baseline, later check and revision permission independent.
- **Act:** `design.functions[4]`: single-step Pitch instruction → coordinated overview, Markdown and opening-step contract, including a test for contradictory installed instructions. This is proposed skill work, not a skill edit in this walk.

## Unsettled — owner handoff

**How broad should permission to present be?** The owner requested automatic background tabs, not a particular permission lifetime. The earlier authorization question returned no selection. The options are:

1. **One review directory per live Pi session** (retained draft proposal): authorize once, then allow qualifying files there with no further prompts. Wider scope, less friction.
2. **One preselected file:** narrowest automatic choice; each different document needs a new grant. Change grant validation and demo, not the receiver.
3. **Confirm every invitation:** no reusable grant; adds a keyboard interruption for each review and changes the zero-click demonstration.

Least commitment: ship no implicit grant, no preference file and no automatic enabling by a skill. Keep scope policy separate from launch and routing. The proposed directory policy is reversible and requires explicit acceptance at invite.4; it is not a fourth owner quote. None of these options authorizes model disclosure on save.

## Proposed experiments — not run

Each row names the missing capability at baseline 99aed438. Existing receiver tests are preservation checks, not evidence that the new invitation flow works.

| Intent | Inspectable output | Failing-today acceptance | Depends on |
|---|---|---|---|
| Respect the managed session boundary | Stock 0.46.1 private namespace, role tabs, focus and reply counts | Split and rename chat; preserve editor and the idle shell. Reconnect without a new launch or answer. A title change cannot change delivery. A new server cannot inherit a dead binding. A missing namespace cannot fall back to a decoy. | invite.1 → invite.2 |
| Preserve focus with two clients and a narrow tab bar (separate stress case) | Redacted focus and keystroke trace, surface IDs, narrow/wide status captures | An automatic push opens exactly one background review without redirecting input. A user pull floats. Reading status adds no launch, binding or delivery. No launcher exists today. | invite.1 native fixture; invite.2 for status |
| Reuse an edited review and distinguish lost acknowledgement | Tool JSON and details, launch count, editor ID, modified bit and byte comparison | Duplicate on dirty content yields existing without reload. Timeout before creation refuses; timeout after possible creation is uncertain and never reopens. No invitation verdicts exist today. | invite.1 → invite.2 |
| Revoke during launch and disconnect during editing | Redacted transition trace, binding counts, edited buffer, reservation and exit evidence | Disable/re-enable same path during verification. Old work cannot attach or retire the successor. Disconnect with dirty text, save and quit normally, then reinvite exactly once. No grant or reservation lifecycle exists today. | invite.1 → invite.2 |
| Prevent premature or misrouted replies | Provisional/committed events and per-Pi deterministic reply counts | Early shortcut, insert-mode typing, save and stale callbacks produce zero turns. One valid handback after commit yields one reply in A and none in B. Existing manual binding alone cannot exercise this boundary. | invite.2 installed demo |
| Prove one Pitch opener and usable consent | Installed skill assertions, baseline digest, call trace and owner observation | Preserve the baseline once, never run two openers, keep manual opt-out and do not infer approval. The installed baseline lacks invitation handling. | invite.2 → invite.3 → invite.4 |

---
name: pitch
description: "Use /pitch to explore an idea on an editable whiteboard or resume a local pitch, review a complete Markdown design and propose one standard bp3 quest."
---

# Pitch

Only on explicit request in a bp3 repo with `backpack.json`. Use the current
target's rules, lifecycle, files and checks, not bp3's own by default.
One output: a proposed v1 Quest Book paired with its reviewed source.
Never activate, adopt, install, merge or release from this skill.

- `/pitch a new reading queue` — start from an idea.
- `/pitch improve search` — inspect the real product and show today's behavior.
- `/pitch resume queue-v2` — reopen by stable ID, not by session.
- Not `/quest` (known intent), `/map` (multiple quests) or `/red-ink`
  (review an existing Book). Keep those routes intact. If the work needs
  multiple Books, surface the split and hand it to the existing map workflow.

## Find the right draft

Read the target's AGENTS.md, backpack.json and context.json. Identify the main
checkout from the first NUL-delimited worktree record, even inside a desk.
Confirm repo identity. Inspect only safe immediate pitch directories there:
match an explicit ID exactly, otherwise compare headlines and show possible
matches. Ask on ambiguity or an unknown resume ID; never choose by mtime.
Create only after discovery, with a new single-component ID independent of
headline and final slug. Never rewrite ignore rules or switch repos to proceed.

Use these Bash helpers from the target worktree. Fail closed on errors. Check
every path before writing, including scratch files: ordinary directories
and regular files only, no symlink components, resolved inside the main root,
Git-ignored **and** untracked. Use private permissions (`umask 077`). Don't
write at all if containment, exclusivity or a stable filesystem is uncertain.

```bash
pitch_dir() (
  local first main base path tracked
  [[ $1 =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || exit 1
  IFS= read -r -d '' first < <(git worktree list --porcelain -z) || exit 1
  [[ $first == 'worktree '* ]] || exit 1
  cd -P -- "${first#worktree }" || exit 1
  main=$PWD
  base=.bp3/pitches/$1
  for path in .bp3 .bp3/pitches "$base"; do
    [[ ! -L $path && ( ! -e $path || -d $path ) ]] || exit 1
  done
  tracked=$(git ls-files -- "$base") || exit 1
  [[ -z $tracked ]] || exit 1
  for path in "$base"/{board.excalidraw,quest.md,LOG.md,.publish} "${@:2}"; do
    [[ $path == "$base/"* && ${path#"$base/"} != */* && ! -L $path ]] || exit 1
    [[ $path == "$base/.publish" || ! -e $path || -f $path ]] || exit 1
    git check-ignore -q -- "$path" || exit 1
  done
  printf '%s/%s\n' "$main" "$base"
)
# List possible pickups without choosing or changing anything.
pitch_lookup() (
  local root entry dir note count=0
  root=$(pitch_dir "$1") || exit 2
  [[ ! -d ${root%/*} || ( -r ${root%/*} && -x ${root%/*} ) ]] || exit 2
  for entry in "${root%/*}"/*; do
    [[ -d $entry && ! -L $entry ]] || continue
    [[ -r $entry && -x $entry ]] || exit 2
    dir=$(pitch_dir "${entry##*/}") || exit 2
    note=$dir/LOG.md
    [[ -f $note && -r $note ]] || exit 2
    case $2 in
      id) [[ $dir == "$root" ]] || continue ;;
      headline)
        grep -Fx -- "# $3" "$note" >/dev/null || {
          [[ $? == 1 ]] && continue
          exit 2
        } ;;
      *) exit 2 ;;
    esac
    printf '%s\n' "$dir"
    count=$((count + 1))
  done
  case $count in 0) exit 1 ;; 1) exit 0 ;; *) exit 3 ;; esac
)
board_version() (
  [[ ! -L $1 ]] || exit 1
  if [[ ! -e $1 ]]; then printf 'absent\n'; exit; fi
  [[ -f $1 ]] || exit 1
  ls -di -- "$1" && git hash-object --no-filters -- "$1"
)
# On case-folding filesystems a successful stat is not spelling proof.
exact_turn() (
  local entry
  shopt -u nocasematch
  [[ $2 =~ ^[A-Za-z0-9_-]+[.]excalidraw$ && -f $1/$2 && ! -L $1/$2 ]] || exit 1
  [[ ! $1/$2 -ef $1/board.excalidraw ]] || exit 1
  for entry in "$1"/*.excalidraw; do
    [[ $entry == "$1/$2" ]] || continue
    [[ $(find "$entry" -type f -links 1 -print) == "$entry" ]] || exit 1
    exit 0
  done
  exit 1
)
# For opted-in turns only. $4 is the exact four-field pickup string.
turn_ids() (
  local key='[A-Za-z0-9][A-Za-z0-9_-]{0,127}'
  local pattern="^($key) ($key) ($key) (new|[0-9a-f]{64})$"
  [[ $1 =~ $pattern && ${BASH_REMATCH[2]} != "${BASH_REMATCH[3]}" ]]
)
record_turn() (
  local dir path cleanup
  umask 077
  [[ $3 =~ ^review-[A-Za-z0-9_-]+[.]excalidraw$ && -n $2 ]] && turn_ids "$4" || exit 1
  path=.bp3/pitches/$1/$3
  dir=$(pitch_dir "$1" "$path" "$path.pickup") || exit 1
  mkdir "$dir/.publish" || exit 1
  printf -v cleanup 'rmdir -- %q' "$dir/.publish"
  trap "$cleanup" EXIT
  [[ $(pitch_dir "$1" "$path" "$path.pickup") == "$dir" ]] && exact_turn "$dir" "$3" || exit 1
  local live
  live=$(board_version "$dir/board.excalidraw") && [[ $live == "$2" ]] || exit 1
  set -C
  jq -cn --arg turn "$dir/$3" --arg start "$2" --arg ids "$4" \
    '{turn:$turn,start:$start,ids:$ids}' > "$dir/$3.pickup"
)
pickup_turn() (
  local dir path
  [[ $2 =~ ^review-[A-Za-z0-9_-]+[.]excalidraw$ ]] || exit 1
  path=.bp3/pitches/$1/$2
  dir=$(pitch_dir "$1" "$path" "$path.pickup") || exit 1
  [[ -f $dir/$2.pickup ]] && exact_turn "$dir" "$2" || exit 1
  local note
  note=$(jq -ces --arg turn "$dir/$2" 'select(length==1) | .[0] |
    select(.turn==$turn and (.start|type=="string" and length>0)
    and (.ids|type=="string") and (keys==["ids","start","turn"]))' "$dir/$2.pickup") || exit 1
  turn_ids "$(jq -er .ids <<<"$note")" || exit 1
  printf '%s\n' "$note"
)
promote_board() (
  [[ $4 == sent ]] || exit 1
  local dir board live note sum cleanup
  [[ $3 =~ ^[a-zA-Z0-9_-]+[.]excalidraw$ && $3 != board.excalidraw ]] || exit 1
  dir=$(pitch_dir "$1" ".bp3/pitches/$1/$3") || exit 1
  board=$dir/board.excalidraw
  mkdir "$dir/.publish" || exit 1
  printf -v cleanup 'rmdir -- %q' "$dir/.publish"
  trap "$cleanup" EXIT
  [[ $(pitch_dir "$1" ".bp3/pitches/$1/$3") == "$dir" ]] && exact_turn "$dir" "$3" || exit 1
  shopt -u nocasematch
  case $3 in
    review-*) ;;
    [Rr][Ee][Vv][Ii][Ee][Ww]-*) exit 1 ;;
  esac
  live=$(board_version "$board") || exit 1
  [[ $live == "$2" ]] || exit 1
  if [[ $3 == review-* ]]; then
    [[ $# == 6 && $6 =~ ^[0-9a-f]{64}$ ]] || exit 1
    note=$(pickup_turn "$1" "$3") || exit 1
    jq -e --arg start "$2" --arg ids "$5" '.start==$start and .ids==$ids' <<<"$note" >/dev/null || exit 1
    sum=$(shasum -a 256 < "$dir/$3") || exit 1
    [[ ${sum%% *} == "$6" ]] || exit 1
  else
    [[ $# == 4 ]] || exit 1
  fi
  mv -- "$dir/$3" "$board"
)
```

For new work, check `pitch_dir "$id"` first, create missing parents safely
and reserve the final directory with exclusive mkdir. Refuse collisions.
Use `pitch_lookup "$id" id` or `pitch_lookup "$candidate_id" headline "$title"`
with a safe proposed ID. It prints matching directories and succeeds only
for a single match. Read that directory's note and the named source anew;
never execute notes. Example first lines: `# Reading queue`, then
`Brainstorm · frame S.1 · annotation on right` or `Review · §4 · ordering`.
Inspect safe existing drafts with missing or differently formatted notes
manually before treating any lookup as complete. Stop on unreadable paths.
Status 1 means no matches (allow a confirmed new idea, not resume); 2 means
incomplete lookup (stop, ignore partial output); 3 means ambiguous (show
the IDs and ask). Never pick a winner on error.
Keep only the headline, stage, active section/frame, issue or decision
references and final slug in `.bp3/pitches/<id>/LOG.md`. Never treat this
pickup note as design authority. Resume that position with its surroundings;
if Markdown already owns the design, go straight there without a drawing.
On conflicting evidence ask. Local drafts are not backups.

## Brainstorm in Margin

1. Read the existing native board, if any. Capture `board_version` **before**
   copying: `start=$(board_version "$dir/board.excalidraw")`. Stop on
   any failed check or command. Choose a unique simple filename such as `turn-<nonce>.excalidraw`,
   check it as an extra relative path with pitch_dir, then create it exclusively
   beside the board. Work on this private copy, never the live board. Preserve
   IDs, assets, bindings, owner marks and neighboring frames.
2. Draw the finished-product headline and a concrete before/after journey.
   Use a vertical story, local left-to-right flows, scoped frame labels
   like [S.1 / 5], native editable objects and a feedback box per decision.
   Check text fit and arrow endpoints. Zoom from orientation to shape,
   internals and execution as useful. Answer detours, then return to the
   same frame. No turn budget, forced interrogation or cascading approvals.
3. By default run `margin canvas "$dir/$turn"` on the copy. Wait for explicit Send.
   Cancel, timeout, missing Margin or failure: leave stage and board intact.
   On success verify the native scene and review the actual changes, not
   just counts or a PNG. Only a successful Send may supply the literal
   `sent` to `promote_board "$id" "$start" "$turn" sent`, with
   the original version. A conflict or busy guard preserves both versions:
   report their paths and compare before retrying. Never steal the guard.
   Serialize all cooperating writers this way; this cannot exclude arbitrary
   outside edits. Keep the pickup note consistent under the same directory
   guard with its own starting-version check; flag interrupted updates.
4. When the owner is ready, turn each consequential arrow, annotation and
   choice into explicit Markdown. Revisit the picture only by request;
   reflect any changed decision in the text before proceeding.

## Optional handoff to this Pi conversation

**TL;DR** Default to plain canvas or manual “check”. Only after explicit
opt-in for this review, use Pi's `/bp3 review` menu. No new terminal or
editor. Never reattach automatically. Explain first: selected saved contents
go to this session's model, may remain in its transcript and cost tokens.
The reply reviews only: no tools, edits, approvals, promotion or next stage.
Do not share secrets. No supported receiver or independent trusted Margin
v0.5+ host **before** launch? Stay manual, without history. Never launch
twice if an outcome might already exist.

**Canvas instead of step 3.** Ask separately to preserve both native
revisions in Margin history. Only proceed with cooperating writers and
a trusted existing Neovim host that will outlive Pi. Use a unique
`review-<nonce>.excalidraw` private copy (reserved prefix); never reuse it.
Keep a stable opaque review ID. Use fresh opaque agent and human handoff IDs
on each round. The one member is always `board` named `board.excalidraw`.
Set `ids="$review $agent $human $parent"`, with `new` only for empty
history, otherwise the previous verified 64-lowercase-hex revision. With
the **original** pre-copy start, run `record_turn "$id" "$start" "$turn" "$ids"`
before launch. Stop on any error. The private adjacent pickup record is
non-routing data, not a script. Do not store sockets or session IDs.

Have the owner choose **Select private turn**, then **Launch canvas** in
`/bp3 review`, entering that trusted socket and exact four fields. The
receiver calls `Margin.capture_handoff` and then `Margin.canvas_handoff`;
only a verified human Send requests an answer. A first attachment after
an unobserved run may require a normal Pi turn before handoff is available.
Never interrupt the saving host on disconnect. Cancel, timeout, no receipt,
failed archive or uncertain outcome: preserve both copies, no automatic
relaunch, promotion or reply. A missing receipt on pickup is not Cancel.

On a separate explicit pickup, load `note=$(pickup_turn "$id" "$turn")`.
Read `.start` and `.ids` with `jq -er`; never resample the starting board.
Detach any old route. Use **Recover canvas** in the same trusted host with
the recorded IDs: read-only `Store.lookup_receipt` plus `Store.read_revision`,
not the latest head. Verify both exact revisions and parent chain, inspect
the returned native scene and independently compare its SHA-256 to the
private file. Only after confirming the actual Send, exact turn, history
and coordination, run `promote_board "$id" "$start" "$turn" sent "$ids" "$digest"`
with the verified returned SHA-256. Never trust a notice as approval. The
guard rechecks both files and the original pickup under `.publish`.
Any missing metadata, disagreement or uncertain writer: stop; keep both.
No routing or recovery data belongs in the reviewed Markdown or Quest Book.

**Markdown without a board.** On explicit opt-in, choose **Attach** in
`/bp3 review`; confirm this session, existing socket and exact saved buffer
numbers and paths. `:w` and `:wa` notify only, never archive or request an
answer. In normal mode use the temporary `<leader>mh` (Space m h with a
Space leader) once for the whole selection. Wait for capture confirmation;
later edits need another handoff. On conflict, unavailable review or dirty
buffers use manual check below. **Detach** ends the route. Review answers
are not permission to edit; use a separate requested pass below for
`margin emit` and `margin thread`. Continue from reviewed Markdown alone.

## Review the whole design in Markdown

In the private directory, create `quest.md` exclusively or resume its current
revision. This is now the sole design source, not minutes or an outline.
Write the full version once. Directly beneath **every heading and subsection**
put a standalone **TL;DR** paragraph, then enough engineering detail to build
without the board. Let the owner skim or dive in at their pace. No required
per-section replies or shortened mode.

Cover these in reading order; explain anything not applicable:

- Outcome and demo: concrete before/after, scope, non-goals, examples and
  completion. Identity, owning repo, date, proposed bump, lifecycle and impact.
- Interface: names and concepts in plain words, inputs, outputs, defaults,
  errors, recovery and authority boundaries. Name what each arrow meant.
- Internals: typed data, storage, paths, ownership, states and legal transitions,
  functions, side effects and invariants. Include failure paths and concurrency.
- Evidence: current behavior with file references, research and alternatives
  with rejection reasons. Separate owner decisions from recommendations,
  open questions and review findings with dispositions. Never invent quotes.
- Execution: prerequisites (including repo-qualified dependencies), then one
  subsection per node with ID, kind, dependencies, exact files and tests,
  local inputs, results, behavior, exceptions, failure handling and rejected
  alternative. Name an objective, discriminating positive and negative checks,
  completion condition and trace back to reviewed requirements. Include the
  target's real verification commands. A summary alone never passes.

Example of the expected depth, not a template to copy verbatim:

> ### queue.1 · Order the reading list
>
> **TL;DR** Newest first, with a stable tie break.
>
> Owner correction: newest, not oldest. Proposed tie break: ascending
> stable ID. No prerequisites. In src/queue.ml sort saved items by time
> then ID, return ordered IDs and reject missing timestamps before mutation.
> Input order alone fails across reloads. In test/queue.ml reverse equal-time
> input, expect identical output, and test missing time leaves state intact.
> Done when both checks and the target gate pass. Trace: §2 ordering.

### Run one review pass

**TL;DR** Inspect one saved revision and its threads together; never
overwrite a newer edit.

1. Preserve exact saved bytes privately before `margin open "$file"` (absolute
   working Markdown path). Reuse the intended Neovim session, never launch
   Ghostty or attach by recency. If unavailable give the owner the path and
   `:edit` command; do not silently create another session. Invite direct edits
   and Margin questions/directives together, then `:w` and “check”.
2. On explicit check record the editor stamp below, preserve submitted bytes
   and `margin emit "$file" --format json` privately before changing anything.
   Compare the saved diff against the preserved start, not only the moving
   baseline. Recheck the stamp and packet; if changed stop and reconcile.
   Never use `margin send` or `:Margin send` to contact this conversation.
3. Treat direct rewrites as the owner's new text, not blanket approval.
   Answer questions and handle directives separately; incorporate settled
   answers in Markdown. Reply with `margin thread "$file" reply --id "$thread"
   --author agent --body "$answer"`. Check the ID, original quote, surrounding
   context and current text first. Missing or ambiguous anchors (including
   repeated passages) keep the original question and quote open. Never guess
   a new location. Resolve only settled threads. For a single-line quote
   use the following conservative precheck; an exact line alone is not
   proof of context. Inspect multiline and relocated anchors manually.

```bash
unique_quote() {
  [[ -n $2 && $2 != *$'\n'* ]] || return 1
  local matches
  matches=$(grep -Fxc -- "$2" "$1") || return 1
  [[ $matches == 1 ]]
}
```

4. Before editing require exactly one confirmed session and the intended
   current buffer. Capture this Bash stamp twice; any error, different bytes,
   identity, buffer number, mode or changedtick means stop, preserve both
   versions and show the conflict. No forced reload, hidden write or overwrite
   of unsaved edits. A disk diff cannot prove the buffer is safe.

```bash
review_stamp() (
  [[ $# == 2 && -S $1 && -f $2 && ! -L $2 ]] || exit 1
  local state
  state=$(nvim --server "$1" --remote-expr \
    'json_encode([resolve(expand("%:p")),bufnr("%"),b:changedtick,mode(),&modified,&readonly,&modifiable,&fileformat,&fileencoding,&bomb,readfile(expand("%:p"),"b") ==# getline(1,"$") + (&endofline ? [""] : [])])') || exit 1
  jq -ce --arg path "$2" 'select(.[0]==$path and .[3:8]==["n",0,0,1,"unix"]
    and (.[8]=="" or .[8]=="utf-8") and .[9:]==[0,1])' <<<"$state" || exit 1
  board_version "$2"
)
```

Pass the confirmed socket then the canonical absolute filename. If several
sessions could own the review, pass all additional candidates after the file
to refuse ambiguity and ask the owner. Even a clean buffer may be stale:
require UTF-8 without BOM, Unix line endings and binary disk equality,
including the final newline. Repeat the full comparison in the editor at
the moment of change; use a manual patch for any other encoding or uncertainty. Under the same draft guard, recheck
the original stamp and thread identities before applying. Make the final
buffer check and change together inside the editor without yielding, showing
the diff for the owner to save. If that is not possible, give a patch to
apply manually instead. Never replace from disk behind the editor. Re-read
the saved result and reconcile threads before refreshing any baseline with
`margin open "$file" --refresh-base`. Retain the prior submission until the
new baseline is verified. Record the resume position, not a transcript.

Approval requires explicit owner words for the named scope and exact saved
revision. Save, Send, silence, scrolling, validation and resolving a thread
confer no approval. Approval never flows to parents, siblings, children,
other depths or later revisions. Reopen materially changed obligations only;
keep unaffected decisions with their original evidence. Ask for one review
of the finished text; stop on consequential gaps. A new sketch must first
be reflected in that text.

## Hand off the reviewed text

**TL;DR** Translate one approved revision into the target's existing
`quest.json`. Prove it still says what the owner reviewed. Stop at proposed.

1. Freeze the exact saved, approved `quest.md` privately. Screen for private
   content, embedded transcripts and unresolved decisions. Never silently
   redact: review a cleaned revision first. Record its Git blob ID with
   `git hash-object --no-filters -- "$file"` for this attempt. No private
   sources, drawings, PNGs or thread packets go in either published file.
2. Give a fresh author **only** that text and the target repository at the
   intended base. Use a clean isolated view without prior candidates. No
   board, chat, pickup log, raw threads, older generated plan or other
   session context as intent. Example brief: “Derive one proposed v1 Quest
   Book. List consequential gaps instead of making choices. Show where each
   reviewed requirement appears in its contract and proof.” If author
   isolation is unavailable, pause. If a choice such as core vs dev is
   missing, return it to Markdown for review. Don't fill gaps from memory.
3. Follow the current target's `/quest` authoring procedure **through
   validation only**, not adoption or activation. Inspect `bp3 config`,
   rules, terms, grading, craft, current implementation, tests, domain and
   research constraints. Run `bp3 pass render quest --stage entry --intent
   "<reviewed intent>"` and fan out configured non-skipped prompt stubs
   verbatim. Investigate conflicts; return any change in intent to review.
   Use naming and existing conventions, not a new compiler or schema.
4. Map identity to v1 quest, date, title, tldr, proposed status, goal type,
   home repo, bump and exact prerequisites. Inherit target lifecycle unless
   explicitly overridden; check effective lifecycle, applicable blast radius
   and domain rules. Map purpose/demo/research to shape, boundaries to scope,
   interface to contract, internals and alternatives to design, attributed
   choices to decisions and findings to red_chair. Keep shared constraints
   there; place local exceptions in the node's chapters. Each flat node gets
   concrete identity, one-line tldr, kind, lane, dependencies, intent, output
   paths and acceptance: objective, prove_by ({cmds, checks} — literal shell
   commands in cmds when extra beyond execution.gate, behavioral/probe checks
   in checks), done_when, trace. Confirm
   paths, parser and actual grader visibility against the installed version
   (bp3 sources: src/quest/layout.ml, quest_spec.ml and brief.ml). A proof
   only present in prose won't reach a grader.
5. Prepare a **fresh** target draft desk via `bp3 harness desk prepare
   --draft <draft-id>`. Verify its checkout, branch, base, clean status and
   repo identity; never write to master. Stage the pair there with the Bash
   example below, from that desk's physical root. Pass a validated slug,
   the frozen clean text, candidate JSON, live Markdown and approved blob
   ID. Use only regular files from verified locations. Ensure no rival
   filesystem changes; reject tracked, occupied, ignored or escaping
   destinations and symlink components. Repeat containment and source
   checks before writing and after validation.

```bash
pitch_pair() (
  local slug=$1 archive plan parent path current
  [[ $slug =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}-[a-z0-9]+(-[a-z0-9]+)*$ ]] || exit 1
  [[ $(git rev-parse --show-toplevel) == "$(pwd -P)" && $(git branch --show-current) == draft/* ]] || exit 1
  for path in "$2" "$3" "$4"; do [[ -f $path && ! -L $path ]] || exit 1; done
  current=$(git hash-object --no-filters -- "$4") || exit 1
  [[ $current == "$5" ]] && cmp -s "$2" "$4" || exit 1
  jq -e --arg slug "$slug" '.version==1 and .quest==$slug and .status=="proposed"' "$3" >/dev/null || exit 1
  archive=docs/pitches/$slug
  plan=docs/quests/$slug
  for parent in docs docs/pitches docs/quests; do
    [[ ! -L $parent && ( ! -e $parent || -d $parent ) ]] || exit 1
  done
  for path in "$archive/quest.md" "$plan/quest.json"; do
    [[ ! -e ${path%/*} && ! -L ${path%/*} ]] || exit 1
    git check-ignore -q -- "$path" && exit 1
    [[ $? == 1 ]] || exit 1
    current=$(git ls-files -- "${path%/*}") || exit 1
    [[ -z $current ]] || exit 1
  done
  mkdir -p docs/pitches docs/quests || exit 1
  mkdir "$archive" "$plan" || exit 1
  for path in "$archive" "$plan"; do
    [[ $(cd -P "$path" && pwd -P) == "$(pwd -P)/$path" ]] || exit 1
  done
  cp -n "$2" "$archive/quest.md" && cmp -s "$2" "$archive/quest.md" &&
    cp -n "$3" "$plan/quest.json" && cmp -s "$3" "$plan/quest.json" &&
    cmp -s "$4" "$archive/quest.md" || {
      printf 'Incomplete draft: %s and %s\n' "$archive" "$plan" >&2
      exit 1
    }
)
```

The only deliverables are `docs/pitches/<slug>/quest.md` and
`docs/quests/<slug>/quest.json`. This is not an atomic two-file update.
On any failure or interruption report the desk, both paths and what was
actually written. Treat either file alone as **incomplete**. Never adopt,
overwrite or delete a partial or previous pair. Recover in a fresh desk
after comparison; consume only a verified matching pair.

### Check structure and meaning independently

**TL;DR** A passing parser is not a fidelity verdict.

- In the candidate desk run `bp3 pass render quest --stage exit --quest
  <slug>`, fan out all returned stubs verbatim, address findings per
  `/quest` and record dispositions. Run `bp3 q check <slug>`. Report
  dependency warnings, real errors and skipped checks. Do not work around
  hard failures. Recheck the exact final pair after any correction.
- Compare each reviewed requirement to the actual JSON field and node
  proof; reverse the comparison to catch inventions. Include inputs,
  outputs, exclusions, paths, prerequisites, failure behavior and completion.
  Use an independent reader to attack this comparison. In scratch copies
  remove acceptance.objective (checker must reject); remove a same-ID
  condition from a frame rename rule or weaken core membership to XOR
  (fidelity must reject); add an unrequested behavior (also reject).
- Give a different cold reader **only the resulting JSON and target repo**
  with the archive and private sources withheld. Ask what to build, where,
  and how to prove it. Compare their answer to the reviewed text. Missing
  or invented behavior blocks handoff even when the structural check passes.
- Recheck approved bytes, editor state, thread changes and candidate
  identity. Report the exact pair, checks run, independent findings,
  unresolved issues and next action. Leave only the final slug or blocker
  reference in the pickup note. No automatic commit, activation, execution,
  deployment or release.

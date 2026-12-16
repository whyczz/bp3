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
promote_board() (
  [[ $4 == sent ]] || exit 1
  local dir board live
  [[ $3 =~ ^[a-zA-Z0-9_-]+[.]excalidraw$ && $3 != board.excalidraw ]] || exit 1
  dir=$(pitch_dir "$1" ".bp3/pitches/$1/$3") || exit 1
  board=$dir/board.excalidraw
  mkdir "$dir/.publish" || exit 1
  trap 'rmdir "$dir/.publish"' EXIT
  [[ $(pitch_dir "$1" ".bp3/pitches/$1/$3") == "$dir" && -f $dir/$3 ]] || exit 1
  live=$(board_version "$board") || exit 1
  [[ $live == "$2" ]] || exit 1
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
3. Run `margin canvas "$dir/$turn"` on the copy. Wait for explicit Send.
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

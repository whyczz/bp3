# bp3

The state-aware harness/skills you talk to: an evolving Board, Worker
coordination, review, and controlled integration. One monorepo — this repo,
git-renamed from bp3-control — with a core/plugins split (protocol, board,
control, runtime as core; harness adapters, packs, and future wardens/cron
as plugins) and all design docs. The generic bp3-yap-skills library stays a
separate repo.

**Branch convention:** `master` is the default/integration branch, never `main`.
Quest implementation stays on `quest/<name>` until explicitly promoted; pushing
`master` does not authorize pushing or promoting Quest branches.

**Status: MVP scope agreed; implementation design in progress. No implementation yet.**

## Design

Start with the [MVP](docs/designs/bp3-control-mvp.md): agreed product scope,
user/Controller/Worker responsibilities, self-dogfood acceptance, and proposed
implementation boundaries, nodes, and next design slices.

The [original architecture sketch](docs/designs/bp3-control.md) is retained as
history. It is superseded by the MVP, not a second live specification.

- **Quest:** an evolving pursuit of a real, demo-able outcome.
- **node:** an outcome-defined unit of delegated work, with explicit prerequisites.
- **Controller:** the live session running control skills; replaceable without losing coordination state.
- **Board:** durable coordination state in SQLite, accessed through controlled operations.
- **Worker:** a dedicated execution session that produces artifacts and evidence, not its own approval.

The goal is more learning and delivery per unit of human attention. Start with
one OCaml monorepo and CLI, SQLite, pi/Zellij, and cooperative Git worktrees.
All coding work goes through nodes and Workers; the Controller coordinates,
reviews, and owns landing mechanics, but does not author code. Ceremony scales
with blast radius across micro, standard, and high-risk lanes, and one-off
fixes take a taxi lane with no Quest conversation.

A deterministic runtime multiplexes 3-10 Worker and reviewer processes;
the Controller multiplexes decisions from Board snapshots, not panes. Nodes
auto-land into their Quest branch under strict check, review, target, and
budget gates, with a compact notice to the main session. The human steps in
at Quest-to-master to understand the integrated result and authorize promotion;
push is separately scoped. Waiting is event-driven, not a model polling loop.

First dogfood: use bp3 to build **bp3 itself**, after a hand-built genesis
kernel, through a one-week shakedown that prices friction and produces a
hardening list. esc3 follows as the transfer test, not the first proof. Prove
useful output, independent checks, blocker briefings, and Controller restart
recovery—not just parallelism.

## Route a Taste to its host

A Taste is a recurring judgment owned by one application. Discovery is
not approval. These examples use proposed names, not live installations:

```sh
bp3 taste list --format list       # exact addresses, metadata only
bp3 taste status                   # one summary per provider
bp3 taste status cap               # one registered repo, no local name
bp3 taste compare cap.topics       # one offline comparison
bp3 taste review cap.topics        # requires confirmation and a terminal
```

For reads, stdout selects a table on a terminal and JSON when piped.
Override with `--format table` or `--format=json`. Only list and untargeted
status accept `--format list` (addresses and repo names respectively).
Use JSON for availability: empty discovery succeeds, a failed peer has
`available:false` and an error code instead of zero counts, and total
failure returns `E_PROVIDER_FAILED` (1) with rows in `error.facts.providers`.
Targeted failures keep their code and never try another host.

### Discovery and installation

A registered checkout advertises `"provides":["taste:provider","taste:offers:topics"]`
in `backpack.json`. Use one offer per local name (`[a-z][a-z0-9-]*`).
Split addresses at the last dot; no aliases, prefix matching or PATH search.
Completion and list use only registry metadata. Missing repo, malformed
address and undeclared local name return `E_NOT_FOUND`, `E_USAGE` and
`E_UNKNOWN_TASTE` respectively (2).

Before execution, independently verify an installed binary outside all
registered roots. Only the owner can grant trust by recording its physical
identity in `$HOME/.config/bp3/taste-bindings.json`, also outside the
checkouts. Example shape with **synthetic** values, not an approval:

```json
{"version":1,"bindings":[{"repo_id":42,"canonical_root":"/example/repo",
 "executable":"/example/install/cap","identity":{"device":1,"inode":2,
 "size":300,"mtime":1750000000.125,"ctime":1750000000.25}}]}
```

Use the unique registration ID and canonical root from `bp3 repo list --format json`.
The file and its directories must be owner-controlled and not group- or
world-writable. Use a regular executable at a canonical absolute path, not
a symlink. Match OCaml `Unix.stat` exactly, including fractional Unix seconds
for modification and change times. Missing or stale approval fails with
`E_UNBOUND_PROVIDER` (2). Reverify and reapprove replacements. This assumes
a trusted installation, not a writer racing execution.

### Host protocol v1

The fixed requests are `taste status --format json` and
`taste compare <local> --format json`. Emit one object on stdout:
`{"version":1,"ok":true,"data":…}` on exit 0 or
`{"version":1,"ok":false,"error":{"code":"E_NO_TEST_CASES"}}` on a
matching failure exit. Unknown fields, duplicates, trailing data, raw
examples and exit conflicts are invalid. Integers are 0..2147483647;
identifiers use 1..128 ASCII letters, digits or `._:-`.

- Status data: `unit:"items"`, `counts` with flags, samples, routine,
  confirmed, pending and gaps; authorization (enabled/disabled/mixed),
  execution (idle/waiting/running/failed/mixed) and freshness
  (absent/stale/ready/mixed). A running host can have a stale result.
- Compare data: requested local `taste`, integer `version`, dataset,
  baseline and candidate IDs, and `total` equal to the sum of excluded,
  pending, abstained, improved, regressed, still_passing and still_failing.
- Each call gets five seconds (`E_TIMEOUT`), 1 MiB stdout and 64 KiB
  discarded stderr (`E_INVALID_RESPONSE` on overflow). Unsupported wire
  versions return `E_PROTOCOL_VERSION`; abnormal exits return
  `E_PROVIDER_FAILED`. These failures exit 1. Streams are never logged.

Review is different: redirected input or output returns `E_NOT_INTERACTIVE`
(2). On macOS, confirm with y/yes to open `taste review <local>` on an
isolated foreground terminal via BSD `/usr/bin/script -q /dev/null`
(no transcript, shell command or machine timeout). Other systems fail
closed with `E_PROVIDER_FAILED`. Private agent reads and suggestions stay
native. No automatic training, promotion or evidence transfer by bp3.

### Proposed host proofs, not bp3 release gates

After bp3-taste releases, use its exact released version in each
[host-owned follow-up](docs/maps/bp3-taste/map.json). Each host verifies
its own installed workflow and compares offline:

1. Cap `2026-12-22-taste-messages`: split a committed memo, correct
   `cap.segmentation` and `cap.topics`; preserve siblings and delivery count.
2. After Cap, Dewey `2026-12-22-taste-work-labels`: review
   `dewey.category` and `dewey.tags` before label merge; check catalog and
   profile isolation.
3. Independently after Cap **and** esc3 `2026-12-19-game-taxonomy-refactor`,
   esc3 `2026-12-22-taste-activity-meaning`: correct `esc3.meaning` for a
   completed activity without duplicating it, changing links or inventing metrics.

## Project skill checks

Install the tooling dependencies with `brew bundle` (Mike Farah yq v4, jq,
and ShellCheck), plus an OCaml toolchain with dune, then run
`make check`: lint, `dune build`, and the OCaml unit tests (`dune test`), in seconds.
`make check-full` adds every fixture and slow suite (`test/suites.tsv`,
through `scripts/run-suites`) and is the grade/land gate. Both validate the
YAML frontmatter of canonical and installed skills.
Descriptions containing a colon followed by a space must be quoted or use
a YAML block scalar; the installer validates every source before writing
any generated copies.

Regenerate project skills with `./bin/bp3 skills install --harness=all`.
Pi installs also merge per-skill exclusions into `.pi/settings.json`, so
Pi loads `.pi/skills` rather than warning about duplicate `.agents/skills`
copies. Codex/Muse files and unrelated skills remain intact; existing Pi
settings are preserved. The project exclusions are committed so a fresh
clone gets the same discovery behavior.

The product scope is agreed; the implementation design remains proposed.
Command names are not implemented commands. Worktrees are not a security
boundary; bypass is detectable, not preventable, and the Quest-to-master
approval entry path and runtime reliability still need concrete design and
verification.

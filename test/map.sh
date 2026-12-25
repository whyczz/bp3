#!/usr/bin/env bash
# End-to-end fixture suite for bp3 map CLI, map/<slug> & --base desks,
# live quest/icebox joins, overlap_files vs E_OWNS_OVERLAP, and diagrams
# (quest-maps map.2).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
bin="$root/_build/default/src/quest/main.exe"
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
[ -x "$bin" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 2; }

work=$(mktemp -d)
proof_pids=()
cleanup() {
  for pid in "${proof_pids[@]:-}"; do wait "$pid" 2>/dev/null || :; done
  rm -rf "$work"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

repo="$work/repo"
desks="$work/desks"
mkdir -p "$repo/plans" "$repo/docs/maps/demo" "$repo/docs/icebox" "$desks"
cp "$root/plans/default.yaml" "$repo/plans/"
printf '{"version":1,"repo":"map-fx","lifecycle":"alpha"}\n' > "$repo/backpack.json"

git -C "$repo" init -q -b master
git -C "$repo" config user.email "t@example.com"
git -C "$repo" config user.name "Tester"

bp3_cmd() {
  (cd "$repo" && BP3_ROOT="$repo" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" "$@")
}

# Create quests: q-ext (landed external prereq), q1, q2, q-manual, q-human, q3
mkdir -p "$repo/docs/quests/q-ext" "$repo/docs/quests/q1" "$repo/docs/quests/q2" \
         "$repo/docs/quests/q-manual" "$repo/docs/quests/q-human" "$repo/docs/quests/q3"
printf '{"version":1,"quest":"q-ext","status":"landed","date":"2026-11-29","title":"q-ext","tldr":"t","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$repo/docs/quests/q-ext/quest.json"
printf '{"version":1,"quest":"q1","status":"proposed","date":"2026-11-30","title":"Q1","tldr":"t","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$repo/docs/quests/q1/quest.json"
printf '{"version":1,"quest":"q2","status":"proposed","date":"2026-11-30","title":"Q2","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$repo/docs/quests/q2/quest.json"
printf '{"version":1,"quest":"q-manual","status":"proposed","date":"2026-11-30","title":"M","tldr":"t","bump":"none","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$repo/docs/quests/q-manual/quest.json"
printf '{"version":1,"quest":"q-human","status":"proposed","date":"2026-11-30","title":"H","tldr":"t","bump":"none","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$repo/docs/quests/q-human/quest.json"
printf '{"version":1,"quest":"q3","status":"proposed","date":"2026-11-30","title":"Q3","tldr":"t","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$repo/docs/quests/q3/quest.json"

printf '{"version":1,"slug":"2026-11-30-ice","status":"frozen","date":"2026-11-30","promoted":null,"title":"ice"}\n' > "$repo/docs/icebox/2026-11-30-ice.json"

cat > "$repo/docs/maps/demo/map.json" <<'EOF'
{
  "version": 1,
  "id": "demo",
  "title": "Demo Map",
  "tldr": "Two waves plus manual, human-actor, planned, and icebox slots.",
  "context": "Verifies end-to-end map CLI, map/<slug> desks, and overlap_files.",
  "status": "proposed",
  "overlap_files": ["README.md"],
  "tracks": [
    {"id": "core", "title": "Track 0: Core"},
    {"id": "ops", "title": "Track 1: Ops"}
  ],
  "quests": [
    {"slug": "q1", "label": "0.1", "track": "core", "summary": "Core base", "depends_on": ["q-ext"], "owns": ["src/core/**", "README.md"]},
    {"slug": "q2", "label": "1.1", "track": "ops", "summary": "Ops alerts", "depends_on": [], "owns": ["src/ops/**", "README.md"]},
    {"slug": "q-manual", "label": "1.0", "track": "ops", "manual": true, "summary": "Hardware setup", "depends_on": [], "owns": ["MINI.md"]},
    {"slug": "q-human", "label": "1.2", "track": "ops", "summary": "AV checkoff", "depends_on": [], "owns": ["AV.md"]},
    {"slug": "q-planned", "label": "1.3", "track": "ops", "summary": "Unframed future quest", "depends_on": [], "owns": ["src/future/**"]},
    {"slug": "q3", "label": "0.2", "track": "core", "summary": "Follow-on", "depends_on": ["q1", "q-human"], "owns": ["src/app/**"]},
    {"slug": "q-ice", "label": "2.0", "track": "ops", "summary": "Frozen item", "depends_on": ["q3"], "owns": [], "icebox": ["docs/icebox/2026-11-30-ice.json"], "trigger": "disk > 10GB"}
  ]
}
EOF

git -C "$repo" add -A && git -C "$repo" commit -qm "init fixture"

# Run the isolated proof repo alongside the legacy cases. Copy its inputs
# before any legacy mutations; join and require success before reporting OK.
# Reviewed waves bind an actual coordinator capture to one opening.
mkdir -p "$work/proof/docs/quests"
cp -R "$repo/plans" "$work/proof/"
cp -R "$repo/docs/quests/q1" "$repo/docs/quests/q2" "$work/proof/docs/quests/"
proof_cases() {
  local scenario=$1 work="$work/$1"
  mkdir -p "$work"
  cp -R "$work/../proof" "$work/"
  set -euo pipefail
  proof_cmd() {
    HOME="$work/proof-home" BP3_DB="$work/${ledger:-proof}.sqlite" BP3_DESKS_DIR="$work/proof-desks" BP3_ROOT="$PWD" "$bin" "$@"
  }
  mkdir -p "$work/proof-home" "$work/proof/docs/maps/proof" "$work/proof/docs/quests" "$work/captures"
  # shellcheck disable=SC2329 # fixture_grade invokes the callback by name.
  proof_q() { proof_cmd q "$@"; }
  ship_node() {
    fixture_grade proof_q q2 n "$1" e grade --verdict ship --reason fixture >/dev/null
  }
  cd "$work/proof"
  jq '.chapters.nodes[0] += {id:"node-terminal",kind:"code",notes:["correction:repair","correction:outside"]}' docs/quests/q2/quest.json >new
  mv new docs/quests/q2/quest.json
  git init -q -b master
  git config user.email test@example.org
  git config user.name Tester
  printf '%s\n' '{"version":1,"repo":"proof","lifecycle":"alpha","execution":{"gate":"./fixture-gate"}}' > backpack.json
  printf '%s\n' '#!/bin/sh' 'set -e' 'test -f source && echo assembled || exit 1' 'echo "checks: ok 1/1"' >fixture-gate
  chmod +x fixture-gate
  cat >docs/maps/proof/map.json <<'EOF'
{"version":1,"id":"proof","title":"Wave","context":"c","status":"proposed","tldr":"t",
 "tracks":[{"id":"core","title":"Core"},{"id":"integration","title":"Last"}],
 "quests":[{"slug":"q1","track":"core","summary":"a","owns":["source"]},
           {"slug":"q2","track":"integration","summary":"b","depends_on":["q1"],"owns":["final"]}]}
EOF
  if [[ $scenario == install ]]; then
    mkdir -p src/quest bin scripts
    touch bin/bp3
    echo 'let bp3_version = "0.0.0"' >src/quest/gitx.ml
    printf '%s\n' '#!/bin/sh' "echo installed >>\"\$PREFIX/calls\"" >scripts/install-bp3.sh
    chmod +x scripts/install-bp3.sh
  fi
  if [[ $scenario == terminal ]]; then
    mkdir -p docs/maps/other
    jq '.id="other" | .tracks=[.tracks[0]] | .quests=[(.quests[1] + {track:"core",depends_on:[]})]' \
      docs/maps/proof/map.json >docs/maps/other/map.json
    jq '.chapters.nodes += [(.chapters.nodes[0] + {id:"node-second",depends_on:["node-terminal"]})]' \
      docs/quests/q2/quest.json >new
    mv new docs/quests/q2/quest.json
  fi
  git add . && git commit -qm approved
  approved=$(git rev-parse HEAD)
  git switch -qc map/proof
  proof_cmd map start proof >/dev/null
  proof_cmd q c --file docs/quests/q1/quest.json --base map/proof >/dev/null
  git switch -qc quest/q1
  echo intermediate >source
  git add source && git commit -qm intermediate
  partial=$(git rev-parse HEAD)
  echo yes >source
  git add source && git commit -qm source
  proof_cmd q q1 n n1 e handoff --commit HEAD --reason built >/dev/null
  git switch -q map/proof
  git merge -q --no-ff -m assembled quest/q1
  sha=$(git rev-parse HEAD)
  proof_cmd map merged proof --quest q1 --commit "$sha" --reason assembled >/dev/null
  cap="$work/captures"
  index="$cap/evidence.json"
  pass() { proof_cmd map wave-pass proof --wave "${W:-1}" --commit "${S:-$sha}" --reason green "$@"; }
  attempt() { pass --evidence "$index"; }
  refused() {
    local out
    if out=$("$@"); then fail "accepted: $out"; fi
    jq -e '.ok==false and .error.code!=null' <<<"$out" >/dev/null || fail "bad refusal: $out"
  }
  opening() {
    echo '{"phase":"open"}' >"$index"
    attempt >"$cap/open"
    evidence_dir=$(jq -er .directory "$cap/open")
    mkdir -p "$evidence_dir"
    jq -e --arg s "$sha" '.event=="wave_start" and .candidate.source==$s and .candidate.gate=="./fixture-gate"' "$cap/open" >/dev/null
  }
  seal() {
    local digest
    digest=$(openssl dgst -sha256 <"$evidence_dir/gate.json" | awk '{print $NF}')
    jq --arg hash "$digest" '{binding,files:{"gate.json":$hash}}' "$cap/open" >"$evidence_dir/retained.json"
  }
  capture() {
    local before output
    before=$(git rev-parse HEAD)
    test -z "$(git status --porcelain)"
    output=$(./fixture-gate)
    test -z "$(git status --porcelain)"
    jq --arg before "$before" --arg after "$(git rev-parse HEAD)" --arg output "$output" \
      '{attempt,binding,command:.candidate.gate,exit:0,output:$output,head_before:$before,head_after:$after,clean_before:true,clean_after:true}' "$cap/open" >"$evidence_dir/gate.json"
    seal
    jq '{phase:"gate",attempt,gate:"gate.json",checks:null}' "$cap/open" >"$index"
  }
  if [[ $scenario == terminal ]]; then
  terminal_snapshot() {
    proof_cmd q r q2 || :
    proof_cmd harness desk list --format json
    proof_cmd map r proof | jq -c .map_events
    git show-ref
    git worktree list --porcelain
    if test -d "$work/proof-desks"; then find "$work/proof-desks" -print | sort; fi
  }
  book=docs/quests/q2/quest.json
  terminal_snapshot >"$cap/before"
  refused proof_cmd q create q2 --file "$book" --base map/proof --prepare-desk
  refused proof_cmd q c --file "$book"
  refused proof_cmd harness d prepare --quest q2 --base master
  refused proof_cmd worktree prepare --quest q2 --base map/proof
  refused proof_cmd worktree create "$cap/raw" --branch quest/q2
  refused proof_cmd harness desk prepare q2 node-terminal --run R1
  test ! -e "$cap/raw"
  (
    relative=(env HOME="$work/proof-home" BP3_DB="$work/proof.sqlite" BP3_ROOT="$PWD" BP3_DESKS_DIR=desks "$bin")
    cd docs
    run=$("${relative[@]}" worktree derive q2 node-terminal R1 | jq -er .path)
    refused "${relative[@]}" worktree create "${run%/runs/*}/quests/q2" --branch scratch-writer
    refused "${relative[@]}" worktree create "${run%/runs/*}/Quests/q2" --branch scratch-writer
    refused "${relative[@]}" worktree create "${run%/runs/*}/quests/Q2/sub" --branch scratch-writer
    refused "${relative[@]}" worktree create "${run%/runs/*}/quests/q2/../ordinary" --branch scratch-writer
    refused "${relative[@]}" worktree create "$cap/raw" --branch Quest/Q2
    test ! -e ../desks
  )
  terminal_snapshot >"$cap/after"
  cmp "$cap/before" "$cap/after"
  fi
  if [[ $scenario == evidence ]]; then
  refused pass
  opening
  capture
  S=$approved refused attempt
  refused attempt
  opening
  capture
  git branch -f master "$sha"
  refused attempt
  git branch -f master "$approved"
  refused attempt
  opening
  capture
  git branch -f master "$(git commit-tree 'HEAD^{tree}' -m divergent)"
  cp "$index" "$cap/before"
  echo '{"phase":"open"}' >"$index"
  refused attempt
  git branch -f master "$approved"
  cp "$cap/before" "$index"
  refused attempt
  opening
  capture
  git branch -f master "$(git commit-tree "$(git mktree </dev/null)" -m missing)"
  refused attempt
  git branch -f master "$approved"
  refused attempt
  opening
  capture
  jq '.output="command: ./fixture-gate"' "$evidence_dir/gate.json" >"$cap/bad" && mv "$cap/bad" "$evidence_dir/gate.json"
  seal
  refused attempt
  opening
  capture
  jq '.output="command:\n  ./fixture-gate\n$ ./fixture-gate"' "$evidence_dir/gate.json" >"$cap/bad" && mv "$cap/bad" "$evidence_dir/gate.json"
  seal
  refused attempt
  opening
  capture
  jq '.output="command:./fixture-gate"' "$evidence_dir/gate.json" >"$cap/bad" && mv "$cap/bad" "$evidence_dir/gate.json"
  seal
  out=$(attempt) && fail "compact label advanced wave"
  jq -e '.error.code=="E_VERIFY_FAILED"' <<<"$out" >/dev/null
  opening # still at wave one
  capture
  jq '.output="\u001b[32mcommand:./fixture-gate\u001b[0m"' "$evidence_dir/gate.json" >"$cap/bad" && mv "$cap/bad" "$evidence_dir/gate.json"
  seal
  out=$(attempt) && fail "colored label advanced wave"
  jq -e '.error.code=="E_VERIFY_FAILED"' <<<"$out" >/dev/null
  opening
  capture
  jq '.output="\u009b32mcommand:./fixture-gate\u009b0m"' "$evidence_dir/gate.json" >"$cap/bad" && mv "$cap/bad" "$evidence_dir/gate.json"
  seal
  out=$(attempt) && fail "C1 colored label advanced wave"
  jq -e '.error.code=="E_VERIFY_FAILED"' <<<"$out" >/dev/null
  opening
  capture
  jq '.output="command:./ga\u200bte.sh"' "$evidence_dir/gate.json" >"$cap/bad" && mv "$cap/bad" "$evidence_dir/gate.json"
  seal
  out=$(attempt) && fail "invisible separator advanced wave"
  jq -e '.error.code=="E_VERIFY_FAILED"' <<<"$out" >/dev/null
  proof_cmd map r proof | jq -e '.map.current_wave==1 and all(.map_events[]; .edge!="wave_pass")' >/dev/null
  opening
  capture
  jq '.output="Command: ./fixture-gate\nRunning command 1 of 1"' "$evidence_dir/gate.json" >"$cap/bad" && mv "$cap/bad" "$evidence_dir/gate.json"
  seal
  out=$(attempt) && fail "progress label advanced wave"
  jq -e '.error.code=="E_VERIFY_FAILED"' <<<"$out" >/dev/null
  proof_cmd map r proof | jq -e '.map.current_wave==1 and all(.map_events[]; .edge!="wave_pass")' >/dev/null
  opening
  capture
  cp "$evidence_dir/gate.json" "$cap/old.json"
  opening
  jq --slurpfile fresh "$cap/open" '.attempt=$fresh[0].attempt | .binding=$fresh[0].binding' "$cap/old.json" >"$evidence_dir/gate.json"
  jq '{phase:"gate",attempt,gate:"gate.json",checks:null}' "$cap/open" >"$index"
  refused attempt
  echo '{"phase":"open","phase":"open"}' >"$index"
  refused attempt
  echo '{"phase":"open"}' >"$index"
  W=2 refused attempt
  S=$(git rev-parse master) refused attempt
  touch dirty
  refused attempt
  rm dirty
  opening
  capture
  jq '.exit=1' "$evidence_dir/gate.json" >"$cap/bad" && mv "$cap/bad" "$evidence_dir/gate.json"
  seal
  refused attempt
  opening
  capture
  test -r "$evidence_dir/../${evidence_dir##*/}/gate.json"
  jq --arg path "../${evidence_dir##*/}/gate.json" '.gate=$path' "$index" >"$cap/bad" && mv "$cap/bad" "$index"
  refused attempt
  opening
  capture
  cp "$evidence_dir/gate.json" "$cap/stale"
  cp "$index" "$cap/old"
  opening
  cp "$cap/old" "$index"
  refused attempt
  capture
  cp "$cap/stale" "$evidence_dir/gate.json"
  refused attempt
  capture
  refused attempt
  opening
  capture
  jq '.output=.command' "$evidence_dir/gate.json" >"$cap/bad" && mv "$cap/bad" "$evidence_dir/gate.json"
  seal
  refused attempt
  opening
  capture
  mv "$evidence_dir/gate.json" "$evidence_dir/saved" && ln -s saved "$evidence_dir/gate.json"
  cmp "$evidence_dir/gate.json" "$evidence_dir/saved"
  refused attempt
  rm "$evidence_dir/gate.json"
  fi
  opening
  capture
  attempt | jq -e '.event=="wave_pass" and .next_wave==2 and .proof>.attempt' >/dev/null
  refused attempt
  opening
  capture
  attempt | jq -e '.event=="wave_pass" and .next_wave==2' >/dev/null
  proof_cmd map r proof | jq -e '[.map_events[]|select(.edge=="wave_pass" and .reason=="green")]|length==2' >/dev/null

  if [[ $scenario == terminal ]]; then
  proof_cmd map wave proof --branch map/proof | jq -e 'any(.launchable[]; .slug=="q2" and
    .desk_cmd=="bp3 q c q2 --file docs/quests/q2/quest.json --prepare-desk --base map/proof")' >/dev/null
  terminal_snapshot >"$cap/before"
  refused proof_cmd q c q2 --base map/proof
  refused proof_cmd q create --file "$book" --prepare-desk
  refused proof_cmd q c q2 --file "$book" --base "$sha"
  refused proof_cmd q c --file "$book" --base map/proof --type default
  refused proof_cmd q c --file "$book" --base map/proof --depends-on q1
  jq '.title="changed"' "$book" >"$cap/changed"
  refused proof_cmd q c --file "$cap/changed" --base map/proof
  refused proof_cmd harness desk prepare --quest q2 --base map/proof
  terminal_snapshot >"$cap/after"
  cmp "$cap/before" "$cap/after"
  opening
  if proof_cmd map wave proof --branch map/proof >"$cap/blocked"; then fail "launched on superseded proof"; fi
  jq -e '.launchable==[] and any(.errors[]; .code=="E_NOT_READY")' "$cap/blocked" >/dev/null
  refused proof_cmd q c --file "$book" --base map/proof
  capture
  attempt >/dev/null

  git branch map/other "$approved"
  proof_cmd map start other >/dev/null
  refused proof_cmd q c --file "$book" --base map/proof
  proof_cmd map cancel other --reason fixture >/dev/null
  proof_cmd q c --file "$book" --base map/proof >/dev/null
  proof_cmd map wave proof --branch map/proof | jq -e 'any(.launchable[]; .slug=="q2" and
    .desk_cmd=="bp3 harness desk prepare --quest q2 --base map/proof")' >/dev/null
  proof_cmd q q2 dep node-second --depends-on "" --reason drift >/dev/null
  terminal_snapshot >"$cap/before"
  refused proof_cmd harness desk prepare --quest q2 --base map/proof
  terminal_snapshot >"$cap/after"
  cmp "$cap/before" "$cap/after"
  exit 0
  fi
  if [[ $scenario == evidence ]]; then
  # Rehearse a legacy activation without importing a pre-pin reason as proof.
  (
    ledger=legacy
    git switch -q master
    jq '(.tracks[1].id,.quests[1].track)="last"' docs/maps/proof/map.json >new
    mv new docs/maps/proof/map.json
    git commit -qam legacy
    git branch -f map/proof HEAD
    proof_cmd map start proof >/dev/null
    proof_cmd q c --file docs/quests/q1/quest.json >/dev/null
    git switch -q quest/q1
    proof_cmd q q1 n n1 e handoff --commit HEAD --reason built >/dev/null
    git switch -q master
    proof_cmd map merged proof --quest q1 --commit "$sha" --reason merged >/dev/null
    pass | jq -e '.next_wave==2' >/dev/null
    git switch -q --detach "$approved"
    git branch -f master "$approved"
    git branch -f map/proof "$sha"
    git switch -q map/proof
    refused pass
    proof_cmd q c unrelated >/dev/null
    refused proof_cmd q c --file docs/quests/q2/quest.json --base map/proof
    proof_cmd map start proof >/dev/null
    opening
    capture
    attempt | jq -e '.event=="wave_pass" and .next_wave==2' >/dev/null
  )

  exit 0
  fi
  W=2
  proof_cmd q c --file docs/quests/q2/quest.json --base map/proof >/dev/null
  git switch -qc quest/q2
  echo complete >final
  git add final && git commit -qm final
  PI_SESSION_ID=terminal-author proof_cmd q q2 n node-terminal e handoff --commit HEAD --reason built >/dev/null
  ship_node node-terminal
  git switch -q map/proof
  git merge -q --no-ff -m combined quest/q2
  sha=$(git rev-parse HEAD)
  BP3_DECIDER=bp3.replace proof_cmd map merged proof --quest q2 --commit "$sha" --reason combined >/dev/null
  preview() { proof_cmd release --map proof --dry-run --no-gh --no-deploy; }
  refused preview
  combined() {
    opening
    capture
    jq '{binding,revision:.candidate.source,baseline:.candidate.reference,series:[]}' "$cap/open" >"$evidence_dir/checks.json"
    jq --arg hash "$(openssl dgst -sha256 <"$evidence_dir/checks.json" | awk '{print $NF}')" \
      '.files["checks.json"]=$hash' "$evidence_dir/retained.json" >"$cap/combined"
    mv "$cap/combined" "$evidence_dir/retained.json"
    jq '{phase:"gate",attempt,gate:"gate.json",checks:"checks.json"}' "$cap/open" >"$index"
  }
  # Exercise checkout refusal in the install repo; the later positive
  # pass must still work after the hooks are removed.
  if [[ $scenario == install ]]; then
  opening
  capture
  refused attempt
  combined
  echo ' ' >>"$evidence_dir/checks.json"
  refused attempt
  test ! -e "$evidence_dir/desk"
  combined
  hook=$(git rev-parse --git-path hooks/post-checkout)
  printf '%s\n' '#!/bin/sh' "git update-ref refs/heads/master $(git commit-tree 'HEAD^{tree}' -m fork)" >"$hook"
  chmod +x "$hook"
  out=$(attempt) && fail "fork during checkout survived"
  jq -e '.error.code=="E_NOT_FAST_FORWARD" and (has("prompt_stub")|not)' <<<"$out" >/dev/null
  test ! -e "$evidence_dir/desk"
  git branch -f master "$approved"
  combined
  printf '%s\n' '#!/bin/sh' 'echo changed >>final' >"$hook"
  out=$(attempt) && fail "dirty review dispatched"
  jq -e '.error.code=="E_WORKTREE" and (has("prompt_stub")|not)' <<<"$out" >/dev/null
  grep -q changed "$evidence_dir/desk/final"
  for sibling in review.md checks.json; do
    combined
    printf '%s\n' '#!/bin/sh' "echo changed >>../$sibling" >"$hook"
    out=$(attempt) && fail "changed $sibling dispatched"
    jq -e '.error.code=="E_INVALID_SPEC" and (has("prompt_stub")|not)' <<<"$out" >/dev/null
    test ! -e "$evidence_dir/desk"
  done
  rm "$hook"
  fi
  if [[ $scenario == challenge ]]; then
  combined
  refused proof_cmd q q2 c other --kind code --depends-on node-terminal
  attempt >"$cap/pending"
  refused proof_cmd q q2 c other --kind code --depends-on node-terminal
  jq -e '.event=="review_pending" and .next_wave==2 and (.prompt_stub|split("\n")|length)==4' "$cap/pending" >/dev/null
  desk=$(jq -er .desk "$cap/pending")
  test "$(git -C "$desk" rev-parse HEAD)" = "$sha"
  ! git -C "$desk" symbolic-ref -q HEAD || fail "review not detached"
  test "$(openssl dgst -md5 <"$(jq -r .brief_path "$cap/pending")" | awk '{print $NF}')" = "$(jq -r .brief_digest "$cap/pending")"
  refused attempt
  fi
  challenge() {
    local child=$1 verdict=$2
    jq --arg child "$child" --slurpfile op "$cap/open" \
      '{attempt,pending,binding:$op[0].binding,brief_digest,child_id:$child}' "$cap/pending" >"$evidence_dir/dispatch.json"
    jq --arg child "$child" --arg mode "$verdict" \
      '{child_id:$child,brief_digest,answer:{role:"red-chair",binding:.desk,verdict:"ship",
        assumption:"terminal consumes source",probe:"trace source into fixture-gate",observation:"gate checks source",
        proof:{kind:"source",path:"source",first:1,last:1,excerpt:"yes"},uncertainty:"other inputs",
        findings:(if $mode=="block" then [{severity:"major",rule:"red-chair.interaction",
        mechanical:false,owner_class:false,detail:"terminal does not read source"}] else [] end)}}' \
      "$cap/pending" >"$evidence_dir/review.json"
    jq --arg a "$(openssl dgst -sha256 <"$evidence_dir/dispatch.json" | awk '{print $NF}')" \
       --arg b "$(openssl dgst -sha256 <"$evidence_dir/review.json" | awk '{print $NF}')" \
       '{binding,files:{"dispatch.json":$a,"review.json":$b}}' "$cap/open" >"$evidence_dir/review-retained.json"
    jq '{attempt,phase:"review",review:"review.json"}' "$cap/open" >"$index"
  }
  review() {
    combined
    attempt >"$cap/pending"
    challenge "$@"
  }
  if [[ $scenario == challenge ]]; then
  challenge first block
  out=$(attempt) && fail "major with ship passed"
  jq -e '.error.code=="E_VERIFY_FAILED"' <<<"$out" >/dev/null
  refused attempt
  review first ship
  refused attempt
  review terminal-author ship
  refused attempt
  review not-launched ship
  refused attempt
  review drift ship
  git branch -f master "$sha"
  refused attempt
  git branch -f master "$approved"
  refused attempt
  review drift ship
  refused attempt
  fi
  # Keep the lost-dispatch chain together in the recovery repo. Its
  # successful challenge below proves a fresh identity can still ship.
  if [[ $scenario == recovery ]]; then
  review lostlaunch block
  mv "$evidence_dir/dispatch.json" "$cap/lost"
  refused attempt
  echo '{"phase":"open"}' >"$index"
  refused attempt
  mv "$cap/lost" "$evidence_dir/dispatch.json"
  challenge lostlaunch ship
  refused attempt
  review lostlaunch ship
  refused attempt
  review restored-A ship
  mv "$evidence_dir/dispatch.json" "$cap/launch"
  rm "$evidence_dir/review.json"
  refused attempt
  echo '{"phase":"open"}' >"$index"
  echo '{"child_id":"late-B"}' >"$evidence_dir/review.json"
  refused attempt
  mv "$cap/launch" "$evidence_dir/dispatch.json"
  challenge restored-A ship
  review late-B ship
  refused attempt
  review result-B ship
  jq 'del(.brief_digest) | .child_id="dispatch-A"' "$evidence_dir/dispatch.json" >"$cap/partial"
  mv "$cap/partial" "$evidence_dir/dispatch.json"
  refused attempt
  review dispatch-A ship
  refused attempt
  review " padded " ship
  refused attempt
  fi
  if [[ $scenario == install || $scenario == recovery || $scenario == preview ]]; then
    review "$scenario" ship
    attempt | jq -e '.technical_eligibility' >/dev/null
  else
  review independent ship
  cp "$index" "$cap/valid"
  jq '.attempt+=1' "$cap/valid" >"$index"
  refused attempt
  cp "$cap/valid" "$index"
  attempt | jq -e '.event=="wave_pass" and .next_wave==3 and .technical_eligibility' >/dev/null
  refused attempt
  review another ship
  attempt | jq -e '.event=="wave_pass" and .next_wave==3' >/dev/null
  if [[ $scenario == challenge ]]; then
    # Cancel after the release lifecycle read, before proof validation.
    mkdir "$cap/cancel"
    cat >"$cap/cancel/git" <<'GIT'
#!/bin/sh
set -eu
case " $* " in
  *' for-each-ref '*' refs/heads/map/proof ')
    if mkdir "$once" 2>/dev/null; then
      PATH="$original" "$candidate" map cancel proof --reason race </dev/null >"$once/result"
    fi ;;
esac
exec "$real" "$@"
GIT
    chmod +x "$cap/cancel/git"
    real=$(command -v git)
    saved_path=$PATH
    if original="$saved_path" PATH="$cap/cancel:$PATH" real="$real" candidate="$bin" once="$cap/once" \
      BP3_DECIDER=human proof_cmd release --map proof --no-gh --no-deploy >"$cap/canceled"; then
      fail "promotion after cancellation"
    fi
    jq -e '.ok==false and .error.code=="E_ILLEGAL_EDGE"' "$cap/canceled" >/dev/null
    jq -e '.ok' "$cap/once/result" >/dev/null
    proof_cmd map r proof | jq -e '.map_events[-1].edge=="cancel"' >/dev/null
    test "$(git rev-parse master)" = "$approved"
    exit 0
  fi
  fi
  promote() { BP3_DECIDER=human proof_cmd release --map proof --no-gh "$@"; }
  if [[ $scenario == install ]]; then
    # Exercise restored refs before the clean owner-only install.
    unrelated=$(git commit-tree "$approved^{tree}" -p "$approved" -m unrelated)
  git switch -q --detach "$sha"
  git branch -f map/proof "$sha^"
  refused promote --no-deploy
  git branch -f map/proof "$sha"
  git switch -q map/proof
  refused preview
  refused promote --no-deploy
  review restored-source ship
  attempt | jq -e '.event=="wave_pass" and .next_wave==3' >/dev/null
  # Return a genuinely displaced ref value, restoring the branch BEFORE
  # bp3 receives it. Error settlement must not trust a second observation.
  mkdir "$cap/interpose"
  cat >"$cap/interpose/git" <<'GIT'
#!/bin/sh
set -eu
case " $* " in
  *' for-each-ref '*' refs/heads/master ')
    if mkdir "$barrier" 2>/dev/null; then
      "$real" update-ref refs/heads/master "$moved" "$base"
      observed=$("$real" "$@")
      "$real" update-ref refs/heads/master "$base" "$moved"
      printf '%s\n' "$observed"
      exit 0
    fi ;;
esac
exec "$real" "$@"
GIT
  chmod +x "$cap/interpose/git"
  real=$(command -v git)
  PATH="$cap/interpose:$PATH" real="$real" moved="$unrelated" base="$approved" barrier="$cap/moved" \
    refused promote --no-deploy
  test -d "$cap/moved"
  test "$(git rev-parse master)" = "$approved"
  refused preview
  refused promote --no-deploy
  review after-restoration ship
  attempt | jq -e '.event=="wave_pass" and .next_wave==3' >/dev/null
    git branch -D master >/dev/null
    refused promote --no-deploy
    git branch master "$approved"
    refused preview
    refused promote --no-deploy
    review restored-target ship
    attempt | jq -e '.technical_eligibility' >/dev/null
    git switch -q master
    export PREFIX="$cap" BP3_RELEASE_ARTIFACT="$bin"
    refused proof_cmd release --map proof --no-gh
    test ! -e "$cap/calls"
    promote | jq -e --arg p "$cap" '.ok and .installed_prefix==$p' >/dev/null
    if promote >"$cap/again"; then fail "double promotion"; fi
    jq -e '.error.code=="E_ILLEGAL_EDGE"' "$cap/again" >/dev/null
    test "$(tr -d '\n' <"$cap/calls")" = installed
    exit 0
  fi
  if [[ $scenario == recovery ]]; then
    hook=$(git rev-parse --git-path hooks/reference-transaction)
    cat >"$hook" <<'HOOK'
#!/bin/sh
# A failed or interrupted parent must not leave Git waiting forever.
barrier() {
  touch "$BARRIER/$1" || exit 1
  n=400
  while ! test -f "$BARRIER/$2"; do
    test -d "$BARRIER" && test "$n" -gt 0 || exit 1
    n=$((n-1))
    sleep 0.05
  done
}
if test "$1" = prepared && grep -q 'refs/heads/master' && test -n "$BARRIER"; then
  barrier ready go
elif test "$1" = committed && test -n "$BARRIER"; then
  barrier done exit
fi
HOOK
    chmod +x "$hook"
    wait_file() {
      for ((i=0; i<400; i++)); do test ! -f "$1" || return 0; sleep 0.05; done
      fail "missing barrier $1"
    }
    BARRIER="$cap" HOME="$work/proof-home" BP3_DB="$work/proof.sqlite" BP3_ROOT="$PWD" \
      BP3_DESKS_DIR="$work/proof-desks" BP3_DECIDER=human "$bin" release --map proof --no-gh --no-deploy >"$cap/result" &
    owner=$!
    wait_file "$cap/ready"
    refused proof_cmd map cancel proof --reason raced
    refused proof_cmd q d q2 --reason raced
    refused proof_cmd q q2 c repair --kind code --depends-on node-terminal
    touch "$cap/go"
    wait_file "$cap/done"
    kill -9 "$owner"
    wait "$owner" 2>/dev/null || :
    touch "$cap/exit"
    rm "$hook"
    stamped=$(git rev-parse master)
    test "$(git rev-parse master^)" = "$sha"
    tag=$(git tag)
    obj=$(git rev-parse "refs/tags/$tag")
    git tag -d "$tag" >/dev/null
    refused promote --no-deploy
    refused proof_cmd map cancel proof --reason interrupted
    refused proof_cmd q d q2 --reason interrupted
    git update-ref "refs/tags/$tag" "$obj"
    echo dirty >>final
    promote --no-deploy | jq -e --arg s "$stamped" '.ok and .recovered and .commit==$s' >/dev/null
    grep -q dirty final
    refused promote --no-deploy
    proof_cmd map r proof | jq -e '[.map_events[]|select(.edge=="promote")]|length==1' >/dev/null
    test "$(git rev-parse master)" = "$stamped"
    exit 0
  fi
  if [[ $scenario == preview ]]; then
  # Preview is repeatable and cannot claim or confer release authority.
  proof_cmd map r proof | jq '.map_events' >"$cap/events"
  for _ in 1 2; do
    preview | jq -e --arg source "$sha" --arg base "$approved" '
      .ok and .dry_run and .strategy=="fast_forward" and .commit==$source and
      .target_tip==$base and .target_ref=="refs/heads/master" and .reviewed_pass>0 and
      (.graph_digest|length)>0 and (.stamp_plan|length)==3 and
      all(.stamp_plan[]; (.sha256|length)==64) and .ready_to_release and (.worktree_blockers==[])' >/dev/null
  done
  refused proof_cmd release --map proof --no-gh --no-deploy --ack-session absent --ack-step 1 \
    --preview-digest 00000000000000000000000000000000
  preview | jq -e '.ready_to_release' >/dev/null
  git branch alternate "$approved"
  refused proof_cmd release --map proof --dry-run --target alternate
  refused proof_cmd release q2 --dry-run
  refused proof_cmd release --commit "$sha" --dry-run
  descendant=$(git commit-tree "$sha^{tree}" -p "$sha" -m descendant)
  refused proof_cmd release --commit "$descendant" --dry-run
  unrelated=$(git commit-tree "$approved^{tree}" -p "$approved" -m unrelated)
  proof_cmd release --commit "$unrelated" --dry-run | jq -e '.ok' >/dev/null
  refused proof_cmd release --commit "$partial" --dry-run
  fork=$(git commit-tree "$partial^{tree}" -p "$partial" -m fork)
  refused proof_cmd release --commit "$fork" --dry-run
  git branch carried "$sha"
  refused proof_cmd release --commit "$unrelated" --target carried --dry-run
  BP3_DECIDER=human refused proof_cmd release --commit "$unrelated" --target carried --no-gh --no-deploy
  test "$(git rev-parse carried)" = "$sha"
  test -z "$(git tag)"
  git branch -f master "$unrelated"
  if preview >"$cap/diverged"; then fail "reviewed merge permitted"; fi
  jq -e '.error.code=="E_NOT_FAST_FORWARD"' "$cap/diverged" >/dev/null
  git branch -f master "$approved"
  proof_cmd map r proof | jq '.map_events' | cmp "$cap/events" -
  else
  # Reject a real CAS under unchanged refs. The same pass cannot be replayed.
  hook=$(git rev-parse --git-path hooks/reference-transaction)
  printf '%s\n' '#!/bin/sh' "test \"\$1\" != prepared" >"$hook"
  chmod +x "$hook"
  if promote --no-deploy >"$cap/failed"; then fail "ignored failed CAS"; fi
  rm "$hook"
  jq -e '.error.code=="E_STALE_WORLD"' "$cap/failed" >/dev/null
  if promote --no-deploy >"$cap/closed"; then fail "replayed spent proof"; fi
  jq -e '.error.code=="E_NOT_READY"' "$cap/closed" >/dev/null
  test "$(git rev-parse master)" = "$approved"
  test -z "$(git tag)"
  review after-cas ship
  attempt | jq -e '.event=="wave_pass" and .next_wave==3' >/dev/null
  prior=$sha
  replace() { proof_cmd map merged proof --quest q2 --commit HEAD --reason repair "$@"; }
  refused replace
  refused proof_cmd release --map proof --no-gh --no-deploy
  refused proof_cmd q q2 c other --kind code --depends-on exp-terminal
  proof_cmd map r proof | jq -e '[.map_events[]|select(.decider=="bp3.reframe")]|length==1' >/dev/null
  refused proof_cmd release --map proof --dry-run
  echo '{"phase":"open"}' >"$index"
  refused attempt
  refused proof_cmd q q2 c repair --kind direct --depends-on node-terminal
  refused proof_cmd q q2 c repair --kind code
  proof_cmd q q2 c repair --kind code --depends-on node-terminal,exp-terminal |
    jq -e '.deps == ["node-terminal"]' >/dev/null
  refused proof_cmd release --map proof --dry-run
  echo '{"phase":"open"}' >"$index"
  refused attempt
  git switch -q quest/q2
  git merge -q --ff-only map/proof
  echo corrected >final
  git commit -qam repair
  proof_cmd q q2 n repair e handoff --commit HEAD --reason corrected >/dev/null
  git switch -q map/proof
  git merge -q --no-ff -m corrected quest/q2
  refused replace --supersedes "$prior"
  prep=$(proof_cmd q q2 n repair prepare-grades --attempt 1)
  brief=$(jq -er '.grade_prep.roles[]|select(.role=="correctness").brief_path' <<<"$prep")
  grep -Fq '**prove by:** true' "$brief"
  if grep -q 'not found in quest.json' "$brief"; then fail "lost correction scope"; fi
  fixture_grade proof_q q2 n repair e grade --verdict ship --reason fixture \
    --release-desk "$(jq -er .grade_prep.run_id <<<"$prep")" >/dev/null
  refused replace --supersedes "$approved"
  echo ungraded >source
  git commit -qam tamper --amend
  refused replace --supersedes "$prior"
  git reset -q --hard "$prior"
  git merge -q --no-ff -m corrected quest/q2
  sha=$(git rev-parse HEAD)
  replace --supersedes "$prior" >/dev/null
  refused replace --supersedes "$prior"
  proof_cmd map r proof | jq -e '[.map_events[]|select(.edge=="quest_merged" and .quest=="q2")]|length==2' >/dev/null
  review refreshed ship
  attempt | jq -e '.event=="wave_pass" and .next_wave==3' >/dev/null
  proof_cmd q q2 c outside --kind code --depends-on node-terminal >/dev/null
  git switch -q quest/q2
  git merge -q --ff-only map/proof
  echo unrelated >" final"
  git add " final" && git commit -qm outside
  proof_cmd q q2 n outside e handoff --commit HEAD --reason outside >/dev/null
  ship_node outside
  git switch -q map/proof
  git merge -q --no-ff -m outside quest/q2
  refused replace --supersedes "$sha"

  exit 0
  fi
  # A commitless member is protected by name, even through another map.
  ledger=shared
  git switch -q master
  mkdir -p docs/maps/{ordinary,reviewed}
  for name in ordinary reviewed; do
    track=core
    if test "$name" = reviewed; then track=integration; fi
    jq --arg id "$name" --arg t "$track" '
      .id=$id | .tracks=[{id:$t,title:"Only"}] | .quests=[{slug:"q1",track:$t,summary:"shared",owns:[]}]' \
      docs/maps/proof/map.json >"docs/maps/$name/map.json"
  done
  git add docs/maps && git commit -qm shared
  git branch map/ordinary
  git branch map/reviewed
  proof_cmd q c q1 >/dev/null
  proof_cmd q q1 c av --kind human-actor >/dev/null
  BP3_DECIDER=human proof_cmd q q1 n av e approve --reason fixture >/dev/null
  proof_cmd map start ordinary >/dev/null
  proof_cmd release --map ordinary --dry-run | jq -e '.promoted_quests==["q1"]' >/dev/null
  mkdir "$work/activation"
  cat >"$work/activation/git" <<'EOF'
#!/bin/sh
case " $* " in
  *' update-ref --stdin '*)
    "$candidate" map start reviewed >"$activation" </dev/null
    exit 1 ;;
esac
exec "$real" "$@"
EOF
  chmod +x "$work/activation/git"
  real=$(command -v git)
  PATH="$work/activation:$PATH" real="$real" candidate="$bin" activation="$cap/raced" \
    BP3_DECIDER=human refused proof_cmd release --map ordinary --no-gh --no-deploy
  jq -e '.error.code=="E_STALE_WORLD"' "$cap/raced" >/dev/null
  proof_cmd map r reviewed | jq -e '.map_events==[]' >/dev/null
  proof_cmd map start reviewed >/dev/null
  refused proof_cmd release --map ordinary --dry-run

  # Ordinary maps can record a reachable declared merge without a quest ledger.
  ledger=legacy-merge
  proof_cmd map start ordinary >/dev/null
  proof_cmd map merged ordinary --quest q1 --commit HEAD --reason recorded >/dev/null
  BP3_DECIDER=human proof_cmd release --map ordinary --no-gh --no-deploy |
    jq -e '.ok and .map_status=="landed" and .promoted_quests==["q1"]' >/dev/null
}

# Separate repos and ledgers, including independent positive proof chains.
for scenario in evidence terminal challenge promotion preview recovery install; do
  proof_cases "$scenario" &
  proof_pids+=("$!")
done

# 0. Clean-slate SQLite active map: before start, zero-arg `bp3 map r` refuses E_NOT_FOUND; `bp3 map start demo` activates in SQLite keeping map.json untouched (proposed), and is idempotent
rc=0; out=$(bp3_cmd map r 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "no active map rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "no active map code: $out"

out=$(bp3_cmd map start demo)
echo "$out" | jq -e '.ok == true and .map == "demo" and .status == "active" and .event == "start" and .wave == 1 and .idempotent == false' >/dev/null || fail "map start: $out"
out2=$(bp3_cmd map start demo)
echo "$out2" | jq -e '.ok == true and .map == "demo" and .status == "active" and .idempotent == true' >/dev/null || fail "map start idempotent: $out2"
[ -z "$(git -C "$repo" diff -- docs/maps/demo/map.json)" ] || fail "map start dirtied map.json"
jq -e '.status == "proposed"' "$repo/docs/maps/demo/map.json" >/dev/null || fail "map.json must stay proposed after start"

# 1. list & ls aliases + table format (reflects SQLite active status)
out=$(bp3_cmd map list)
echo "$out" | jq -e '.ok == true and (.maps | length) == 1 and .maps[0].id == "demo" and .maps[0].status == "active" and .maps[0].quests_icebox == 1' >/dev/null || fail "map list: $out"
out_ls=$(bp3_cmd map ls)
echo "$out_ls" | jq -e '.ok == true and .maps[0].id == "demo"' >/dev/null || fail "map ls: $out_ls"
bp3_cmd map list --format table | grep -q "demo" || fail "map list table"

# 2. r & read aliases (auto-select sole SQLite active map; omitted shared_context -> null)
out=$(bp3_cmd map r)
echo "$out" | jq -e '.ok == true and .map.id == "demo" and .map.status == "active" and .map.shared_context == null and (.waves[0] | index("q1") != null) and (.waves[1] == ["q3"]) and (.icebox | length == 1)' >/dev/null || fail "map r: $out"
out_read=$(bp3_cmd map read)
echo "$out_read" | jq -e '.ok == true and .map.id == "demo"' >/dev/null || fail "map read: $out_read"
bp3_cmd map r --format table | grep -q "q1" || fail "map r table"

# 3. Explicit missing --branch fails loud with exit 2 (E_NOT_FOUND)
rc=0; out=$(bp3_cmd map r demo --branch no-such-branch 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "missing --branch rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "missing --branch code: $out"

# 4. check & wave pass with README.md in overlap_files; wave partitions manual_ready & needs_framing
out=$(bp3_cmd map check)
echo "$out" | jq -e '.ok == true and (.errors | length) == 0' >/dev/null || fail "map check clean: $out"
out=$(bp3_cmd map wave)
echo "$out" | jq -e '.ok == true and ([.launchable[].slug] == ["q-human","q1","q2"]) and ([.manual_ready[].slug] == ["q-manual"]) and (.needs_framing == ["q-planned"]) and (.next_wave_preview == ["q3"]) and (.launchable[] | select(.slug=="q1") | .has_quest_json == true)' >/dev/null || fail "map wave initial: $out"

# 4b. bp3 map unlock: refuses E_HUMAN_REQUIRED without BP3_DECIDER=human; with human moves q-manual -> launchable
rc=0; out=$(bp3_cmd map unlock demo --quest q-manual --reason "ready" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "unlock without human rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "unlock human code: $out"
out=$(BP3_DECIDER=human bp3_cmd map unlock demo --quest q-manual --reason "hardware online")
echo "$out" | jq -e '.ok == true and .map == "demo" and .event == "quest_unlocked" and .quest == "q-manual"' >/dev/null || fail "map unlock: $out"
bp3_cmd map wave demo | jq -e '.ok == true and ([.launchable[].slug] | index("q-manual") != null) and (.manual_ready == [])' >/dev/null || fail "unlocked q-manual not launchable"

# 5. Ambiguous SQLite active maps -> exit 2 (E_AMBIGUOUS_MAP), explicit slug still works; cancel is terminal
mkdir -p "$repo/docs/maps/demo2"
sed 's/"id": "demo"/"id": "demo2"/' "$repo/docs/maps/demo/map.json" > "$repo/docs/maps/demo2/map.json"
bp3_cmd map start demo2 >/dev/null
rc=0; out=$(bp3_cmd map r 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "ambiguous map rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_AMBIGUOUS_MAP"' >/dev/null || fail "ambiguous map code: $out"
bp3_cmd map r demo | jq -e '.ok == true and .map.id == "demo"' >/dev/null || fail "explicit slug with 2 active maps"
bp3_cmd map cancel demo2 --reason "drop demo2" | jq -e '.ok == true and .status == "canceled" and .event == "cancel"' >/dev/null || fail "cancel demo2"
rc=0; out=$(bp3_cmd map start demo2 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "restart canceled map rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_ILLEGAL_EDGE"' >/dev/null || fail "restart canceled map code: $out"
rm -rf "$repo/docs/maps/demo2"

# 6. Same-wave owns overlap outside overlap_files -> exit 1 on BOTH check and wave
jq '(.quests[] | select(.slug=="q2") | .owns) += ["src/core/types.ml"]' "$repo/docs/maps/demo/map.json" > "$work/ov.json"
mv "$work/ov.json" "$repo/docs/maps/demo/map.json"
rc=0; out=$(bp3_cmd map check demo 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "overlap check rc=$rc: $out"
echo "$out" | jq -e '.ok == false and any(.errors[]; .code == "E_OWNS_OVERLAP")' >/dev/null || fail "overlap check json: $out"
rc=0; out=$(bp3_cmd map wave demo 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "overlap wave rc=$rc: $out"
echo "$out" | jq -e '.ok == false and any(.errors[]; .code == "E_OWNS_OVERLAP")' >/dev/null || fail "overlap wave json: $out"
git -C "$repo" checkout -- docs/maps/demo/map.json

# 7. desk prepare --map demo + --quest q1 --base map/demo + invalid --base refusal
rc=0; out=$(bp3_cmd harness desk prepare --quest q1 --base bogus-ref 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "invalid --base rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "invalid --base code: $out"

MDESK=$(bp3_cmd harness desk prepare --map demo | jq -r .path)
[ -d "$MDESK" ] || fail "map desk missing: $MDESK"
[ "$(git -C "$MDESK" rev-parse --abbrev-ref HEAD)" = "map/demo" ] || fail "map desk branch wrong"
# Add a marker commit on map/demo to prove --base map/demo starts from map/demo, not master
printf 'map-base\n' > "$MDESK/map-marker.txt"
git -C "$MDESK" add map-marker.txt && git -C "$MDESK" commit -qm "map marker"

QDESK=$(bp3_cmd harness desk prepare --quest q1 --base map/demo | jq -r .path)
[ -f "$QDESK/map-marker.txt" ] || fail "quest desk did not branch from map/demo"
bp3_cmd map r demo | jq -e 'any(.map_events[]; .edge == "quest_started" and .quest == "q1")' >/dev/null || fail "desk prepare --base map/demo did not record quest_started"

# 8. Live transitions: active -> blocked (starves q3 + guards cancel) -> ready_to_promote (holds Wave 2) -> merged into map/demo -> landed_in_map (unlocks q3!)
bp3_cmd q c --file docs/quests/q1/quest.json >/dev/null
bp3_cmd map r demo | jq -e '.map.map_branch == "map/demo" and (.in_flight == ["q1"])' >/dev/null || fail "q1 active in_flight"
bp3_cmd q q1 n n1 e block --reason "wait" >/dev/null
bp3_cmd map r demo | jq -e '.starved == [{"blocked":"q1","starved":["q3"]}]' >/dev/null || fail "blocked q1 starves q3"
# cancel refuses E_HUMAN_REQUIRED while a quest is blocked
rc=0; out=$(bp3_cmd map cancel demo --reason "abort" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "cancel blocked map without human rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "cancel blocked map code: $out"
BP3_DECIDER=human bp3_cmd q q1 n n1 e resume --reason "go" >/dev/null

mkdir -p "$QDESK/src/core"
printf 'let x = 1\n' > "$QDESK/src/core/x.ml"
git -C "$QDESK" add src/core/x.ml && git -C "$QDESK" commit -qm "q1 work"
Q1_SHA=$(git -C "$QDESK" rev-parse HEAD)
(cd "$QDESK" && BP3_ROOT="$QDESK" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" q q1 n n1 e handoff --commit "$Q1_SHA" --reason "done" >/dev/null)

# All nodes landed, not merged into map/demo yet -> ready_to_promote (holds q3!)
bp3_cmd map r demo | jq -e '.ready_to_promote == ["q1"] and (.landed_in_map == []) and (.ready | index("q3") == null)' >/dev/null || fail "q1 ready_to_promote holds q3"

# Recording unmerged SHA via `bp3 map merged` triggers W_MAP_MERGE_DRIFT and stays ready_to_promote!
bp3_cmd map merged demo --quest q1 --commit "$Q1_SHA" --reason "premature record" | jq -e '.ok == true and .event == "quest_merged"' >/dev/null || fail "map merged drift setup"
bp3_cmd map check demo | jq -e 'any(.warnings[]; .code == "W_MAP_MERGE_DRIFT" and .facts.quest == "q1")' >/dev/null || fail "missing W_MAP_MERGE_DRIFT for unmerged sha"
bp3_cmd map r demo | jq -e '.ready_to_promote == ["q1"] and (.landed_in_map == [])' >/dev/null || fail "unmerged sha must stay ready_to_promote"

# Merge quest/q1 into map/demo and record real merge SHA + wave-pass -> q1 flips to landed_in_map, W_MAP_MERGE_DRIFT clears, wave advances to 2!
git -C "$MDESK" merge --no-ff -qm "merge q1" quest/q1
M1_SHA=$(git -C "$MDESK" rev-parse HEAD)
bp3_cmd map merged demo --quest q1 --commit "$M1_SHA" --reason "merged q1" | jq -e '.ok == true and .event == "quest_merged"' >/dev/null || fail "map merged real"
bp3_cmd map wave-pass demo --wave 1 --commit "$M1_SHA" --reason "wave 1 warden green" | jq -e '.ok == true and .event == "wave_pass" and .wave == 1 and .next_wave == 2' >/dev/null || fail "map wave-pass"
bp3_cmd map check demo | jq -e 'all(.warnings[]; .code != "W_MAP_MERGE_DRIFT")' >/dev/null || fail "W_MAP_MERGE_DRIFT did not clear after real merge"
bp3_cmd map r demo | jq -e '.landed_in_map == ["q1"] and .map.current_wave == 2' >/dev/null || fail "q1 landed_in_map + wave 2"

# Commit-less human-actor quest q-human approved via BP3_DECIDER=human -> immediately landed_in_map, unlocking q3!
bp3_cmd q c q-human >/dev/null
bp3_cmd q q-human c av1 --kind human-actor >/dev/null
BP3_DECIDER=human bp3_cmd q q-human n av1 e approve --reason "ran AV" >/dev/null
bp3_cmd map r demo | jq -e '(.landed_in_map | sort) == ["q-human","q1"] and (.ready | index("q3") != null)' >/dev/null || fail "q-human landed_in_map unlocks q3"
bp3_cmd map wave demo | jq -e '.ok == true and (.launchable[] | select(.slug=="q3") | .desk_cmd == "bp3 harness desk prepare --quest q3 --base map/demo")' >/dev/null || fail "wave desk_cmd includes --base map/demo"

# 9. Diagrams: ascii, mermaid, json (no shared_context -> empty shared_diagrams)
bp3_cmd map diagram demo --format ascii | grep -q "map demo diagram" || fail "diagram ascii"
bp3_cmd map diagram demo --format mermaid | grep -q "graph LR" || fail "diagram mermaid"
bp3_cmd map diagram demo --format json | jq -e '.ok == true and .map == "demo" and (.ascii | length > 0) and (.mermaid | length > 0) and .shared_diagrams == [] and .rollup.map.shared_context == null' >/dev/null || fail "diagram json"

# 10. W_ICEBOX_PROMOTED warning when icebox file has promoted: set
printf '{"version":1,"slug":"2026-11-30-ice","status":"promoted","date":"2026-11-30","promoted":"docs/quests/q-ice/quest.json","title":"ice"}\n' > "$repo/docs/icebox/2026-11-30-ice.json"
bp3_cmd map check demo | jq -e '.ok == true and any(.warnings[]; .code == "W_ICEBOX_PROMOTED")' >/dev/null || fail "W_ICEBOX_PROMOTED"

# 10b. bp3 map r|read --fast: skips W_VERSION_AHEAD + Quest_map.check warnings while matching evaluate rollup; non-read verbs refuse E_USAGE
bp3_cmd q c unrelated-v99 >/dev/null
bp3_cmd q unrelated-v99 c n1 >/dev/null
sqlite3 "$work/bp3.sqlite" "
  INSERT INTO ledger_events(repo_id,quest,node,seq,ts,edge,from_st,to_st,cycle,commit_sha,verdict,reason,harness,model,decider,bp3_version,run_id,checkpoint,extra_json)
  SELECT repo_id,'unrelated-v99','n1',2,'2026-01-01T00:00:00Z','note','todo','todo',1,NULL,NULL,'v99 stamp','t','t','agent','99.0.0','',NULL,'{}'
  FROM nodes WHERE quest='unrelated-v99' AND node='n1';
"

slow_json=$(bp3_cmd map r demo)
echo "$slow_json" | jq -e '.ok == true and any(.warnings[]; (.code? // "") == "W_ICEBOX_PROMOTED") and any(.warnings[]; . == "W_VERSION_AHEAD")' >/dev/null || fail "default map r missing W_ICEBOX_PROMOTED or W_VERSION_AHEAD: $slow_json"

fast_json=$(bp3_cmd map r demo --fast)
echo "$fast_json" | jq -e '.ok == true and .warnings == []' >/dev/null || fail "map r --fast must emit empty warnings: $fast_json"
jq -en --argjson slow "$slow_json" --argjson fast "$fast_json" '($slow | del(.warnings)) == ($fast | del(.warnings))' >/dev/null || fail "map r --fast rollup diverged from default map r"

bp3_cmd map read --fast | jq -e '.ok == true and .map.id == "demo" and .warnings == []' >/dev/null || fail "auto-selected map read --fast"
tbl_slow=$(bp3_cmd map r demo --format table)
tbl_fast=$(bp3_cmd map r demo --format table --fast)
[ "$tbl_slow" = "$tbl_fast" ] || fail "map r --format table --fast diverged"

for bad_args in "r demo --fast --fast" "check demo --fast" "wave demo --fast" "diagram demo --fast" "list --fast"; do
  rc=0
  # shellcheck disable=SC2086 # intentional word splitting of fixed fixture subcommand args
  out=$(bp3_cmd map $bad_args 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "bp3 map $bad_args rc=$rc: $out"
  echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "bp3 map $bad_args code: $out"
done

sqlite3 "$work/bp3.sqlite" "DELETE FROM ledger_events WHERE quest='unrelated-v99'; DELETE FROM nodes WHERE quest='unrelated-v99'; DELETE FROM quests WHERE slug='unrelated-v99';"
git -C "$repo" checkout -- docs/icebox/2026-11-30-ice.json

# 11. Read-only guarantee on main repo checkout
[ -z "$(git -C "$repo" status --porcelain)" ] || fail "bp3 map mutated main working tree"

# Release desks cleanly
bp3_cmd harness desk release --quest q1 >/dev/null
bp3_cmd harness desk release --map demo >/dev/null

# 12. bp3 release --map <slug> end-to-end fixture (full map promote only; --partial removed)
# Dedicated repositories, desks and DBs; propagate failures at the common join.
(
set -euo pipefail
rrepo="$work/rel_repo"
rdesks="$work/rel_desks"
mkdir -p "$rrepo/plans" "$rrepo/docs/maps/rel-demo" "$rrepo/docs/icebox" "$rdesks"
cp "$root/plans/default.yaml" "$rrepo/plans/"
printf '{"version":1,"repo":"rel-map-fx","lifecycle":"alpha"}\n' > "$rrepo/backpack.json"
printf '0.0.0\n' > "$rrepo/VERSION"

git -C "$rrepo" init -q -b master
git -C "$rrepo" config user.email "t@example.com"
git -C "$rrepo" config user.name "Tester"

rbp3() {
  (cd "$rrepo" && BP3_ROOT="$rrepo" BP3_DESKS_DIR="$rdesks" BP3_DB="$work/rel_bp3.sqlite" "$bin" "$@")
}

mkdir -p "$rrepo/docs/quests/w1a" "$rrepo/docs/quests/w1b" "$rrepo/docs/quests/w2" "$rrepo/docs/quests/q-can"
printf '{"version":1,"quest":"w1a","status":"proposed","date":"2026-11-30","title":"w1a","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$rrepo/docs/quests/w1a/quest.json"
printf '{"version":1,"quest":"w1b","status":"proposed","date":"2026-11-30","title":"w1b","tldr":"t","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$rrepo/docs/quests/w1b/quest.json"
printf '{"version":1,"quest":"w2","status":"proposed","date":"2026-11-30","title":"w2","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$rrepo/docs/quests/w2/quest.json"
printf '{"version":1,"quest":"q-can","status":"canceled","date":"2026-11-30","title":"q-can","tldr":"t","bump":"none","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$rrepo/docs/quests/q-can/quest.json"
printf '{"version":1,"slug":"2026-11-30-rel-ice","status":"frozen","date":"2026-11-30","promoted":null,"title":"ice"}\n' > "$rrepo/docs/icebox/2026-11-30-rel-ice.json"

cat > "$rrepo/docs/maps/rel-demo/map.json" <<'EOF'
{
  "version": 1,
  "id": "rel-demo",
  "title": "Release Demo Map",
  "tldr": "Initial release map tldr.",
  "context": "Verifies map release refusals, max-bump rollup, read-only map.json, and full cleanup.",
  "status": "proposed",
  "tracks": [
    {"id": "core", "title": "Core"}
  ],
  "quests": [
    {"slug": "w1a", "label": "1.1", "track": "core", "summary": "Wave 1 patch quest", "depends_on": [], "owns": ["src/a/**"]},
    {"slug": "w1b", "label": "1.2", "track": "core", "summary": "Wave 1 minor quest", "depends_on": [], "owns": ["src/b/**"]},
    {"slug": "w2", "label": "2.1", "track": "core", "summary": "Wave 2 follow-on", "depends_on": ["w1a", "w1b"], "owns": ["src/c/**"]},
    {"slug": "q-can", "label": "9.0", "track": "core", "summary": "Canceled slot", "depends_on": [], "owns": []},
    {"slug": "q-ice", "label": "9.1", "track": "core", "summary": "Frozen backlog", "depends_on": ["w2"], "owns": [], "icebox": ["docs/icebox/2026-11-30-rel-ice.json"], "trigger": "later"}
  ]
}
EOF
git -C "$rrepo" add -A && git -C "$rrepo" commit -qm "init release map fixture"

# desk prepare --map rel-demo auto-starts rel-demo in SQLite while keeping map.json proposed
RMDESK=$(rbp3 harness desk prepare --map rel-demo | jq -r .path)
[ -d "$RMDESK" ] || fail "rel-demo map desk missing"
rbp3 map r | jq -e '.ok == true and .map.id == "rel-demo" and .map.status == "active"' >/dev/null || fail "desk prepare --map did not auto-start rel-demo in SQLite"
jq -e '.status == "proposed"' "$rrepo/docs/maps/rel-demo/map.json" >/dev/null || fail "rel-demo map.json must stay proposed"

# 12a. Refuses without BP3_DECIDER=human (E_HUMAN_REQUIRED)
rc=0; out=$(rbp3 release --map rel-demo --no-gh 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "release --map without human rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "release --map human code: $out"

# 12b. Refuses dirty map/<slug> desk (E_DIRTY_TREE)
printf 'untracked\n' > "$RMDESK/dirty.tmp"
rc=0; out=$(BP3_DECIDER=human rbp3 release --map rel-demo --no-gh 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "dirty map desk rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_DIRTY_TREE"' >/dev/null || fail "dirty map desk code: $out"
rm -f "$RMDESK/dirty.tmp"

# 12c. Refuses 0 landed_in_map quests (E_NOT_READY)
rc=0; out=$(BP3_DECIDER=human rbp3 release --map rel-demo --no-gh 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "0 landed_in_map rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_NOT_READY"' >/dev/null || fail "0 landed_in_map code: $out"

# Complete Wave 1 (w1a patch + w1b minor) on quest desks off map/rel-demo and merge into map/rel-demo
for q in w1a w1b; do
  rbp3 q c "$q" >/dev/null
  rbp3 q "$q" c n1 --kind direct >/dev/null
  qdesk=$(rbp3 harness desk prepare --quest "$q" --base map/rel-demo | jq -r .path)
  mkdir -p "$qdesk/src/$q"
  printf '%s\n' "$q" > "$qdesk/src/$q/work.txt"
  git -C "$qdesk" add -A && git -C "$qdesk" commit -qm "$q work"
  qsha=$(git -C "$qdesk" rev-parse HEAD)
  (cd "$qdesk" && BP3_ROOT="$qdesk" BP3_DESKS_DIR="$rdesks" BP3_DB="$work/rel_bp3.sqlite" "$bin" q "$q" n n1 e handoff --commit "$qsha" --reason "done" >/dev/null)
  git -C "$RMDESK" merge --no-ff -qm "merge $q" "quest/$q"
  rbp3 harness desk release --quest "$q" >/dev/null
done

# 13. Full release refused with E_MAP_INCOMPLETE while w2 is unfinished; --partial is removed (E_USAGE exit 2)
rc=0; out=$(BP3_DECIDER=human rbp3 release --map rel-demo --no-gh 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "incomplete map rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_MAP_INCOMPLETE" and .error.facts.unfinished == ["w2"]' >/dev/null || fail "incomplete map facts: $out"
rc=0; out=$(BP3_DECIDER=human rbp3 release --map rel-demo --partial --no-gh 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "--partial must fail E_USAGE rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "--partial code: $out"

# 14. Finish Wave 2 (w2 patch) + edit map.json on map/rel-demo -> dry-run previews minor (max of patch, minor, patch), then full release flips w1a/w1b/w2 + map.json to landed once, updates SQLite maps.status='landed', tags v0.1.0, cleans desk & branch
rbp3 q c w2 >/dev/null
rbp3 q w2 c n1 --kind direct >/dev/null
q2desk=$(rbp3 harness desk prepare --quest w2 --base map/rel-demo | jq -r .path)
mkdir -p "$q2desk/src/c"
printf 'w2\n' > "$q2desk/src/c/work.txt"
git -C "$q2desk" add -A && git -C "$q2desk" commit -qm "w2 work"
q2sha=$(git -C "$q2desk" rev-parse HEAD)
(cd "$q2desk" && BP3_ROOT="$q2desk" BP3_DESKS_DIR="$rdesks" BP3_DB="$work/rel_bp3.sqlite" "$bin" q w2 n n1 e handoff --commit "$q2sha" --reason "done" >/dev/null)
git -C "$RMDESK" merge --no-ff -qm "merge w2" quest/w2
rbp3 harness desk release --quest w2 >/dev/null

# Edit tldr in map.json on map/rel-demo to prove map/<slug>-sourced map.json is preserved
jq '.tldr = "Updated on map branch."' "$RMDESK/docs/maps/rel-demo/map.json" > "$RMDESK/docs/maps/rel-demo/map.json.tmp"
mv "$RMDESK/docs/maps/rel-demo/map.json.tmp" "$RMDESK/docs/maps/rel-demo/map.json"
git -C "$RMDESK" add docs/maps/rel-demo/map.json && git -C "$RMDESK" commit -qm "update map tldr on map branch"

tbl=$(rbp3 release --map rel-demo --dry-run --no-gh --format table)
echo "$tbl" | grep -q "v0.1.0" || fail "table dry-run missing v0.1.0: $tbl"
echo "$tbl" | grep -q "rel-demo" || fail "table dry-run missing rel-demo: $tbl"
[ -z "$(git -C "$rrepo" tag -l v0.1.0)" ] || fail "dry-run created tag"

out=$(BP3_DECIDER=human rbp3 release --map rel-demo --no-gh)
echo "$out" | jq -e '.ok == true and .mode == "map" and .map == "rel-demo" and .bump == "minor" and .tag == "v0.1.0" and .map_status == "landed" and (.promoted_quests | sort) == ["w1a","w1b","w2"] and .branch_deleted == true' >/dev/null || fail "full map release: $out"
jq -e '.status == "landed"' "$rrepo/docs/quests/w1a/quest.json" >/dev/null || fail "w1a quest.json not landed"
jq -e '.status == "landed"' "$rrepo/docs/quests/w1b/quest.json" >/dev/null || fail "w1b quest.json not landed"
jq -e '.status == "landed"' "$rrepo/docs/quests/w2/quest.json" >/dev/null || fail "w2 quest.json not landed"
jq -e '.status == "landed" and .tldr == "Updated on map branch."' "$rrepo/docs/maps/rel-demo/map.json" >/dev/null || fail "full release map.json not landed or lost branch edit"
[ "$(sqlite3 "$work/rel_bp3.sqlite" "SELECT status FROM maps WHERE slug='rel-demo';")" = "landed" ] || fail "SQLite maps.status not landed"
[ "$(sqlite3 "$work/rel_bp3.sqlite" "SELECT COUNT(*) FROM map_events WHERE map_slug='rel-demo' AND edge='promote';")" = "1" ] || fail "missing map_events promote row"
[ "$(sqlite3 "$work/rel_bp3.sqlite" "SELECT COUNT(*) FROM ledger_events WHERE quest='w2' AND node='' AND edge='promote';")" = "1" ] || fail "w2 missing ledger promote edge"
[ ! -d "$RMDESK" ] || fail "full release did not remove map desk"
if git -C "$rrepo" rev-parse --verify -q refs/heads/map/rel-demo >/dev/null; then
  fail "full release did not delete map/rel-demo branch"
fi
[ "$(cat "$rrepo/VERSION")" = "0.1.0" ] || fail "VERSION not bumped to 0.1.0"

# Re-starting or preparing a desk for a landed map is strictly terminal (E_ILLEGAL_EDGE) without creating a desk
rc=0; out=$(rbp3 map start rel-demo 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "restart landed map rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_ILLEGAL_EDGE"' >/dev/null || fail "restart landed map code: $out"
rc=0; out=$(rbp3 harness desk prepare --map rel-demo 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "desk prepare landed map rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_ILLEGAL_EDGE"' >/dev/null || fail "desk prepare landed map code: $out"
[ ! -d "$RMDESK" ] || fail "desk prepare on landed map leaked worktree dir"

# 14b. Releasing a canceled map must refuse E_ILLEGAL_EDGE and never overwrite SQLite or map.json
mkdir -p "$rrepo/docs/maps/can-demo" "$rrepo/docs/quests/cq1"
printf '{"version":1,"quest":"cq1","status":"proposed","date":"2026-12-01","title":"cq1","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$rrepo/docs/quests/cq1/quest.json"
cat > "$rrepo/docs/maps/can-demo/map.json" <<'EOF'
{
  "version": 1,
  "id": "can-demo",
  "title": "Canceled Map",
  "tldr": "Verifies release refuses canceled map.",
  "context": "Terminal state invariant.",
  "status": "proposed",
  "tracks": [{"id": "core", "title": "Core"}],
  "quests": [{"slug": "cq1", "track": "core", "summary": "Q", "depends_on": [], "owns": ["src/cq/**"]}]
}
EOF
git -C "$rrepo" add -A && git -C "$rrepo" commit -qm "init can-demo"
CMDESK=$(rbp3 harness desk prepare --map can-demo | jq -r .path)
rbp3 q c cq1 >/dev/null && rbp3 q cq1 c n1 --kind direct >/dev/null
cqdesk=$(rbp3 harness desk prepare --quest cq1 --base map/can-demo | jq -r .path)
mkdir -p "$cqdesk/src/cq" && printf 'ok\n' > "$cqdesk/src/cq/a.txt"
git -C "$cqdesk" add -A && git -C "$cqdesk" commit -qm "cq1 work"
cqsha=$(git -C "$cqdesk" rev-parse HEAD)
(cd "$cqdesk" && BP3_ROOT="$cqdesk" BP3_DESKS_DIR="$rdesks" BP3_DB="$work/rel_bp3.sqlite" "$bin" q cq1 n n1 e handoff --commit "$cqsha" --reason "done" >/dev/null)
git -C "$CMDESK" merge --no-ff -qm "merge cq1" quest/cq1
rbp3 harness desk release --quest cq1 >/dev/null
rbp3 map cancel can-demo --reason "abort map" >/dev/null
rc=0; out=$(BP3_DECIDER=human rbp3 release --map can-demo --no-gh 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "release canceled map rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_ILLEGAL_EDGE"' >/dev/null || fail "release canceled map code: $out"
jq -e '.status == "proposed"' "$rrepo/docs/maps/can-demo/map.json" >/dev/null || fail "release canceled map mutated map.json"
[ "$(sqlite3 "$work/rel_bp3.sqlite" "SELECT status FROM maps WHERE slug='can-demo';")" = "canceled" ] || fail "release canceled map overwrote SQLite status"
rbp3 harness desk release --map can-demo >/dev/null

# 17. Warden follow-up edge cases: quest canceled only on map/<slug> + manually deleted map desk recovers cleanly
mkdir -p "$rrepo/docs/maps/edge-demo" "$rrepo/docs/quests/eq1" "$rrepo/docs/quests/eq2"
printf '{"version":1,"quest":"eq1","status":"proposed","date":"2026-12-01","title":"eq1","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$rrepo/docs/quests/eq1/quest.json"
printf '{"version":1,"quest":"eq2","status":"proposed","date":"2026-12-01","title":"eq2","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$rrepo/docs/quests/eq2/quest.json"
cat > "$rrepo/docs/maps/edge-demo/map.json" <<'EOF'
{
  "version": 1,
  "id": "edge-demo",
  "title": "Edge Demo Map",
  "tldr": "Verifies map-branch canceled status and missing desk recovery.",
  "context": "Warden proposal 2 coverage.",
  "status": "active",
  "tracks": [{"id": "core", "title": "Core"}],
  "quests": [
    {"slug": "eq1", "track": "core", "summary": "Completed quest", "depends_on": [], "owns": ["src/e1/**"]},
    {"slug": "eq2", "track": "core", "summary": "Canceled on map branch", "depends_on": [], "owns": ["src/e2/**"]}
  ]
}
EOF
git -C "$rrepo" add -A && git -C "$rrepo" commit -qm "init edge-demo map"
EMDESK=$(rbp3 harness desk prepare --map edge-demo | jq -r .path)
rbp3 q c eq1 >/dev/null && rbp3 q eq1 c n1 --kind direct >/dev/null
eq1desk=$(rbp3 harness desk prepare --quest eq1 --base map/edge-demo | jq -r .path)
mkdir -p "$eq1desk/src/e1" && printf 'ok\n' > "$eq1desk/src/e1/f.txt"
git -C "$eq1desk" add -A && git -C "$eq1desk" commit -qm "eq1 work"
eq1sha=$(git -C "$eq1desk" rev-parse HEAD)
(cd "$eq1desk" && BP3_ROOT="$eq1desk" BP3_DESKS_DIR="$rdesks" BP3_DB="$work/rel_bp3.sqlite" "$bin" q eq1 n n1 e handoff --commit "$eq1sha" --reason "done" >/dev/null)
git -C "$EMDESK" merge --no-ff -qm "merge eq1" quest/eq1
rbp3 harness desk release --quest eq1 >/dev/null
# Flip eq2 to canceled ONLY on map/edge-demo (master still says proposed)
jq '.status = "canceled"' "$EMDESK/docs/quests/eq2/quest.json" > "$EMDESK/docs/quests/eq2/quest.json.tmp" && mv "$EMDESK/docs/quests/eq2/quest.json.tmp" "$EMDESK/docs/quests/eq2/quest.json"
git -C "$EMDESK" add docs/quests/eq2/quest.json && git -C "$EMDESK" commit -qm "cancel eq2 on map branch"
# Manually remove the map desk directory on disk to verify Desk_missing recovery instead of E_DIRTY_TREE
rm -rf -- "$EMDESK"
out=$(BP3_DECIDER=human rbp3 release --map edge-demo --no-gh)
echo "$out" | jq -e '.ok == true and .map == "edge-demo" and .map_status == "landed" and .promoted_quests == ["eq1"] and .branch_deleted == true' >/dev/null || fail "edge-demo map release: $out"

# 14. spec.1: map.json lifecycle override beats repo lifecycle; bp3 map check enforces blast_radius
lcrepo="$work/lc_map_repo"
lcdesks="$work/lc_map_desks"
mkdir -p "$lcrepo/plans" "$lcrepo/docs/maps/lc-alpha" "$lcrepo/docs/maps/lc-beta" "$lcrepo/docs/quests/lq1" "$lcdesks"
cp "$root/plans/default.yaml" "$lcrepo/plans/"
printf '{"version":1,"repo":"lc-fx","lifecycle":"prod"}\n' > "$lcrepo/backpack.json"
cat > "$lcrepo/docs/quests/lq1/quest.json" <<'EOF'
{"version":1,"quest":"lq1","title":"LQ1","tldr":"t","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$lcrepo/docs/maps/lc-alpha/map.json" <<'EOF'
{"version":1,"id":"lc-alpha","title":"Alpha feature in prod","tldr":"t","context":"c","status":"proposed","lifecycle":"alpha","tracks":[{"id":"c","title":"Core"}],"quests":[{"slug":"lq1","track":"c","summary":"s"}]}
EOF
cat > "$lcrepo/docs/maps/lc-beta/map.json" <<'EOF'
{"version":1,"id":"lc-beta","title":"Beta feature in prod","tldr":"t","context":"c","status":"proposed","lifecycle":"beta","tracks":[{"id":"c","title":"Core"}],"quests":[{"slug":"lq1","track":"c","summary":"s"}]}
EOF
git -C "$lcrepo" init -q -b master
git -C "$lcrepo" config user.email "t@example.com"
git -C "$lcrepo" config user.name "Tester"
git -C "$lcrepo" add -A && git -C "$lcrepo" commit -qm "init lc maps"
lcbp3() {
  (cd "$lcrepo" && BP3_ROOT="$lcrepo" BP3_DESKS_DIR="$lcdesks" BP3_DB="$work/lc_bp3.sqlite" "$bin" "$@")
}
out=$(lcbp3 map r lc-alpha)
echo "$out" | jq -e '.ok == true and .effective_lifecycle == "alpha" and .lifecycle_source == "map" and .quests[0].effective_lifecycle == "alpha"' >/dev/null || fail "lc-alpha map r: $out"
out=$(lcbp3 map check lc-alpha)
echo "$out" | jq -e '.ok == true' >/dev/null || fail "lc-alpha map check: $out"
out=$(lcbp3 map wave lc-alpha)
echo "$out" | jq -e '.ok == true and .effective_lifecycle == "alpha" and .launchable[0].effective_lifecycle == "alpha"' >/dev/null || fail "lc-alpha map wave: $out"
asc=$(lcbp3 map diagram lc-alpha --format ascii)
grep -qF "lifecycle:alpha(map)" <<< "$asc" || fail "lc-alpha diagram missing lifecycle tag: $asc"
# lc-beta map check fails E_INVALID_SPEC because lq1 has no blast_radius
if out=$(lcbp3 map check lc-beta 2>&1); then fail "lc-beta map check accepted quest without blast_radius"; fi
echo "$out" | jq -e '.ok == false and any(.errors[]; .code == "E_INVALID_SPEC")' >/dev/null || fail "lc-beta map check code: $out"

# 15. release.1: bp3 release --map with alpha map inside prod repo clamps declared major -> minor + W_PRE_PROD_MAJOR_CLAMPED
mkdir -p "$lcrepo/docs/quests/lq-maj"
cat > "$lcrepo/docs/quests/lq-maj/quest.json" <<'EOF'
{"version":1,"quest":"lq-maj","title":"LQ Major","tldr":"t","bump":"major","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$lcrepo/docs/maps/lc-alpha/map.json" <<'EOF'
{"version":1,"id":"lc-alpha","title":"Alpha feature in prod","tldr":"t","context":"c","status":"active","lifecycle":"alpha","tracks":[{"id":"c","title":"Core"}],"quests":[{"slug":"lq-maj","track":"c","summary":"breaking alpha"}]}
EOF
git -C "$lcrepo" add -A && git -C "$lcrepo" commit -qm "add lq-maj to lc-alpha"
git -C "$lcrepo" tag -a v1.0.0 -m "v1.0.0"
LMDESK=$(lcbp3 harness desk prepare --map lc-alpha | jq -r .path)
lcbp3 q c --file docs/quests/lq-maj/quest.json >/dev/null
lqdesk=$(lcbp3 harness desk prepare --quest lq-maj --base map/lc-alpha | jq -r .path)
echo "work" > "$lqdesk/work.txt"
git -C "$lqdesk" add work.txt && git -C "$lqdesk" commit -qm "lq-maj work"
lqsha=$(git -C "$lqdesk" rev-parse HEAD)
(cd "$lqdesk" && BP3_ROOT="$lqdesk" BP3_DESKS_DIR="$lcdesks" BP3_DB="$work/lc_bp3.sqlite" "$bin" q lq-maj n n1 e handoff --commit "$lqsha" --reason "done" >/dev/null)
git -C "$LMDESK" merge --no-ff -qm "merge lq-maj" quest/lq-maj
lcbp3 harness desk release --quest lq-maj >/dev/null
out_mcl=$(lcbp3 release --map lc-alpha --dry-run)
echo "$out_mcl" | jq -e '.ok == true and .lifecycle == "alpha" and .lifecycle_source == "map" and .declared_bump == "major" and .bump == "minor" and .tag == "v1.1.0" and any(.warnings[]; (type == "object") and .code == "W_PRE_PROD_MAJOR_CLAMPED")' >/dev/null || fail "map alpha clamp dry-run: $out_mcl"
tbl_mcl=$(lcbp3 release --map lc-alpha --dry-run --format table)
grep -qF "lifecycle" <<< "$tbl_mcl" || fail "map clamp table missing lifecycle: $tbl_mcl"
grep -qF "declared_bump" <<< "$tbl_mcl" || fail "map clamp table missing declared_bump: $tbl_mcl"
grep -qF "W_PRE_PROD_MAJOR_CLAMPED" <<< "$tbl_mcl" || fail "map clamp table missing W_PRE_PROD_MAJOR_CLAMPED: $tbl_mcl"
out_movr=$(lcbp3 release --map lc-alpha --bump major --dry-run)
echo "$out_movr" | jq -e '.ok == true and .declared_bump == "major" and .bump == "major" and .tag == "v2.0.0" and (has("warnings") | not)' >/dev/null || fail "map explicit major dry-run: $out_movr"
lcbp3 harness desk release --map lc-alpha >/dev/null

) &
proof_pids+=("$!")

# 18. First-class shared_context (prose, diagrams[].lines, metadata) — valid, --fast parity, renderers, and strict refusal
mkdir -p "$repo/docs/maps/sc-demo"
cat > "$repo/docs/maps/sc-demo/map.json" <<'EOF'
{
  "version": 1,
  "id": "sc-demo",
  "title": "Shared Context Fixture",
  "tldr": "Verifies first-class shared_context parsing, rendering, and validation.",
  "context": "Cross-track contracts live in shared_context.",
  "refs": ["CONSTRAINTS.md"],
  "status": "proposed",
  "shared_context": {
    "prose": "Lifecycle: alpha. Unified OSI layered pipelines.",
    "diagrams": [
      {
        "title": "OSI Stack",
        "format": "ascii",
        "lines": [
          "Layer 3: Pure Core",
          "         ^",
          "",
          "  Layer 2: Typed Ports",
          "         v",
          "Layer 1: Edge I/O"
        ]
      }
    ],
    "metadata": {
      "lifecycle": "alpha",
      "pipelines": [
        {"track": "0.1", "module": "Desk.Pipeline"},
        {"track": "2.1", "module": "Feeds.Pipeline"}
      ],
      "datasets": [
        {"address": "crypto/coinbase/bars_1h", "owner": "2.1"}
      ]
    }
  },
  "tracks": [{"id": "core", "title": "Core"}],
  "quests": [
    {"slug": "q1", "label": "0.1", "track": "core", "summary": "Core base", "depends_on": ["q-ext"], "owns": ["src/core/**"]}
  ]
}
EOF
bp3_cmd map check sc-demo | jq -e '.ok == true and (.errors | length) == 0' >/dev/null || fail "sc-demo check failed"
sc_slow=$(bp3_cmd map r sc-demo)
sc_fast=$(bp3_cmd map r sc-demo --fast)
echo "$sc_slow" | jq -e '.ok == true and .map.shared_context.prose == "Lifecycle: alpha. Unified OSI layered pipelines." and (.map.shared_context.diagrams | length) == 1 and .map.shared_context.diagrams[0].lines[3] == "  Layer 2: Typed Ports" and .map.shared_context.metadata.lifecycle == "alpha" and (.map.shared_context.metadata.pipelines | length) == 2' >/dev/null || fail "sc-demo map r json: $sc_slow"
jq -en --argjson a "$sc_slow" --argjson b "$sc_fast" '($a | del(.warnings)) == ($b | del(.warnings))' >/dev/null || fail "sc-demo --fast diverged from default map r"
sc_tbl=$(bp3_cmd map r sc-demo --format table)
printf '%s\n' "$sc_tbl" | grep -qF 'shared_context:' || fail "sc-demo table missing shared_context: $sc_tbl"
printf '%s\n' "$sc_tbl" | grep -qF '  prose: Lifecycle: alpha. Unified OSI layered pipelines.' || fail "sc-demo table missing prose: $sc_tbl"
printf '%s\n' "$sc_tbl" | grep -qF '        Layer 2: Typed Ports' || fail "sc-demo table lost diagram indentation: $sc_tbl"
printf '%s\n' "$sc_tbl" | grep -qF '    pipelines: [2 items]' || fail "sc-demo table missing metadata summary: $sc_tbl"
sc_ascii=$(bp3_cmd map diagram sc-demo --format ascii)
printf '%s\n' "$sc_ascii" | grep -qF 'shared_diagrams:' || fail "sc-demo ascii missing shared_diagrams: $sc_ascii"
printf '%s\n' "$sc_ascii" | grep -qF '      Layer 2: Typed Ports' || fail "sc-demo ascii lost diagram line: $sc_ascii"
sc_mmd=$(bp3_cmd map diagram sc-demo --format mermaid)
printf '%s\n' "$sc_mmd" | grep -qF '%% shared_diagram [ascii]: OSI Stack' || fail "sc-demo mermaid missing comment: $sc_mmd"
if printf '%s\n' "$sc_mmd" | grep -qF 'Layer 3: Pure Core'; then
  fail "sc-demo mermaid leaked raw ASCII into graph LR: $sc_mmd"
fi
bp3_cmd map diagram sc-demo --format json | jq -e '.ok == true and (.shared_diagrams | length) == 1 and .shared_diagrams[0].title == "OSI Stack" and .rollup.map.shared_context.metadata.lifecycle == "alpha"' >/dev/null || fail "sc-demo diagram json"

# Invalid shared_context shapes fail bp3 map check with exit 1 and E_INVALID_SPEC
for bad_sc in \
  '{"diagram":[]}' \
  '{"diagrams":[{"title":"Bad","format":"svg","lines":["a"]}]}' \
  '{"diagrams":[{"title":"Bad","format":"ascii","lines":["   "]}]}' \
  '{"metadata":["not-an-object"]}'; do
  jq --argjson sc "$bad_sc" '.shared_context = $sc' "$repo/docs/maps/sc-demo/map.json" > "$work/bad-sc.json"
  mv "$work/bad-sc.json" "$repo/docs/maps/sc-demo/map.json"
  rc=0; out=$(bp3_cmd map check sc-demo 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "bad shared_context ($bad_sc) rc=$rc: $out"
  echo "$out" | jq -e '.error.code == "E_INVALID_SPEC"' >/dev/null || fail "bad shared_context ($bad_sc) code: $out"
done
rm -rf "$repo/docs/maps/sc-demo"

# 19. JSON-only map quests, hybrid status fallback, JSON icebox W_ICEBOX_PROMOTED, and JSON-first map release
(
set -euo pipefail
jrepo="$work/json_map_repo"
jdesks="$work/json_map_desks"
mkdir -p "$jrepo/plans" "$jrepo/docs/maps/json-demo" "$jrepo/docs/quests/jq1" "$jrepo/docs/quests/jq2" "$jrepo/docs/quests/jq3" "$jrepo/docs/quests/jq-hyb" "$jrepo/docs/icebox" "$jdesks"
cp "$root/plans/default.yaml" "$root/plans/direct.yaml" "$jrepo/plans/"
printf '{"version":1,"repo":"json-map-fx","lifecycle":"alpha"}\n' > "$jrepo/backpack.json"
printf '0.0.0\n' > "$jrepo/VERSION"
cat > "$jrepo/docs/quests/jq1/quest.json" <<'EOF'
{"version":1,"quest":"jq1","status":"proposed","title":"JQ1","tldr":"t1","bump":"minor","chapters":{"shape":{"problem":"keep-jq1"},"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$jrepo/docs/quests/jq2/quest.json" <<'EOF'
{"version":1,"quest":"jq2","status":"proposed","title":"JQ2","tldr":"t2","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$jrepo/docs/quests/jq3/quest.json" <<'EOF'
{"version":1,"quest":"jq3","status":"proposed","title":"JQ3","tldr":"t3","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
# Canceled JSON quest
cat > "$jrepo/docs/quests/jq-hyb/quest.json" <<'EOF'
{"version":1,"quest":"jq-hyb","status":"canceled","title":"Canceled JSON","tldr":"th","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
# JSON icebox entry already promoted -> must emit W_ICEBOX_PROMOTED
cat > "$jrepo/docs/icebox/2026-12-02-promoted.json" <<'EOF'
{"version":1,"slug":"2026-12-02-promoted","title":"Promoted idea","date":"2026-12-02","promoted":"jq1","problem":"p","trigger":"t"}
EOF
cat > "$jrepo/docs/maps/json-demo/map.json" <<'EOF'
{
  "version": 1,
  "id": "json-demo",
  "title": "JSON Map Demo",
  "tldr": "Verifies JSON-only map quests and map release.",
  "context": "release.1 coverage",
  "status": "active",
  "tracks": [{"id": "core", "title": "Core"}],
  "quests": [
    {"slug": "jq1", "track": "core", "summary": "Wave 1 JSON quest", "depends_on": [], "owns": ["src/j1/**"]},
    {"slug": "jq2", "track": "core", "summary": "Wave 2 JSON quest", "depends_on": ["jq1"], "owns": ["src/j2/**"]},
    {"slug": "jq3", "track": "core", "summary": "Canceled on map branch via quest.json", "depends_on": [], "owns": ["src/j3/**"]},
    {"slug": "jq-hyb", "track": "core", "summary": "Canceled JSON quest", "depends_on": [], "owns": []},
    {"slug": "jq-ice", "track": "core", "summary": "Promoted JSON icebox", "depends_on": ["jq2"], "owns": [], "icebox": ["docs/icebox/2026-12-02-promoted.json"], "trigger": "later"}
  ]
}
EOF
git -C "$jrepo" init -q -b master
git -C "$jrepo" config user.email "t@example.com"
git -C "$jrepo" config user.name "Tester"
git -C "$jrepo" add -A && git -C "$jrepo" commit -qm "init json map fixture"
jbp3() {
  (cd "$jrepo" && BP3_ROOT="$jrepo" BP3_DESKS_DIR="$jdesks" BP3_DB="$work/json_bp3.sqlite" "$bin" "$@")
}

# Verify map r reads JSON-only proposed, JSON-only canceled, and JSON icebox W_ICEBOX_PROMOTED
jout=$(jbp3 map r json-demo)
echo "$jout" | jq -e '.ok == true and (.quests[] | select(.slug=="jq1") | .status) == "proposed" and (.quests[] | select(.slug=="jq-hyb") | .status) == "canceled" and any(.warnings[]; .code == "W_ICEBOX_PROMOTED" and .facts.quest == "jq-ice")' >/dev/null || fail "json-demo map r: $jout"

JMDESK=$(jbp3 harness desk prepare --map json-demo | jq -r .path)
# Cancel jq3 ONLY on map/json-demo via quest.json
jq '.status = "canceled"' "$JMDESK/docs/quests/jq3/quest.json" > "$JMDESK/docs/quests/jq3/quest.json.tmp"
mv "$JMDESK/docs/quests/jq3/quest.json.tmp" "$JMDESK/docs/quests/jq3/quest.json"
git -C "$JMDESK" add docs/quests/jq3/quest.json && git -C "$JMDESK" commit -qm "cancel jq3 on map branch"
jout2=$(jbp3 map r json-demo)
echo "$jout2" | jq -e '(.quests[] | select(.slug=="jq3") | .status) == "canceled"' >/dev/null || fail "json-demo map-branch cancel: $jout2"

# Complete jq1 (minor) + jq2 (patch) -> full release reads max bump (minor -> v0.1.0), flips jq1/jq2 quest.json & map.json to landed preserving chapters
jbp3 q c --file docs/quests/jq1/quest.json >/dev/null
jq1desk=$(jbp3 harness desk prepare --quest jq1 --base map/json-demo | jq -r .path)
mkdir -p "$jq1desk/src/j1" && printf 'j1\n' > "$jq1desk/src/j1/a.txt"
git -C "$jq1desk" add -A && git -C "$jq1desk" commit -qm "jq1 work"
jq1sha=$(git -C "$jq1desk" rev-parse HEAD)
(cd "$jq1desk" && BP3_ROOT="$jq1desk" BP3_DESKS_DIR="$jdesks" BP3_DB="$work/json_bp3.sqlite" "$bin" q jq1 n n1 e handoff --commit "$jq1sha" --reason "done" >/dev/null)
git -C "$JMDESK" merge --no-ff -qm "merge jq1" quest/jq1
jbp3 harness desk release --quest jq1 >/dev/null

jbp3 q c --file docs/quests/jq2/quest.json >/dev/null
jq2desk=$(jbp3 harness desk prepare --quest jq2 --base map/json-demo | jq -r .path)
mkdir -p "$jq2desk/src/j2" && printf 'j2\n' > "$jq2desk/src/j2/b.txt"
git -C "$jq2desk" add -A && git -C "$jq2desk" commit -qm "jq2 work"
jq2sha=$(git -C "$jq2desk" rev-parse HEAD)
(cd "$jq2desk" && BP3_ROOT="$jq2desk" BP3_DESKS_DIR="$jdesks" BP3_DB="$work/json_bp3.sqlite" "$bin" q jq2 n n1 e handoff --commit "$jq2sha" --reason "done" >/dev/null)
git -C "$JMDESK" merge --no-ff -qm "merge jq2" quest/jq2
jbp3 harness desk release --quest jq2 >/dev/null
fout=$(BP3_DECIDER=human jbp3 release --map json-demo --no-gh)
echo "$fout" | jq -e '.ok == true and .bump == "minor" and .tag == "v0.1.0" and (.promoted_quests | sort) == ["jq1","jq2"] and .map_status == "landed" and .branch_deleted == true' >/dev/null || fail "json-demo full release: $fout"
jq -e '.status == "landed" and .chapters.shape.problem == "keep-jq1"' "$jrepo/docs/quests/jq1/quest.json" >/dev/null || fail "jq1 quest.json not landed cleanly"
jq -e '.status == "landed"' "$jrepo/docs/quests/jq2/quest.json" >/dev/null || fail "jq2 quest.json not landed"

# --- Ticket #55: cross-repo <repo>:<slug> resolution in map check & map wave ---
sib="$work/sib-margin"
mkdir -p "$sib/docs/quests/sib-canvas" "$sib/docs/quests/sib-landed" "$sib/docs/maps/sib-map-landed" "$sib/docs/quests/sib-ambig" "$sib/docs/maps/sib-ambig"
cat > "$sib/docs/quests/sib-canvas/quest.json" <<'EOF'
{"version":1,"quest":"sib-canvas","status":"proposed","title":"Canvas","tldr":"Canvas","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$sib/docs/quests/sib-landed/quest.json" <<'EOF'
{"version":1,"quest":"sib-landed","status":"landed","title":"Landed","tldr":"Landed","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$sib/docs/maps/sib-map-landed/map.json" <<'EOF'
{"version":1,"id":"sib-map-landed","title":"Sib Map","tldr":"Sib Map","context":"c","status":"landed","tracks":[{"id":"t","title":"T"}],"quests":[{"slug":"sq1","track":"t","summary":"s","owns":["a"]}]}
EOF
cat > "$sib/docs/quests/sib-ambig/quest.json" <<'EOF'
{"version":1,"quest":"sib-ambig","status":"proposed","title":"A","tldr":"A","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$sib/docs/maps/sib-ambig/map.json" <<'EOF'
{"version":1,"id":"sib-ambig","title":"A","tldr":"A","context":"c","status":"proposed","tracks":[{"id":"t","title":"T"}],"quests":[{"slug":"sq1","track":"t","summary":"s","owns":["a"]}]}
EOF
git -C "$sib" init -q -b master
git -C "$sib" config user.email "t@example.com"
git -C "$sib" config user.name "Tester"
git -C "$sib" add -A && git -C "$sib" commit -qm "init sib"

xrepo="$work/xrepo-consumer"
mkdir -p "$xrepo/docs/quests/xq-ready" "$xrepo/docs/quests/xq-wait" "$xrepo/docs/quests/xq-mapdep" "$xrepo/docs/maps/xrepo-demo" "$xrepo/docs/maps/xrepo-err"
cat > "$xrepo/backpack.json" <<'EOF'
{"version":1,"repo":"xrepo-consumer","lifecycle":"alpha","lifecycle_note":"test","execution":{"gate":"true"}}
EOF
for qs in xq-ready xq-wait xq-mapdep; do
  cat > "$xrepo/docs/quests/$qs/quest.json" <<EOF
{"version":1,"quest":"$qs","status":"proposed","title":"$qs","tldr":"$qs","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
done
cat > "$xrepo/docs/maps/xrepo-demo/map.json" <<'EOF'
{
  "version": 1, "id": "xrepo-demo", "title": "XRepo Demo", "tldr": "Cross-repo wave gating",
  "context": "ctx", "status": "proposed",
  "tracks": [{"id": "t", "title": "T"}],
  "quests": [
    {"slug": "xq-ready", "track": "t", "summary": "landed quest dep", "depends_on": ["sib-margin:sib-landed"], "owns": ["src/a/**"]},
    {"slug": "xq-mapdep", "track": "t", "summary": "landed map dep", "depends_on": ["sib-margin:sib-map-landed"], "owns": ["src/b/**"]},
    {"slug": "xq-wait", "track": "t", "summary": "unlanded quest dep", "depends_on": ["sib-margin:sib-canvas"], "owns": ["src/c/**"]}
  ]
}
EOF
cat > "$xrepo/docs/maps/xrepo-err/map.json" <<'EOF'
{
  "version": 1, "id": "xrepo-err", "title": "XRepo Err", "tldr": "Cross-repo errors",
  "context": "ctx", "status": "proposed",
  "tracks": [{"id": "t", "title": "T"}],
  "quests": [
    {"slug": "xq-ready", "track": "t", "summary": "missing repo", "depends_on": ["ghost-repo:foo"], "owns": ["src/a/**"]},
    {"slug": "xq-wait", "track": "t", "summary": "ambig target", "depends_on": ["sib-margin:sib-ambig"], "owns": ["src/b/**"]}
  ]
}
EOF
git -C "$xrepo" init -q -b master
git -C "$xrepo" config user.email "t@example.com"
git -C "$xrepo" config user.name "Tester"
git -C "$xrepo" add -A && git -C "$xrepo" commit -qm "init xrepo"
xbp3() {
  (cd "$xrepo" && BP3_ROOT="$xrepo" BP3_DESKS_DIR="$work/xdesks" BP3_DB="$work/xrepo_bp3.sqlite" "$bin" "$@")
}
xbp3 repo add "$sib" --name sib-margin >/dev/null
xck=$(xbp3 map check xrepo-demo)
echo "$xck" | jq -e '.ok == true and any(.warnings[]; .code == "W_EXTERNAL_UNLANDED" and .facts.dependency == "sib-margin:sib-canvas")' >/dev/null || fail "xrepo map check: $xck"
xwv=$(xbp3 map wave xrepo-demo)
echo "$xwv" | jq -e '.ok == true and ([.launchable[].slug] | sort) == ["xq-mapdep","xq-ready"] and any(.warnings[]; .code == "W_EXTERNAL_UNLANDED")' >/dev/null || fail "xrepo map wave: $xwv"
xerr=$(xbp3 map check xrepo-err || true)
echo "$xerr" | jq -e '.ok == false and any(.errors[]; .code == "E_MISSING_REPO") and any(.errors[]; .code == "E_AMBIGUOUS_DEP")' >/dev/null || fail "xrepo map check errors: $xerr"
# Now land sib-canvas via JSON -> xq-wait becomes launchable!
jq '.status = "landed"' "$sib/docs/quests/sib-canvas/quest.json" > "$sib/docs/quests/sib-canvas/quest.json.tmp"
mv "$sib/docs/quests/sib-canvas/quest.json.tmp" "$sib/docs/quests/sib-canvas/quest.json"
xwv2=$(xbp3 map wave xrepo-demo)
echo "$xwv2" | jq -e '.ok == true and ([.launchable[].slug] | sort) == ["xq-mapdep","xq-ready","xq-wait"] and (.warnings | map(select(.code == "W_EXTERNAL_UNLANDED")) | length) == 0' >/dev/null || fail "xrepo map wave after landing: $xwv2"

# 20. closes_tickets rollup on bp3 release --map (dedup across promoted quests, dry-run + post-CAS)
tmrepo="$work/tmap_repo"
tmdesks="$work/tmap_desks"
mkdir -p "$tmrepo/plans" "$tmrepo/docs/maps/tmap" "$tmrepo/docs/quests/tq1" "$tmrepo/docs/quests/tq2" "$tmdesks"
cp "$root/plans/default.yaml" "$tmrepo/plans/"
printf '{"version":1,"repo":"tmap-fx","lifecycle":"alpha"}\n' > "$tmrepo/backpack.json"
printf '0.0.0\n' > "$tmrepo/VERSION"
git -C "$tmrepo" init -q -b master
git -C "$tmrepo" config user.email "t@example.com"
git -C "$tmrepo" config user.name "Tester"
git -C "$tmrepo" add -A && git -C "$tmrepo" commit -qm "init tmap repo"
tmbp3() {
  (cd "$tmrepo" && BP3_ROOT="$tmrepo" BP3_DESKS_DIR="$tmdesks" BP3_DB="$work/tmap_bp3.sqlite" "$bin" "$@")
}
tmbp3 repo add "$tmrepo" --name tmap-fx >/dev/null
mt1=$(tmbp3 ticket add --to tmap-fx --from tmap-fx --kind feature --title "map open" | jq -r .ticket.id)
mt2=$(tmbp3 ticket add --to tmap-fx --from tmap-fx --kind bug --title "map claimed" | jq -r .ticket.id)
tmbp3 ticket claim "$mt2" --by worker >/dev/null
mt3=$(tmbp3 ticket add --to tmap-fx --from tmap-fx --kind note --title "map done" | jq -r .ticket.id)
tmbp3 ticket "done" "$mt3" --reason "pre-closed" >/dev/null
cat > "$tmrepo/docs/quests/tq1/quest.json" <<EOF
{"version":1,"quest":"tq1","status":"proposed","title":"TQ1","tldr":"t1","bump":"minor","closes_tickets":[$mt1,$mt2],"chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$tmrepo/docs/quests/tq2/quest.json" <<EOF
{"version":1,"quest":"tq2","status":"proposed","title":"TQ2","tldr":"t2","bump":"patch","closes_tickets":[$mt2,$mt3,88888],"chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$tmrepo/docs/maps/tmap/map.json" <<'EOF'
{"version":1,"id":"tmap","title":"Ticket Map","tldr":"Rolls up closes_tickets","context":"ctx","status":"active","tracks":[{"id":"c","title":"Core"}],"quests":[{"slug":"tq1","track":"c","summary":"Q1","owns":["src/t1/**"]},{"slug":"tq2","track":"c","summary":"Q2","owns":["src/t2/**"]}]}
EOF
git -C "$tmrepo" add -A && git -C "$tmrepo" commit -qm "frame tmap quests"
TMDESK=$(tmbp3 harness desk prepare --map tmap | jq -r .path)
for tq in tq1 tq2; do
  tmbp3 q c --file "docs/quests/$tq/quest.json" >/dev/null
  tdesk=$(tmbp3 harness desk prepare --quest "$tq" --base map/tmap | jq -r .path)
  mkdir -p "$tdesk/src/$tq" && printf '%s\n' "$tq" > "$tdesk/src/$tq/f.txt"
  git -C "$tdesk" add -A && git -C "$tdesk" commit -qm "$tq work"
  tsha=$(git -C "$tdesk" rev-parse HEAD)
  (cd "$tdesk" && BP3_ROOT="$tdesk" BP3_DESKS_DIR="$tmdesks" BP3_DB="$work/tmap_bp3.sqlite" "$bin" q "$tq" n n1 e handoff --commit "$tsha" --reason "done" >/dev/null)
  git -C "$TMDESK" merge --no-ff -qm "merge $tq" "quest/$tq"
  tmbp3 harness desk release --quest "$tq" >/dev/null
done
tm_dry=$(tmbp3 release --map tmap --dry-run --no-gh)
echo "$tm_dry" | jq -e --argjson a "$mt1" --argjson b "$mt2" --argjson c "$mt3" \
  '.ok == true and .dry_run == true and .closed_tickets == [$a,$b] and .skipped_tickets == [{"id":$c,"reason":"already_done"},{"id":88888,"reason":"not_found"}]' >/dev/null || fail "tmap dry-run: $tm_dry"
[ "$(tmbp3 ticket read "$mt1" | jq -r .ticket.status)" = "open" ] || fail "tmap dry-run mutated mt1"
tm_rel=$(BP3_DECIDER=human tmbp3 release --map tmap --no-gh)
echo "$tm_rel" | jq -e --argjson a "$mt1" --argjson b "$mt2" --argjson c "$mt3" \
  '.ok == true and .tag == "v0.1.0" and .closed_tickets == [$a,$b] and .skipped_tickets == [{"id":$c,"reason":"already_done"},{"id":88888,"reason":"not_found"}]' >/dev/null || fail "tmap release: $tm_rel"
tmbp3 ticket read "$mt1" | jq -e '.ticket.status == "done" and .ticket.resolution_reason == "Landed map tmap (v0.1.0)"' >/dev/null || fail "mt1 not closed by map release"
tmbp3 ticket read "$mt2" | jq -e '.ticket.status == "done" and .ticket.resolution_reason == "Landed map tmap (v0.1.0)"' >/dev/null || fail "mt2 not closed by map release"

) &
proof_pids+=("$!")

# 21. Artifact-accurate --branch <ref>, explicit --file <path>, canonical graph_digest, and fail-closed Ref isolation (#96)
arepo="$work/art_repo"
adesks="$work/art_desks"
mkdir -p "$arepo/plans" "$arepo/docs/maps/pred" "$arepo/docs/quests/q-scout-a" "$arepo/docs/icebox" "$adesks"
cp "$root/plans/default.yaml" "$arepo/plans/"
printf '{"version":1,"repo":"art-fx","lifecycle":"alpha"}\n' > "$arepo/backpack.json"
printf '{"version":1,"quest":"q-scout-a","status":"proposed","title":"Scout A","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$arepo/docs/quests/q-scout-a/quest.json"
printf '{"version":1,"slug":"ib-scout","status":"frozen","date":"2026-12-13","promoted":null,"title":"scout ice"}\n' > "$arepo/docs/icebox/ib-scout.json"
cat > "$arepo/docs/maps/pred/map.json" <<'EOF'
{
  "version": 1,
  "id": "pred",
  "title": "Scout Map",
  "tldr": "Initial scout DAG on master",
  "context": "ctx",
  "status": "proposed",
  "tracks": [{"id": "scout", "title": "Scout"}],
  "quests": [
    {"slug": "q-scout-a", "track": "scout", "summary": "Scout A", "depends_on": [], "owns": ["src/a/**"]},
    {"slug": "q-scout-b", "track": "scout", "summary": "Scout B", "depends_on": [], "owns": ["src/b/**"], "icebox": ["docs/icebox/ib-scout.json"], "trigger": "later"}
  ]
}
EOF
git -C "$arepo" init -q -b master
git -C "$arepo" config user.email "t@example.com"
git -C "$arepo" config user.name "Tester"
git -C "$arepo" add -A && git -C "$arepo" commit -qm "init scout map"

# Branch without map.json to prove fail-closed --branch <ref> (no silent checkout fallback)
git -C "$arepo" checkout -qb no-map-branch
git -C "$arepo" rm -q docs/maps/pred/map.json
git -C "$arepo" commit -qm "remove map on no-map-branch"

# Draft snapshot branch with rewritten domain DAG + branch-only quest.json + branch-only icebox
git -C "$arepo" checkout -q master
git -C "$arepo" checkout -qb draft/red-ink-map
mkdir -p "$arepo/docs/quests/q-dom-1"
printf '{"version":1,"quest":"q-dom-1","status":"proposed","title":"Dom 1","tldr":"t","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$arepo/docs/quests/q-dom-1/quest.json"
printf '{"version":1,"slug":"ib-dom","status":"frozen","date":"2026-12-13","promoted":null,"title":"dom ice"}\n' > "$arepo/docs/icebox/ib-dom.json"
cat > "$arepo/docs/maps/pred/map.json" <<'EOF'
{
  "version": 1,
  "id": "pred",
  "title": "Domain Map",
  "tldr": "Rewritten domain DAG on draft branch",
  "context": "ctx",
  "status": "proposed",
  "tracks": [{"id": "domain", "title": "Domain"}],
  "quests": [
    {"slug": "q-dom-1", "track": "domain", "summary": "Domain 1", "depends_on": [], "owns": ["src/dom1/**"]},
    {"slug": "q-dom-2", "track": "domain", "summary": "Domain 2", "depends_on": ["q-dom-1"], "owns": ["src/dom2/**"]},
    {"slug": "q-dom-ice", "track": "domain", "summary": "Domain Ice", "depends_on": ["q-dom-2"], "owns": [], "icebox": ["docs/icebox/ib-dom.json"], "trigger": "later"}
  ]
}
EOF
git -C "$arepo" add -A && git -C "$arepo" commit -qm "draft domain DAG"
git -C "$arepo" checkout -q master

abp3() {
  (cd "$arepo" && BP3_ROOT="$arepo" BP3_DESKS_DIR="$adesks" BP3_DB="$work/art_bp3.sqlite" "$bin" "$@")
}
abp3 map start pred >/dev/null

# Checkout evaluates scout DAG; --branch draft/red-ink-map evaluates domain DAG with distinct graph_digest
ck_co=$(abp3 map check pred)
d_co=$(echo "$ck_co" | jq -r .graph_digest)
echo "$ck_co" | jq -e '.ok == true and .source == "checkout:docs/maps/pred/map.json" and (.graph_digest | test("^[0-9a-f]{32}$")) and .waves == [["q-scout-a"]]' >/dev/null || fail "checkout check: $ck_co"

ck_br=$(abp3 map check pred --branch draft/red-ink-map)
d_br=$(echo "$ck_br" | jq -r .graph_digest)
echo "$ck_br" | jq -e '.ok == true and .source == "branch:draft/red-ink-map:docs/maps/pred/map.json" and (.graph_digest | test("^[0-9a-f]{32}$")) and .waves == [["q-dom-1"],["q-dom-2"]]' >/dev/null || fail "branch check: $ck_br"
[ "$d_co" != "$d_br" ] || fail "checkout and draft branch graph_digest collided: $d_co"

# Omitted slug with --branch resolves sole active map from SQLite
ck_br_auto=$(abp3 map check --branch draft/red-ink-map)
echo "$ck_br_auto" | jq -e --arg d "$d_br" '.ok == true and .map == "pred" and .source == "branch:draft/red-ink-map:docs/maps/pred/map.json" and .graph_digest == $d' >/dev/null || fail "omitted slug --branch check: $ck_br_auto"

# Table header prints source and 12-char digest prefix
ck_tbl=$(abp3 map check pred --branch draft/red-ink-map --format table)
printf '%s\n' "$ck_tbl" | grep -qF "source:branch:draft/red-ink-map:docs/maps/pred/map.json" || fail "table check missing source: $ck_tbl"
printf '%s\n' "$ck_tbl" | grep -qF "digest:${d_br:0:12}" || fail "table check missing 12-char digest: $ck_tbl"

# r / diagram / wave read map.json, quest.json, and icebox strictly from --branch (q-dom-1 & ib-dom do not exist on checkout)
[ ! -f "$arepo/docs/quests/q-dom-1/quest.json" ] || fail "fixture precondition failed: q-dom-1 exists on checkout"
r_br=$(abp3 map r pred --branch draft/red-ink-map)
echo "$r_br" | jq -e --arg d "$d_br" '.ok == true and .map.source == "branch:draft/red-ink-map:docs/maps/pred/map.json" and .map.graph_digest == $d and (.quests[] | select(.slug=="q-dom-1") | .has_quest_json == true and .status == "proposed")' >/dev/null || fail "branch r: $r_br"

dg_br=$(abp3 map diagram pred --branch draft/red-ink-map --format json)
echo "$dg_br" | jq -e --arg d "$d_br" '.ok == true and (has("source") | not) and (has("graph_digest") | not) and .rollup.map.source == "branch:draft/red-ink-map:docs/maps/pred/map.json" and .rollup.map.graph_digest == $d' >/dev/null || fail "branch diagram json: $dg_br"

wv_br=$(abp3 map wave pred --branch draft/red-ink-map)
echo "$wv_br" | jq -e --arg d "$d_br" '.ok == true and .source == "branch:draft/red-ink-map:docs/maps/pred/map.json" and .graph_digest == $d and ([.launchable[].slug] == ["q-dom-1"])' >/dev/null || fail "branch wave: $wv_br"

# Fail-closed --branch when map.json is absent on ref (even though present on checkout)
rc=0; out=$(abp3 map check pred --branch no-map-branch 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "missing map on ref rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "missing map on ref code: $out"

# --file validates uncommitted working copy with reordered JSON keys -> identical graph_digest to draft branch
cat > "$arepo/docs/maps/pred/map.red-ink.json" <<'EOF'
{
  "quests": [
    {"trigger": "later", "icebox": ["docs/icebox/ib-scout.json"], "owns": [], "depends_on": ["q-dom-2"], "summary": "reordered", "track": "domain", "slug": "q-dom-ice"},
    {"owns": ["src/dom2/**"], "depends_on": ["q-dom-1"], "summary": "D2", "track": "domain", "slug": "q-dom-2"},
    {"owns": ["src/dom1/**"], "depends_on": [], "summary": "D1", "track": "domain", "slug": "q-dom-1"}
  ],
  "tracks": [{"title": "Domain Copy", "id": "domain"}],
  "status": "proposed", "context": "reformatted", "tldr": "copy", "title": "Working Copy", "id": "pred", "version": 1
}
EOF
# Use identical icebox path on checkout so graph_digest matches draft branch identically
cp "$arepo/docs/icebox/ib-scout.json" "$arepo/docs/icebox/ib-dom.json"
jq '(.quests[] | select(.slug=="q-dom-ice") | .icebox) = ["docs/icebox/ib-dom.json"]' "$arepo/docs/maps/pred/map.red-ink.json" > "$arepo/docs/maps/pred/map.red-ink.json.tmp"
mv "$arepo/docs/maps/pred/map.red-ink.json.tmp" "$arepo/docs/maps/pred/map.red-ink.json"

ck_file=$(abp3 map check pred --file docs/maps/pred/map.red-ink.json)
echo "$ck_file" | jq -e --arg d "$d_br" '.ok == true and .source == "file:docs/maps/pred/map.red-ink.json" and .graph_digest == $d' >/dev/null || fail "--file check: $ck_file"
ck_file_auto=$(abp3 map check --file docs/maps/pred/map.red-ink.json)
echo "$ck_file_auto" | jq -e --arg d "$d_br" '.ok == true and .map == "pred" and .source == "file:docs/maps/pred/map.red-ink.json" and .graph_digest == $d' >/dev/null || fail "--file omitted slug check: $ck_file_auto"

# Refusals: --branch + --file -> E_USAGE (exit 2); mismatched slug -> E_INVALID_SPEC (exit 1); missing file -> E_NOT_FOUND (exit 2)
rc=0; out=$(abp3 map check pred --branch draft/red-ink-map --file docs/maps/pred/map.red-ink.json 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "branch+file rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "branch+file code: $out"

rc=0; out=$(abp3 map check wrong-slug --file docs/maps/pred/map.red-ink.json 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "file mismatched slug rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_INVALID_SPEC"' >/dev/null || fail "file mismatched slug code: $out"

rc=0; out=$(abp3 map check pred --file docs/maps/pred/no-such-copy.json 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "missing --file rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "missing --file code: $out"

# 22. Ticket #120: stacked 3.1 -> 3.2 release reconciles 3.1 identically across checkout `bp3 map check` and `--branch master`
srepo="$work/stacked_repo"
sdesks="$work/stacked_desks"
mkdir -p "$srepo/plans" "$srepo/docs/maps/stacked-demo" "$srepo/docs/quests/q-3-1" "$srepo/docs/quests/q-3-2" "$srepo/docs/quests/q-4-1" "$sdesks"
cp "$root/plans/default.yaml" "$root/plans/direct.yaml" "$srepo/plans/"
printf '{"version":1,"repo":"stacked-fx","lifecycle":"alpha","release":{"target":"master"}}\n' > "$srepo/backpack.json"
printf '0.0.0\n' > "$srepo/VERSION"
cat > "$srepo/docs/quests/q-3-1/quest.json" <<'EOF'
{"version":1,"quest":"q-3-1","status":"proposed","date":"2026-12-18","title":"Q 3.1","tldr":"Base stacked quest.","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"src/shared/a.ml","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}
EOF
cat > "$srepo/docs/quests/q-3-2/quest.json" <<'EOF'
{"version":1,"quest":"q-3-2","status":"proposed","date":"2026-12-18","title":"Q 3.2","tldr":"Dependent stacked quest.","bump":"patch","depends_on":["q-3-1"],"chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"src/feat/b.ml","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}
EOF
cat > "$srepo/docs/quests/q-4-1/quest.json" <<'EOF'
{"version":1,"quest":"q-4-1","status":"proposed","date":"2026-12-18","title":"Q 4.1","tldr":"Follow-up overlapping 3.1 owns.","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"src/shared/c.ml","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}
EOF
cat > "$srepo/docs/maps/stacked-demo/map.json" <<'EOF'
{
  "version": 1,
  "id": "stacked-demo",
  "title": "Stacked Demo Map",
  "tldr": "Verify stacked release checkout vs --branch master agreement.",
  "context": "Ticket #120 regression.",
  "status": "proposed",
  "tracks": [{"id": "core", "title": "Core"}],
  "quests": [
    {"slug": "q-3-1", "track": "core", "summary": "Base 3.1", "depends_on": [], "owns": ["src/shared/**"]},
    {"slug": "q-3-2", "track": "core", "summary": "Stacked 3.2", "depends_on": ["q-3-1"], "owns": ["src/feat/**"]},
    {"slug": "q-4-1", "track": "core", "summary": "Next 4.1 overlapping 3.1", "depends_on": [], "owns": ["src/shared/**"]}
  ]
}
EOF
git -C "$srepo" init -q -b master
git -C "$srepo" config user.email "t@example.com"
git -C "$srepo" config user.name "Tester"
git -C "$srepo" add -A && git -C "$srepo" commit -qm "init stacked map"

sbp3() {
  (cd "$srepo" && BP3_ROOT="$srepo" BP3_DESKS_DIR="$sdesks" BP3_DB="$work/stacked_bp3.sqlite" "$bin" "$@")
}

# While q-3-1 is unfinished (proposed/active), q-3-1 and q-4-1 overlap in wave 1 -> E_OWNS_OVERLAP
rc=0; ov_before=$(sbp3 map check stacked-demo 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "stacked pre-release overlap expected rc=1, got $rc: $ov_before"
echo "$ov_before" | jq -e '.ok == false and any(.errors[]; .code == "E_OWNS_OVERLAP")' >/dev/null || fail "stacked pre-release overlap code: $ov_before"

# Complete q-3-1 on quest/q-3-1 (goal_fin, never directly released so quest.json remains proposed on disk)
sbp3 q c q-3-1 --file docs/quests/q-3-1/quest.json >/dev/null
d31=$(sbp3 harness desk prepare --quest q-3-1 --base master | jq -r .path)
mkdir -p "$d31/src/shared" && printf 'let a = 1\n' > "$d31/src/shared/a.ml"
git -C "$d31" add -A && git -C "$d31" commit -qm "q-3-1 work"
sha31=$(git -C "$d31" rev-parse HEAD)
(cd "$d31" && BP3_ROOT="$d31" BP3_DESKS_DIR="$sdesks" BP3_DB="$work/stacked_bp3.sqlite" "$bin" q q-3-1 n n1 e handoff --commit "$sha31" --reason "done 3.1" >/dev/null)

# Stack q-3-2 on quest/q-3-1, complete, and release q-3-2 onto master (shipping q-3-1 commits with it)
sbp3 q c q-3-2 --file docs/quests/q-3-2/quest.json >/dev/null
d32=$(sbp3 harness desk prepare --quest q-3-2 --base quest/q-3-1 | jq -r .path)
mkdir -p "$d32/src/feat" && printf 'let b = 2\n' > "$d32/src/feat/b.ml"
git -C "$d32" add -A && git -C "$d32" commit -qm "q-3-2 work"
sha32=$(git -C "$d32" rev-parse HEAD)
(cd "$d32" && BP3_ROOT="$d32" BP3_DESKS_DIR="$sdesks" BP3_DB="$work/stacked_bp3.sqlite" "$bin" q q-3-2 n n1 e handoff --commit "$sha32" --reason "done 3.2" >/dev/null)
BP3_DECIDER=human sbp3 release q-3-2 --no-gh >/dev/null || fail "stacked release q-3-2 failed"
jq -e '.status == "proposed"' "$srepo/docs/quests/q-3-1/quest.json" >/dev/null || fail "q-3-1 quest.json should remain proposed on disk"

# BOTH checkout `bp3 map check` and `--branch master` MUST agree: ok=true, 0 E_OWNS_OVERLAP, waves=[["q-4-1"]], q-3-1 landed
ck_stack_co=$(sbp3 map check stacked-demo) || fail "checkout map check failed after stacked release: $ck_stack_co"
ck_stack_br=$(sbp3 map check stacked-demo --branch master) || fail "--branch master map check failed after stacked release: $ck_stack_br"
echo "$ck_stack_co" | jq -e '.ok == true and (.errors | length) == 0 and .waves == [["q-4-1"]]' >/dev/null || fail "stacked checkout check json: $ck_stack_co"
echo "$ck_stack_br" | jq -e '.ok == true and (.errors | length) == 0 and .waves == [["q-4-1"]]' >/dev/null || fail "stacked branch check json: $ck_stack_br"
r_stack_co=$(sbp3 map r stacked-demo)
r_stack_br=$(sbp3 map r stacked-demo --branch master)
echo "$r_stack_co" | jq -e '(.quests[] | select(.slug=="q-3-1") | .status) == "landed"' >/dev/null || fail "stacked checkout q-3-1 not landed: $r_stack_co"
echo "$r_stack_br" | jq -e '(.quests[] | select(.slug=="q-3-1") | .status) == "landed"' >/dev/null || fail "stacked branch q-3-1 not landed: $r_stack_br"
sbp3 harness desk release --quest q-3-1 >/dev/null

# 22. Ticket #122: acked bp3 release --map records map_events.decider='agent' and release_acks.approver='human' separately
ma_home="$work/map_ack_home"
ma_repo="$work/map_ack_repo"
ma_db="$work/map_ack_bp3.sqlite"
ma_desks="$work/map_ack_desks"
mkdir -p "$ma_home" "$ma_repo/plans" "$ma_repo/docs/maps/mack" "$ma_repo/docs/quests/mq1" "$ma_desks"
cp "$root/plans/default.yaml" "$ma_repo/plans/"
printf '{"version":1,"repo":"mack-fx","lifecycle":"alpha"}\n' > "$ma_repo/backpack.json"
printf '0.0.0\n' > "$ma_repo/VERSION"
cat > "$ma_repo/docs/quests/mq1/quest.json" <<'EOF'
{"version":1,"quest":"mq1","status":"proposed","title":"MQ1","tldr":"t1","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}
EOF
cat > "$ma_repo/docs/maps/mack/map.json" <<'EOF'
{"version":1,"id":"mack","title":"Acked Map","tldr":"Verify acked map release","context":"ctx","status":"proposed","tracks":[{"id":"c","title":"Core"}],"quests":[{"slug":"mq1","track":"c","summary":"Q1","owns":["src/m1/**"]}]}
EOF
git -C "$ma_repo" init -q -b master
git -C "$ma_repo" config user.email "t@example.com"
git -C "$ma_repo" config user.name "Tester"
git -C "$ma_repo" add -A && git -C "$ma_repo" commit -qm "init mack repo"
mabp3() {
  (cd "$ma_repo" && env -u BP3_ROOT HOME="$ma_home" BP3_DESKS_DIR="$ma_desks" BP3_DB="$ma_db" BP3_HARNESS=pi BP3_MODEL=gpt-5 "$bin" "$@")
}
MADESK=$(mabp3 harness desk prepare --map mack | jq -r .path)
mabp3 q c --file docs/quests/mq1/quest.json >/dev/null
mqdesk=$(mabp3 harness desk prepare --quest mq1 --base map/mack | jq -r .path)
mkdir -p "$mqdesk/src/m1" && printf 'm1\n' > "$mqdesk/src/m1/a.txt"
git -C "$mqdesk" add -A && git -C "$mqdesk" commit -qm "mq1 work"
mqsha=$(git -C "$mqdesk" rev-parse HEAD)
(cd "$mqdesk" && env -u BP3_ROOT HOME="$ma_home" BP3_DESKS_DIR="$ma_desks" BP3_DB="$ma_db" BP3_HARNESS=pi BP3_MODEL=gpt-5 "$bin" q mq1 n n1 e handoff --commit "$mqsha" --reason "done" >/dev/null)
git -C "$MADESK" merge --no-ff -qm "merge mq1" quest/mq1
mabp3 harness desk release --quest mq1 >/dev/null

ma_dry=$(mabp3 release --map mack --dry-run --no-gh) || fail "mack dry-run failed: $ma_dry"
echo "$ma_dry" | jq -e '.ok == true and .ready_to_release == true and (.worktree_blockers | length) == 0 and .tag == "v0.1.0" and (.preview_digest | test("^[0-9a-f]{32}$"))' >/dev/null || fail "mack dry-run json: $ma_dry"
ma_dig=$(echo "$ma_dry" | jq -r .preview_digest)

ma_repo_real=$(cd "$ma_repo" && pwd -P)
ma_pi_slug="--$(printf '%s' "${ma_repo_real#/}" | tr '/' '-')--"
ma_pi_dir="$ma_home/.pi/agent/sessions/$ma_pi_slug"
mkdir -p "$ma_pi_dir"
ma_ts=$(date -u -v+60S '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -d '+60 seconds' '+%Y-%m-%dT%H:%M:%SZ')
cat > "$ma_pi_dir/2026-12-18T12-00-00Z_sess-map-1.jsonl" <<EOF
{"type":"session","id":"sess-map-1","timestamp":"$ma_ts"}
{"type":"message","timestamp":"$ma_ts","message":{"role":"toolResult","toolCallId":"m1","isError":false,"content":[{"type":"text","text":"{\"ok\":true,\"map\":\"mack\",\"tag\":\"v0.1.0\",\"preview_digest\":\"$ma_dig\"}"}]}}
{"type":"message","timestamp":"$ma_ts","message":{"role":"user","content":[{"type":"text","text":"LGTM"}]}}
EOF

ma_rel=$(mabp3 release --map mack --no-gh --ack-session sess-map-1 --ack-step 3 --preview-digest "$ma_dig") || fail "acked map release failed: $ma_rel"
echo "$ma_rel" | jq -e --arg d "$ma_dig" \
  '.ok == true and .mode == "map" and .tag == "v0.1.0" and .approver == "human" and .executor.decider == "agent" and .ack.session_id == "sess-map-1" and .ack.turn_step == 3 and .ack.preview_digest == $d' >/dev/null || fail "acked map release json: $ma_rel"
me_dec=$(sqlite3 "$ma_db" "SELECT decider FROM map_events WHERE map_slug='mack' AND edge='promote';")
[ "$me_dec" = "agent" ] || fail "expected map_events.decider=agent, got $me_dec"
ra_pair=$(sqlite3 "$ma_db" "SELECT approver || ':' || executor_decider FROM release_acks WHERE mode='map' AND target_id='mack' AND session_id='sess-map-1' AND turn_step=3;")
[ "$ra_pair" = "human:agent" ] || fail "expected release_acks human:agent, got $ra_pair"
rc=0; ma_rep=$(mabp3 release --map mack --no-gh --ack-session sess-map-1 --ack-step 3 --preview-digest "$ma_dig" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "map replay rc=$rc: $ma_rep"
echo "$ma_rep" | jq -e '.ok == false and .error.code == "E_ACK_REPLAY"' >/dev/null || fail "map replay code: $ma_rep"

# 23. cli-output-standard doors.2: map list --format=list, --format=val parity, dup & list refusal on map/release
out_ml_list=$(sbp3 map list --format=list) || fail "map list --format=list failed: $out_ml_list"
[ "$out_ml_list" = "stacked-demo" ] || fail "map list --format=list expected stacked-demo, got: $out_ml_list"
out_mr_eq=$(sbp3 map r stacked-demo --format=table) || fail "map r --format=table failed: $out_mr_eq"
echo "$out_mr_eq" | grep -q "stacked-demo" || fail "map r --format=table output: $out_mr_eq"
out_mc_eq=$(sbp3 map check stacked-demo --format=json) || fail "map check --format=json failed: $out_mc_eq"
echo "$out_mc_eq" | jq -e '.ok == true' >/dev/null || fail "map check --format=json verdict: $out_mc_eq"
for bad_m in \
  "map list --format=json --format table" \
  "map r stacked-demo --format=list" \
  "map r stacked-demo --format json --format=table" \
  "map check stacked-demo --format list" \
  "map wave stacked-demo --format=list" \
  "map diagram stacked-demo --format list" \
  "release --map mack --dry-run --format=list" \
  "release --map mack --dry-run --format json --format=table"; do
  rc=0
  # shellcheck disable=SC2086
  out_bm=$(sbp3 $bad_m 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "$bad_m expected exit 2, got $rc: $out_bm"
  echo "$out_bm" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "$bad_m expected E_USAGE: $out_bm"
done

# Pin a legacy activation once; neither the checkout nor --base owns policy.
(
  export HOME="$work/pin-home" BP3_DB="$work/pin.sqlite" BP3_DESKS_DIR="$work/pin-desks"
  mkdir -p "$HOME" "$work/pin/docs/maps/pin"
  cd "$work/pin"
  export BP3_ROOT="$PWD"
  git init -q -b master
  git config user.email test@example.org
  git config user.name Tester
  printf '%s\n' '{"version":1,"repo":"pin","lifecycle":"alpha"}' > backpack.json
  mapfile=docs/maps/pin/map.json
  printf '%s\n' '{"version":1,"id":"pin","title":"Pin","context":"c","status":"proposed","tldr":"t","tracks":[{"id":"old","title":"Old"}],"quests":[{"slug":"finish","summary":"s","track":"old","owns":["src/"]}]}' > "$mapfile"
  git add . && git commit -qm legacy
  (
    git branch -m trunk
    {
      export BP3_DB="$work/no-target.sqlite"
      git branch topic
      "$bin" map start pin >/dev/null
      git switch -q topic
      git commit -q --allow-empty -m diverge
      git switch -q trunk
      "$bin" map start pin | jq -e '.idempotent' >/dev/null
      "$bin" map cancel pin --reason ordinary >/dev/null
      export BP3_DB="$work/managed.sqlite"
      git switch -qc map/upstream
      jq '.tracks[0].id="integration" | .quests[0].track="integration"' "$mapfile" > new
      mv new "$mapfile" && git commit -qam upstream
      git switch -q trunk
      jq '.release.target="map/upstream"' backpack.json > new && mv new backpack.json
      if "$bin" map start pin; then fail "managed checkout target accepted"; fi
      git commit -qam "managed target"
      if "$bin" map start pin; then fail "managed committed target accepted"; fi
      "$bin" map r pin | jq -e '.map_events==[]' >/dev/null
      git revert --no-edit HEAD >/dev/null
      git branch -D map/upstream >/dev/null
      export BP3_DB="$work/ambiguous.sqlite"
      git branch -D topic >/dev/null
      jq '.tracks[0].id="integration" | .quests[0].track="integration"' "$mapfile" > new
      mv new "$mapfile" && git commit -qam review
      git switch -qc topic
      if "$bin" map start pin; then fail "identical unconfigured branches selected a root"; fi
      git restore --source=HEAD~1 "$mapfile"
      jq '.release.target="topic"' backpack.json > new && mv new backpack.json
      git commit -qam nominate
      if "$bin" map start pin; then fail "self-nominating topic became authority"; fi
      "$bin" map r pin | jq -e '.map_events==[]' >/dev/null
      git switch -q trunk
      git branch -D topic >/dev/null
      git revert --no-edit HEAD >/dev/null
    }
    jq '.release.target="trunk"' backpack.json > new && mv new backpack.json
    git commit -qam trunk
    export BP3_DB="$work/trunk.sqlite"
    git branch topic
    "$bin" map start pin | jq -e '.ok' >/dev/null
    git commit -q --allow-empty -m "unrelated work"
    "$bin" map start pin | jq -e '.idempotent' >/dev/null
    git branch -d topic >/dev/null
    git branch archive HEAD~2
    "$bin" map wave-pass pin --wave 1 --commit HEAD --reason ordinary | jq -e '.next_wave==2' >/dev/null
    git branch -d archive >/dev/null
    "$bin" harness desk prepare --map pin | jq -e '.ok' >/dev/null
    "$bin" harness desk release --map pin >/dev/null
    git branch -d map/pin >/dev/null
    git switch -qc map/pin
    jq 'del(.release)' backpack.json > new && mv new backpack.json
    git commit -qam redirect
    export BP3_DB="$work/redirect.sqlite"
    git switch -q trunk
    jq '.tracks[0].id="integration" | .quests[0].track="integration"' "$mapfile" > new
    mv new "$mapfile" && git commit -qam review
    git switch -q map/pin
    rc=0; out=$("$bin" map start pin) || rc=$?
    [ "$rc" -ne 0 ] || fail "candidate approved itself"
    jq -e '.error.code=="E_INVALID_SPEC" or .error.code=="E_INVALID_CONFIG"' <<<"$out" >/dev/null
    "$bin" map r pin | jq -e '.map_events==[]' >/dev/null
    git switch -q trunk
    git branch -D map/pin >/dev/null
    git revert --no-edit HEAD >/dev/null
    git branch -m master
    git restore --source=HEAD~4 backpack.json
    git commit -qam "restore manifest"
  )
  git branch old
  "$bin" map start pin --reason '{"kind":"policy","v":1}' >/dev/null
  jq '.tracks[0].id="integration" | .quests[0].track="integration"' "$mapfile" > new
  mv new "$mapfile"
  git commit -qam approved
  deny_pin() {
    local out rc=0 expected=$1
    shift
    out=$("$bin" "$@") || rc=$?
    [ "$rc" -ne 0 ] || fail "unexpected success: $out"
    jq -e --arg e "$expected" '.error.code==$e' <<<"$out" >/dev/null || fail "expected $expected: $out"
  }
  deny_pin E_INVALID_SPEC map cancel pin --reason unpinned
  git show old:"$mapfile" > "$mapfile"
  jq '.release.target="old"' backpack.json > new && mv new backpack.json
  deny_pin E_INVALID_CONFIG map start pin
  git restore .
  "$bin" map start pin >/dev/null 2>&1 && fail "bootstrap without source"
  git branch map/pin
  "$bin" map start pin >/dev/null
  "$bin" map start pin >/dev/null
  "$bin" map r pin | jq -e '[.map_events[].edge]==["start","wave_start"]' >/dev/null
  git branch -d map/pin >/dev/null
  deny_pin E_INVALID_SPEC harness desk prepare --map pin --base old
  ! git show-ref --verify --quiet refs/heads/map/pin || fail "residual branch"
  [ "$(git worktree list --porcelain | grep -c '^worktree ')" = 1 ] || fail "residual desk"
  "$bin" harness desk list | jq -e '.worktrees==[]' >/dev/null

  # An approved upstream advance before first allocation is not map work.
  late_pin() { env BP3_DB="$work/late.sqlite" "$bin" "$@"; }
  git branch map/pin
  late_pin map start pin >/dev/null
  BP3_DECIDER=human late_pin map unlock pin --quest finish --reason fixture >/dev/null
  git branch -d map/pin >/dev/null
  git commit -q --allow-empty -m unrelated
  tip=$(git rev-parse HEAD)
  next=$(git commit-tree "$tip^{tree}" -p "$tip" -m next)
  late_pin release --commit "$next" --dry-run | jq -e '.ok' >/dev/null
  # An interrupted, unrecorded branch is not evidence. Fail closed until
  # an operator has verified the unchanged tip and retired that branch.
  git branch map/pin "$tip"
  if late_pin release --commit "$next" --dry-run >"$work/denied"; then
    fail "trusted unrecorded branch"
  fi
  jq -e '.error.code=="E_NOT_READY"' "$work/denied" >/dev/null
  git update-ref -d refs/heads/map/pin "$tip"
  late_desk=$(late_pin harness desk prepare --map pin --base master | jq -er .path)
  late_pin release --commit "$next" --dry-run | jq -e '.ok' >/dev/null
  git -C "$late_desk" commit -q --allow-empty -m protected
  if late_pin release --commit "$(git rev-parse map/pin)" --dry-run >"$work/denied"; then
    fail "released protected delayed allocation"
  fi
  jq -e '.error.code=="E_NOT_READY"' "$work/denied" >/dev/null
)
for pid in "${proof_pids[@]}"; do wait "$pid"; done
echo "map suite: ok"

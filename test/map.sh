#!/usr/bin/env bash
# Thin real-git smoke fixture for `bp3 map` worktree desks, merge/wave-pass
# checkpoints, `--branch` isolation, and `bp3 release --map` (clamp, Desk_missing,
# Doc_only lint + TTY stderr, --ack-session + replay, landed/canceled E_ILLEGAL_EDGE).
# Full SQLite/FSM/check/wave/shared_context/xrepo matrices live in test/unit/test_map.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
bin="$root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 2; }
work=$(mktemp -d)
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
proof_pids=()
cleanup() {
  for pid in "${proof_pids[@]:-}"; do wait "$pid" 2>/dev/null || :; done
  rm -rf "$work"
}
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
mk_q() { printf '{"version":1,"quest":"%s","status":"proposed","date":"2026-12-01","title":"%s","tldr":"t","bump":"%s","closes_tickets":%s,"chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' "$1" "$1" "$2" "${3:-[]}"; }

repo="$work/repo"; desks="$work/desks"; home="$work/home"
mkdir -p "$home" "$repo/plans" "$repo/docs/maps/demo" "$repo/docs/maps/can" "$repo/docs/quests/w1a" "$repo/docs/quests/w1b" "$repo/docs/quests/w2" "$repo/docs/icebox" "$desks"
cp "$root/plans/default.yaml" "$repo/plans/"
printf '{"version":1,"repo":"map-fx","lifecycle":"alpha"}\n' > "$repo/backpack.json"
printf '0.1.0\n' > "$repo/VERSION"
printf 'lint:\n\t@true\n' > "$repo/Makefile"
git -C "$repo" init -q -b master && git -C "$repo" config user.email t@t.t && git -C "$repo" config user.name t
bp3m() { (cd "$repo" && env -u BP3_ROOT HOME="$home" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" BP3_HARNESS=pi BP3_MODEL=gpt-5 "$bin" "$@"); }
refuse_m() {
  local want_rc=$1 code=$2 out rc=0; shift 2
  out=$(bp3m "$@" 2>&1) || rc=$?
  [ "$rc" -eq "$want_rc" ] || fail "$* expected rc=$want_rc got $rc: $out"
  echo "$out" | jq -e --arg c "$code" '.error.code == $c' >/dev/null || fail "$* expected $code: $out"
}
bp3m repo add "$repo" --name map-fx >/dev/null
# Launch isolated reviewed-map proof scenarios in parallel
mkdir -p "$work/proof/plans" "$work/proof/docs/quests/q1" "$work/proof/docs/quests/q2"
cp "$root/plans/default.yaml" "$work/proof/plans/"
printf '{"version":1,"quest":"q1","status":"proposed","date":"2026-11-30","title":"Q1","tldr":"t","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$work/proof/docs/quests/q1/quest.json"
printf '{"version":1,"quest":"q2","status":"proposed","date":"2026-11-30","title":"Q2","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$work/proof/docs/quests/q2/quest.json"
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
    REAL_GIT=$(command -v git)
    MAP_OBJ=$(git rev-parse "$sha:docs/maps/proof/map.json")
    mkdir -p "$work/leg-bin"
    cat >"$work/leg-bin/git" <<SH
#!/bin/sh
case "\$*" in
  *"cat-file blob $MAP_OBJ"|*"show "*":docs/maps/proof/map.json") "$REAL_GIT" "\$@" | awk '{gsub(/integration/,"aggregation");print}';;
  *"status --porcelain"*) "$REAL_GIT" "\$@" | awk '!/docs\\/maps\\/proof\\/map\\.json\$/';;
  *) exec "$REAL_GIT" "\$@";;
esac
SH
    chmod +x "$work/leg-bin/git"
    git switch -q map/proof
    awk '{gsub(/integration/,"aggregation");print}' docs/maps/proof/map.json >"$work/leg-map.json"
    cp "$work/leg-map.json" docs/maps/proof/map.json
    PATH="$work/leg-bin:$PATH" proof_cmd map start proof >/dev/null
    PATH="$work/leg-bin:$PATH" proof_cmd q c --file docs/quests/q1/quest.json --base "$approved" >/dev/null
    git restore docs/maps/proof/map.json
    git switch -q quest/q1
    proof_cmd q q1 n n1 e handoff --commit HEAD --reason built >/dev/null
    git switch -q map/proof
    cp "$work/leg-map.json" docs/maps/proof/map.json
    PATH="$work/leg-bin:$PATH" proof_cmd map merged proof --quest q1 --commit "$sha" --reason merged >/dev/null
    PATH="$work/leg-bin:$PATH" pass | jq -e '.next_wave==2' >/dev/null
    git restore docs/maps/proof/map.json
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
  grep -Fq '**prove by (cmds):** true' "$brief"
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

  # Ordinary maps in a separate ledger can record a landed merge and release cleanly.
  ledger=legacy-merge
  proof_cmd map start ordinary >/dev/null
  proof_cmd q c --file docs/quests/q1/quest.json >/dev/null
  git switch -q map/ordinary
  echo ord > ord.txt && git add ord.txt && git commit -qm ord
  proof_cmd q q1 n n1 e handoff --commit HEAD --reason ok >/dev/null
  proof_cmd map merged ordinary --quest q1 --commit HEAD --reason recorded >/dev/null
  git switch -q master
  BP3_DECIDER=human proof_cmd release --map ordinary --no-gh --no-deploy |
    jq -e '.ok and .map_status=="landed" and .promoted_quests==["q1"]' >/dev/null
}

# Separate repos and ledgers, including independent positive proof chains.
for scenario in evidence terminal challenge promotion preview recovery install; do
  proof_cases "$scenario" &
  proof_pids+=("$!")
done
t1=$(bp3m ticket add --to map-fx --from map-fx --kind feature --title "map ticket" | jq -r .ticket.id)

mk_q w1a patch "[$t1]" > "$repo/docs/quests/w1a/quest.json"
mk_q w1b major "[]" > "$repo/docs/quests/w1b/quest.json"
mk_q w2 patch "[]" > "$repo/docs/quests/w2/quest.json"
cat > "$repo/docs/maps/demo/map.json" <<'EOF'
{"version":1,"id":"demo","title":"Demo","tldr":"Two-wave map smoke.","context":"ctx","status":"proposed","tracks":[{"id":"c","title":"Core"}],"quests":[{"slug":"w1a","track":"c","summary":"W1a","depends_on":[],"owns":["src/a/**"]},{"slug":"w1b","track":"c","summary":"W1b","depends_on":[],"owns":["src/b/**"]},{"slug":"w2","track":"c","summary":"W2","depends_on":["w1a","w1b"],"owns":["src/c/**"]}]}
EOF
cat > "$repo/docs/maps/can/map.json" <<'EOF'
{"version":1,"id":"can","title":"Canceled","tldr":"t","context":"c","status":"proposed","tracks":[{"id":"c","title":"Core"}],"quests":[{"slug":"w1a","track":"c","summary":"W1a","depends_on":[],"owns":["src/a/**"]}]}
EOF
git -C "$repo" add -A && git -C "$repo" commit -qm "init map smoke" && git -C "$repo" tag -a v0.1.0 -m v0.1.0

# 1. Fail-closed + positive --branch <ref> isolation + canceled map release E_ILLEGAL_EDGE
git -C "$repo" checkout -qb draft/alt-dag
jq '.quests[0].summary = "Alt W1a"' "$repo/docs/maps/demo/map.json" > "$work/alt.json" && mv "$work/alt.json" "$repo/docs/maps/demo/map.json"
git -C "$repo" add docs/maps/demo/map.json && git -C "$repo" commit -qm "alt dag"
git -C "$repo" checkout -qb no-map-br && git -C "$repo" rm -q docs/maps/demo/map.json && git -C "$repo" commit -qm "drop map"
git -C "$repo" checkout -q master
bp3m map r demo --branch draft/alt-dag | jq -e '.ok and .map.source == "branch:draft/alt-dag:docs/maps/demo/map.json" and .quests[0].summary == "Alt W1a"' >/dev/null || fail "branch alt-dag"
refuse_m 2 E_NOT_FOUND map check demo --branch no-map-br
git -C "$repo" branch map/can
bp3m map start can >/dev/null && bp3m map cancel can --reason "drop" >/dev/null
BP3_DECIDER=human refuse_m 1 E_ILLEGAL_EDGE release --map can --no-gh

# 2. desk prepare --map auto-starts in SQLite; invalid --base refuses E_NOT_FOUND; premature w2 refused; concurrent w1a+w1b
refuse_m 2 E_NOT_FOUND harness desk prepare --quest w1a --base bogus-ref
MDESK=$(bp3m harness desk prepare --map demo | jq -r .path)
[ -d "$MDESK" ] && [ "$(git -C "$MDESK" rev-parse --abbrev-ref HEAD)" = "map/demo" ] || fail "map desk"
jq -e '.status == "proposed"' "$repo/docs/maps/demo/map.json" >/dev/null || fail "map.json dirtied"
base=$(git -C "$MDESK" rev-parse HEAD)
refuse_m 1 E_NOT_READY harness desk prepare --quest w2 --base map/demo
bp3m harness desk prepare --quest w1a --base map/demo > "$work/w1a.json" & p1=$!
bp3m harness desk prepare --quest w1b --base map/demo > "$work/w1b.json" & p2=$!
wait "$p1" "$p2" || fail "concurrent wave-1 starts"
bp3m map r demo | jq -e '([.map_events[] | select(.edge == "quest_started" and .wave == 1) | .quest] | sort) == ["w1a","w1b"]' >/dev/null || fail "concurrent quest_started"

# 3. Complete Wave 1, prove premature merge refusal, real merge, W_MAP_MERGE_DRIFT, dirty wave-pass refusal, wave-pass
for q in w1a w1b; do
  bp3m q c --file "docs/quests/$q/quest.json" >/dev/null
  qdesk=$(jq -r .path "$work/$q.json")
  mkdir -p "$qdesk/src/$q" && printf '%s\n' "$q" > "$qdesk/src/$q/f.txt"
  git -C "$qdesk" add -A && git -C "$qdesk" commit -qm "$q work"
  sha=$(git -C "$qdesk" rev-parse HEAD)
  (cd "$qdesk" && BP3_ROOT="$qdesk" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" q "$q" n n1 e handoff --commit "$sha" --reason "done" >/dev/null)
  [ "$q" != w1a ] || refuse_m 1 E_NOT_READY map merged demo --quest w1a --commit "$sha" --reason early
  git -C "$MDESK" merge --no-ff -qm "merge $q" "quest/$q"
  msha=$(git -C "$MDESK" rev-parse HEAD)
  bp3m map merged demo --quest "$q" --commit "$msha" --reason integrated >/dev/null
  bp3m harness desk release --quest "$q" >/dev/null
done
git -C "$MDESK" reset -q --hard "$base"
bp3m map check demo | jq -e 'any(.warnings[]; .code == "W_MAP_MERGE_DRIFT")' >/dev/null || fail "W_MAP_MERGE_DRIFT"
git -C "$MDESK" reset -q --hard "$msha"
touch "$MDESK/dirty.tmp"
refuse_m 1 E_DIRTY_TREE map wave-pass demo --wave 1 --commit "$msha" --reason dirty
rm -f "$MDESK/dirty.tmp"
bp3m map wave-pass demo --wave 1 --commit "$msha" --reason "w1 green" | jq -e '.ok and .next_wave == 2' >/dev/null || fail "wave-pass"

# 4. E_MAP_INCOMPLETE while w2 open; complete w2 -> W_PRE_PROD_MAJOR_CLAMPED dry-run, Desk_missing, Doc_only + TTY stderr + --ack-session + replay + landed E_ILLEGAL_EDGE
BP3_DECIDER=human refuse_m 1 E_MAP_INCOMPLETE release --map demo --no-gh
bp3m q c --file docs/quests/w2/quest.json >/dev/null
q2desk=$(bp3m harness desk prepare --quest w2 --base map/demo | jq -r .path)
mkdir -p "$q2desk/src/c" && printf 'w2\n' > "$q2desk/src/c/f.txt"
git -C "$q2desk" add -A && git -C "$q2desk" commit -qm "w2 work"
sha2=$(git -C "$q2desk" rev-parse HEAD)
(cd "$q2desk" && BP3_ROOT="$q2desk" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" q w2 n n1 e handoff --commit "$sha2" --reason "done" >/dev/null)
git -C "$MDESK" merge --no-ff -qm "merge w2" quest/w2
bp3m harness desk release --quest w2 >/dev/null
# Advance master with pure VERSION + icebox (Doc_only lint skip) and delete $MDESK (Desk_missing recovery)
printf '0.2.0\n' > "$repo/VERSION"
printf '{"version":1,"slug":"ib-side","status":"frozen","date":"2026-12-18","promoted":null,"title":"side"}\n' > "$repo/docs/icebox/ib-side.json"
git -C "$repo" add VERSION docs/icebox/ib-side.json && git -C "$repo" commit -qm "chore(release): v0.2.0" && git -C "$repo" tag -a v0.2.0 -m v0.2.0
rm -rf -- "$MDESK"
dry=$(bp3m release --map demo --dry-run --no-gh --no-deploy)
echo "$dry" | jq -e --argjson t "$t1" '.ok and .declared_bump == "major" and .bump == "minor" and .tag == "v0.3.0" and .closed_tickets == [$t] and any(.warnings[]; .code == "W_PRE_PROD_MAJOR_CLAMPED")' >/dev/null || fail "dry-run clamp: $dry"
dig=$(echo "$dry" | jq -r .preview_digest)
repo_real=$(cd "$repo" && pwd -P); pi_dir="$home/.pi/agent/sessions/--$(printf '%s' "${repo_real#/}" | tr '/' '-')--"; mkdir -p "$pi_dir"
ts=$(date -u -v+60S '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -d '+60 seconds' '+%Y-%m-%dT%H:%M:%SZ')
printf '{"type":"session","id":"s-map","timestamp":"%s"}\n{"type":"message","timestamp":"%s","message":{"role":"toolResult","toolCallId":"m1","isError":false,"content":[{"type":"text","text":"{\\"ok\\":true,\\"map\\":\\"demo\\",\\"tag\\":\\"v0.3.0\\",\\"preview_digest\\":\\"%s\\"}"}]}}\n{"type":"message","timestamp":"%s","message":{"role":"user","content":[{"type":"text","text":"LGTM"}]}}\n' "$ts" "$ts" "$dig" "$ts" > "$pi_dir/2026-12-18_s-map.jsonl"
mv_out="$work/mv.out"
# shellcheck disable=SC2016 # intentional positional args inside sh -c
mv_err=$(cd "$repo" && env -u BP3_ROOT HOME="$home" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" BP3_HARNESS=pi BP3_MODEL=gpt-5 BP3_RELEASE_VERIFY_CMD=false script -q /dev/null sh -c '"$1" release --map demo --no-gh --no-deploy --ack-session s-map --ack-step 3 --preview-digest "$2" >"$3"' _ "$bin" "$dig" "$mv_out" </dev/null | tr -d '\r')
jq -e --argjson t "$t1" '.ok and .tag == "v0.3.0" and .drift_kind == "doc_only" and .verified_merged == "lint" and .approver == "human" and .executor.decider == "agent" and .map_status == "landed" and .closed_tickets == [$t]' "$mv_out" >/dev/null || fail "acked PTY release: $(cat "$mv_out")"
printf '%s\n' "$mv_err" | grep -qF "bp3 release: verify:" || fail "PTY stderr missing verify: $mv_err"
[ "$(sqlite3 "$work/bp3.sqlite" "SELECT decider FROM map_events WHERE map_slug='demo' AND edge='promote';")" = "agent" ] || fail "map_events.decider"
[ "$(sqlite3 "$work/bp3.sqlite" "SELECT approver || ':' || executor_decider FROM release_acks WHERE mode='map' AND target_id='demo';")" = "human:agent" ] || fail "release_acks"
refuse_m 1 E_ACK_REPLAY release --map demo --no-gh --no-deploy --ack-session s-map --ack-step 3 --preview-digest "$dig"
git -C "$repo" branch map/demo
BP3_DECIDER=human refuse_m 1 E_ILLEGAL_EDGE release --map demo --no-gh
[ "$(bp3m ticket read "$t1" | jq -r .ticket.status)" = "done" ] || fail "ticket not closed"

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
    pin_desk=$("$bin" harness desk prepare --map pin | jq -er .path)
    mkdir -p "$pin_desk/plans" && cp "$root/plans/default.yaml" "$pin_desk/plans/"
    git -C "$pin_desk" add plans/default.yaml && git -C "$pin_desk" commit -qm "add plan"
    (cd "$pin_desk" && BP3_ROOT="$pin_desk" "$bin" q c finish >/dev/null && BP3_ROOT="$pin_desk" "$bin" q finish c n1 --kind direct >/dev/null)
    fdesk=$(cd "$pin_desk" && BP3_ROOT="$pin_desk" "$bin" harness desk prepare --quest finish --base map/pin | jq -er .path)
    echo ok > "$fdesk/f.txt" && git -C "$fdesk" add f.txt && git -C "$fdesk" commit -qm finish
    (cd "$fdesk" && BP3_ROOT="$fdesk" "$bin" q finish n n1 e handoff --commit HEAD --reason ok >/dev/null)
    git -C "$pin_desk" merge --no-ff -qm "merge finish" quest/finish
    pin_head=$(git -C "$pin_desk" rev-parse HEAD)
    "$bin" map merged pin --quest finish --commit "$pin_head" --reason integrated >/dev/null
    "$bin" harness desk release --quest finish >/dev/null
    "$bin" map wave-pass pin --wave 1 --commit "$pin_head" --reason ordinary | jq -e '.next_wave==2' >/dev/null
    git branch -d archive >/dev/null
    "$bin" harness desk release --map pin >/dev/null
    git branch -D map/pin >/dev/null
    git branch -D quest/finish >/dev/null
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

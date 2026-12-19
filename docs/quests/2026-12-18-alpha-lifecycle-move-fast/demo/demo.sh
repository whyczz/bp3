#!/usr/bin/env bash
# Runnable sandbox demo for 2026-12-18-alpha-lifecycle-move-fast:
# 1. Cold Red_chair grader brief & Pass red-chair brief under lifecycle=alpha (MOVE FAST) vs prod (strict).
# 2. Alpha verb-removal quest (declared bump=major, no blast_radius, no compat shim):
#    refuses unauthorized release (E_HUMAN_REQUIRED), then ships in 1 authorized bp3 release call
#    clamping major->minor with W_PRE_PROD_MAJOR_CLAMPED and ## Breaking changes before ## What changed.
# 3. Prod major quest keeps unclamped major bump (v1.0.0) with ## Breaking changes and zero clamp warning.
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/../../../.." && pwd)
qbin="$repo_root/_build/default/src/quest/main.exe"
if [ ! -x "$qbin" ]; then
  echo "Building bp3 binary..."
  dune build --root "$repo_root" src/quest/main.exe
fi

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

export BP3_DB="$work/bp3.sqlite"
export BP3_DESKS_DIR="$work/desks"
export BP3_HARNESS=agy
export BP3_MODEL=demo
unset BP3_DECIDER || true

say() { printf '\n==> %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

demo_repo="$work/alpha-demo"
mkdir -p "$demo_repo/plans" "$demo_repo/docs/quests/q-drop-verb" "$demo_repo/docs/quests/q-prod-check"
cp "$repo_root"/plans/*.yaml "$demo_repo/plans/"
printf '{"version":1,"repo":"alpha-demo","lifecycle":"alpha","execution":{"gate":"true"}}\n' > "$demo_repo/backpack.json"
printf '0.1.0\n' > "$demo_repo/VERSION"

cat > "$demo_repo/docs/quests/q-drop-verb/quest.json" <<'EOF'
{
  "version": 1, "quest": "q-drop-verb", "status": "proposed", "date": "2026-12-18",
  "title": "Drop legacy CLI verb", "tldr": "Remove unused verb cleanly with zero compat shim.",
  "bump": "major",
  "chapters": {
    "nodes": [{
      "id": "n1", "title": "remove-verb", "tldr": "Delete legacy CLI verb directly.",
      "kind": "code", "intent": "remove verb", "output": "cli.txt",
      "acceptance": {"objective": "verb deleted", "prove_by": ["true"], "done_when": "green"}
    }]
  }
}
EOF

cat > "$demo_repo/docs/quests/q-prod-check/quest.json" <<'EOF'
{
  "version": 1, "quest": "q-prod-check", "status": "proposed", "date": "2026-12-18",
  "title": "Prod API change", "tldr": "Strict prod quest retaining blast_radius and rollback checks.",
  "bump": "major", "lifecycle": "prod",
  "blast_radius": {"surfaces": ["api"], "backwards_compat": "dual-read", "rollback": "revert commit"},
  "chapters": {
    "nodes": [{
      "id": "n1", "title": "update-api", "tldr": "Update API contract with rollback path.",
      "kind": "code", "intent": "update api", "output": "api.txt",
      "acceptance": {"objective": "api updated", "prove_by": ["true"], "done_when": "green"}
    }]
  }
}
EOF

git -C "$demo_repo" init -q -b master
git -C "$demo_repo" config user.email "demo@example.com"
git -C "$demo_repo" config user.name "Demo User"
git -C "$demo_repo" add -A
git -C "$demo_repo" commit -qm "chore: initial alpha demo repo"
git -C "$demo_repo" tag -a v0.1.0 -m "v0.1.0"

run_bp3() {
  (cd "$demo_repo" && BP3_ROOT="$demo_repo" "$qbin" "$@")
}

say "1. Cold Red_chair grader brief: alpha (MOVE FAST, skips Blast radius) vs prod (strict rollback + Blast radius)"
run_bp3 q c q-drop-verb --file docs/quests/q-drop-verb/quest.json >/dev/null
printf 'verb removed\n' > "$demo_repo/cli.txt"
git -C "$demo_repo" add cli.txt && git -C "$demo_repo" commit -qm "feat!: remove legacy CLI verb"
alpha_sha=$(git -C "$demo_repo" rev-parse HEAD)
run_bp3 q q-drop-verb n n1 e handoff --commit "$alpha_sha" --reason "verb removed" >/dev/null

alpha_brief=$(run_bp3 q q-drop-verb n n1 brief --role red-chair | jq -r .brief)
printf '%s\n' "$alpha_brief" | grep -E '^(Lifecycle:|Adversarial review focus:)'
printf '%s\n' "$alpha_brief" | grep -qF "MOVE FAST" || fail "alpha brief missing MOVE FAST"
printf '%s\n' "$alpha_brief" | grep -qF "do NOT demand backwards-compat shims" || fail "alpha brief missing compat-shim exclusion"
printf '%s\n' "$alpha_brief" | grep -qF "destructive data/config safety" || fail "alpha brief missing destructive safety"
if printf '%s\n' "$alpha_brief" | grep -qF "Blast radius:"; then fail "alpha red-chair brief must skip Blast radius"; fi

run_bp3 q c q-prod-check --file docs/quests/q-prod-check/quest.json >/dev/null
printf 'api v2\n' > "$demo_repo/api.txt"
git -C "$demo_repo" add api.txt && git -C "$demo_repo" commit -qm "feat!: prod api update"
prod_sha=$(git -C "$demo_repo" rev-parse HEAD)
run_bp3 q q-prod-check n n1 e handoff --commit "$prod_sha" --reason "api updated" >/dev/null

prod_brief=$(run_bp3 q q-prod-check n n1 brief --role red-chair | jq -r .brief)
printf '%s\n' "$prod_brief" | grep -E '^(Lifecycle:|Blast radius:|Adversarial review focus:)'
printf '%s\n' "$prod_brief" | grep -qF "rollback/failure paths" || fail "prod brief missing rollback/failure paths"
printf '%s\n' "$prod_brief" | grep -qF "Blast radius: surfaces=api" || fail "prod brief missing Blast radius"

say "2. Planning Exit Pass red-chair brief under alpha scopes human-actor to destructive/credentials only"
pass_rc=$(run_bp3 pass render quest --stage exit --quest q-drop-verb | jq -r '.passes[] | select(.id == "red-chair") | .brief_path')
grep -F "External-setup hard-stop gate:" "$pass_rc"
grep -qF 'ONLY for destructive data/config mutations or irreducible external credentials/accounts/secrets/money' "$pass_rc" || fail "alpha pass brief missing destructive-only human-actor scoping"

say "3. Refusal path: unauthorized bp3 release fails closed with E_HUMAN_REQUIRED"
run_bp3 q q-drop-verb n n1 e grade --verdict ship --reason "verified" >/dev/null
rc=0
unauth=$(run_bp3 release q-drop-verb --no-gh --no-deploy 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "expected exit 1 for unauthorized release, got $rc"
echo "$unauth" | jq '{ok, error: {code: .error.code}}'
echo "$unauth" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "expected E_HUMAN_REQUIRED: $unauth"

say "4. Happy path: 1-shot authorized alpha verb-removal release clamps major->minor with ## Breaking changes"
out_alpha=$(BP3_DECIDER=human run_bp3 release q-drop-verb --no-gh --no-deploy)
echo "$out_alpha" | jq '{ok, lifecycle, declared_bump, bump, tag, warnings: [.warnings[]?.code]}'
echo "$out_alpha" | jq -e '.ok == true and .lifecycle == "alpha" and .declared_bump == "major" and .bump == "minor" and .tag == "v0.2.0" and (.warnings | any(.code == "W_PRE_PROD_MAJOR_CLAMPED"))' >/dev/null || fail "alpha release json mismatch: $out_alpha"
alpha_notes=$(echo "$out_alpha" | jq -r .notes)
printf '%s\n' "$alpha_notes"
awk '/^## Breaking changes$/{b=NR} /^## What changed$/{w=NR} END{exit !(b>0 && w>0 && b<w)}' <<< "$alpha_notes" || fail "Breaking changes must precede What changed"

say "5. Unchanged prod policy: prod major quest cuts v1.0.0 with ## Breaking changes and 0 clamp warnings"
run_bp3 q q-prod-check n n1 e grade --verdict ship --reason "verified" >/dev/null
out_prod=$(BP3_DECIDER=human run_bp3 release q-prod-check --no-gh --no-deploy)
echo "$out_prod" | jq '{ok, lifecycle, declared_bump, bump, tag, warnings: [.warnings[]?.code]}'
echo "$out_prod" | jq -e '.ok == true and .lifecycle == "prod" and .declared_bump == "major" and .bump == "major" and .tag == "v1.0.0" and ((.warnings // []) | any(.code == "W_PRE_PROD_MAJOR_CLAMPED") | not)' >/dev/null || fail "prod release json mismatch: $out_prod"
prod_notes=$(echo "$out_prod" | jq -r .notes)
printf '%s\n' "$prod_notes" | grep -qF "## Breaking changes" || fail "prod notes missing Breaking changes"
if printf '%s\n' "$prod_notes" | grep -qF "clamped to minor"; then fail "prod notes must not mention clamp"; fi

say "Demo passed: alpha MOVE FAST posture, Red_chair/Pass gating, clamped ## Breaking changes notes, and unchanged prod policy all verified."

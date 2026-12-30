#!/usr/bin/env bash
# Demo for 2026-12-29-auto-land-release:
#   1. Happy path: owner-gated ticket --auto-land -> --dry-run eligibility ->
#      bp3 release --commit <sha> --ticket <id> --auto (approver=policy:auto_land,
#      post-CAS ticket closure, annotated tag trailer) -> bp3 log --kind release projection.
#   2. Refusal paths: agent ticket --auto-land fails E_HUMAN_REQUIRED; candidate edit to
#      backpack.json fails E_AUTO_LAND_INELIGIBLE with zero ref/ticket mutations.
#   3. Recovery: owner toggles ticket auto-land --off / --on cleanly.
set -euo pipefail

root=$(cd "$(dirname "$0")/../../../.." && pwd)
bp3_bin="${BP3_Q_BIN:-$root/_build/default/src/quest/main.exe}"
if [ ! -x "$bp3_bin" ]; then
  echo "FAIL: build first: opam exec -- dune build src/quest/main.exe" >&2
  exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-auto-land.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

export BP3_DB="$work/bp3.sqlite"
export BP3_DESKS_DIR="$work/desks"
export BP3_GLOBAL_HOME="$work/home"
export BP3_COMPLETIONS_DIR="$work/completions"
unset BP3_DECIDER || true

repo="$work/demo-repo"
mkdir -p "$repo" "$BP3_DESKS_DIR" "$BP3_GLOBAL_HOME" "$BP3_COMPLETIONS_DIR"
git -C "$repo" init -q -b master
git -C "$repo" config user.name "Demo User"
git -C "$repo" config user.email "demo@example.com"

cat > "$repo/backpack.json" <<'EOF'
{
  "version": 1,
  "repo": "demo-repo",
  "lifecycle": "alpha",
  "execution": {
    "gate": "true"
  }
}
EOF
printf 'v1\n' > "$repo/app.txt"
git -C "$repo" add backpack.json app.txt
git -C "$repo" commit -q -m "chore: init demo-repo"
git -C "$repo" tag -a v0.1.0 -m "v0.1.0"
"$bp3_bin" repo add "$repo" --name demo-repo >/dev/null

echo "=== 1. Refusal A: agent cannot self-grant --auto-land (E_HUMAN_REQUIRED) ==="
set +e
refuse_ticket=$("$bp3_bin" ticket add --to demo-repo --kind bug --auto-land --title "Agent self-grant" --body "should fail")
rc=$?
set -e
echo "$refuse_ticket"
[ "$rc" -eq 1 ]
jq -e '.ok == false and .error.code == "E_HUMAN_REQUIRED"' <<<"$refuse_ticket" >/dev/null

echo
echo "=== 2. Happy path: owner opts ticket into --auto-land + dry-run + --auto release + log ==="
t_json=$(BP3_DECIDER=human "$bp3_bin" ticket add --to demo-repo --kind bug --auto-land --title "Fix greeting typo" --body "low-blast alpha fix")
echo "$t_json"
tid=$(jq -er '.ticket.id' <<<"$t_json")
jq -e '.ok == true and .ticket.auto_land == true' <<<"$t_json" >/dev/null

git -C "$repo" checkout -q -b fix/greeting
printf 'v2\n' > "$repo/app.txt"
git -C "$repo" add app.txt
git -C "$repo" commit -q -m "fix: update greeting"
fix_sha=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" checkout -q master

dry_json=$(cd "$repo" && "$bp3_bin" release --commit "$fix_sha" --ticket "$tid" --no-gh --no-deploy --dry-run)
echo "$dry_json" | jq '{ok, ready_to_release, tag, ticket_id, auto_land}'
jq -e '.ok == true and .ready_to_release == true and .auto_land.eligible == true and (.auto_land.reasons | length == 0)' <<<"$dry_json" >/dev/null

rel_json=$(cd "$repo" && "$bp3_bin" release --commit "$fix_sha" --ticket "$tid" --no-gh --no-deploy --auto)
echo "$rel_json" | jq '{ok, tag, approver, auto_land, closed_tickets}'
jq -e --argjson tid "$tid" '.ok == true and .tag == "v0.1.1" and .approver == "policy:auto_land" and .closed_tickets == [$tid]' <<<"$rel_json" >/dev/null

echo "--- annotated tag trailers ---"
git -C "$repo" for-each-ref --format='%(contents)' refs/tags/v0.1.1 | tee "$work/tag.txt"
grep -qF 'Approver: policy:auto_land' "$work/tag.txt"
grep -qF "Ticket: #$tid" "$work/tag.txt"

echo "--- bp3 log --kind release projection ---"
log_json=$("$bp3_bin" log --repo demo-repo --kind release --last 1d --format json)
echo "$log_json" | jq '[.events[] | {summary, approver: .meta.approver}]'
jq -e '.events | any(.meta.approver == "policy:auto_land")' <<<"$log_json" >/dev/null

echo
echo "=== 3. Refusal B: candidate touching backpack.json fails closed (E_AUTO_LAND_INELIGIBLE) ==="
t2_json=$(BP3_DECIDER=human "$bp3_bin" ticket add --to demo-repo --kind bug --auto-land --title "Policy edit" --body "must fail closed")
tid2=$(jq -er '.ticket.id' <<<"$t2_json")
git -C "$repo" checkout -q -b bad/policy
printf '{\n  "version": 1,\n  "repo": "demo-repo",\n  "lifecycle": "alpha",\n  "execution": { "gate": "echo pwn" }\n}\n' > "$repo/backpack.json"
git -C "$repo" add backpack.json
git -C "$repo" commit -q -m "chore: weaken gate"
bad_sha=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" checkout -q master
before_master=$(git -C "$repo" rev-parse master)

set +e
bad_rel=$(cd "$repo" && "$bp3_bin" release --commit "$bad_sha" --ticket "$tid2" --no-gh --no-deploy --auto)
rc=$?
set -e
echo "$bad_rel" | jq '{ok, code: .error.code, reasons: .error.facts.reasons}'
[ "$rc" -eq 1 ]
jq -e '.ok == false and .error.code == "E_AUTO_LAND_INELIGIBLE"' <<<"$bad_rel" >/dev/null
[ "$(git -C "$repo" rev-parse master)" = "$before_master" ]
"$bp3_bin" ticket read "$tid2" --format json | jq -e '.ticket.status == "open"' >/dev/null

echo
echo "=== 4. Recovery: owner toggles ticket auto-land --off / --on ==="
off_json=$(BP3_DECIDER=human "$bp3_bin" ticket auto-land "$tid2" --off)
on_json=$(BP3_DECIDER=human "$bp3_bin" ticket auto-land "$tid2" --on)
echo "$off_json" | jq '{id: .ticket.id, auto_land: .ticket.auto_land}'
echo "$on_json" | jq '{id: .ticket.id, auto_land: .ticket.auto_land}'
jq -e '.ticket.auto_land == false' <<<"$off_json" >/dev/null
jq -e '.ticket.auto_land == true' <<<"$on_json" >/dev/null

echo
echo "demo 2026-12-29-auto-land-release: ok"

#!/usr/bin/env bash
# Fixture test for `bp3 pass list|render` (planning middleware passes & Hickey simplifier lens).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export BP3_DB="$work/bp3.sqlite"
export BP3_DESKS_DIR="$work/desks"

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$work/repo/bin" "$work/repo/docs/quests/demo-q" "$work/repo/docs/maps/demo-m" "$work/repo/docs/passes"
cp "$root/bin/bp3" "$work/repo/bin/bp3"
cp "$root/_build/default/src/quest/main.exe" "$work/bp3-bin"
cd "$work/repo"
git init -q -b master
git config user.email t@t.t; git config user.name t
echo base > a.txt
git add a.txt bin/bp3 && git commit -qm base

p() { BP3_Q_BIN="$work/bp3-bin" ./bin/bp3 pass "$@"; }

# 1. Zero-config defaults (no backpack.json): pass list returns built-in entry(3) & exit(2)
out=$(p list) || fail "pass list default failed: $out"
echo "$out" | jq -e '.ok == true and ([.planning.entry[].id] == ["codebase-spirit","external-sota","simplifier"]) and ([.planning.exit[].id] == ["red-chair","simplifier"])' >/dev/null || fail "pass list json: $out"
tbl=$(p list --format table) || fail "pass list table failed"
echo "$tbl" | grep -qF "STAGE" || fail "pass list table header: $tbl"
echo "$tbl" | grep -qF "simplifier" || fail "pass list table simplifier: $tbl"

# 2. Entry render with --intent (no backpack.json -> Lifecycle omitted cleanly; writes outside git repo)
out=$(p render quest --stage entry --intent "Add SQLite cache") || fail "pass render quest entry failed: $out"
echo "$out" | jq -e '.ok == true and .skill == "quest" and .stage == "entry" and .target == null and (.passes | length) == 3 and all(.passes[]; .skipped == false and (.brief_digest | length) == 32 and (.prompt_stub | contains("Brief file: ")))' >/dev/null || fail "quest entry json: $out"
[ -z "$(git status --porcelain)" ] || fail "pass render dirtied git tree"
bp0=$(echo "$out" | jq -r '.passes[0].brief_path')
bp2=$(echo "$out" | jq -r '.passes[2].brief_path')
[ -f "$bp0" ] && [ -f "$bp2" ] || fail "brief files missing: $bp0 $bp2"
case "$bp0" in
  "$work/desks/"*"/briefs/passes/"*) ;;
  *) fail "brief path not under BP3_DESKS_DIR/briefs/passes/: $bp0" ;;
esac
grep -qF "Add SQLite cache" "$bp0" || fail "intent missing from brief"
grep -qF "simplifier.cut" "$bp2" || fail "simplifier.cut missing from simplifier brief"
grep -qF "0 cuts found — every piece load-bearing" "$bp2" || fail "0 cuts cert missing from simplifier brief"
if grep -qF "Lifecycle:" "$bp0"; then fail "Lifecycle should be omitted when backpack.json absent"; fi

# 3. Exit render on quest Book (with backpack.json + populated preflight_research & simplifier finding)
cat > backpack.json <<'JSON'
{
  "version": 1,
  "repo": "pass-fx",
  "lifecycle": "alpha",
  "lifecycle_note": "Wright Brothers",
  "execution": { "gate": "make check" }
}
JSON
cat > docs/quests/demo-q/quest.json <<'JSON'
{
  "version": 1,
  "quest": "demo-q",
  "status": "proposed",
  "title": "Demo Quest",
  "tldr": "Exercise bp3 pass render.",
  "bump": "minor",
  "chapters": {
    "shape": {
      "problem": "p",
      "goal": "g",
      "preflight_research": {
        "mode": "full",
        "summary": "Audited files and SOTA.",
        "files_read": ["a.txt"]
      }
    },
    "red_chair": {
      "findings": [
        { "id": "rc-1", "rule_id": "simplifier.cut", "severity": "major", "claim": "Cut dead flag" }
      ]
    },
    "nodes": [
      {"id":"node-query-1-budget","intent":"Bound query scans and rewrite unrelated help.",
       "acceptance":{"prove_by":["check scan count","check help text"]}},
      {"id":"node-type-1-record","intent":"Add a record field and update required constructors.",
       "acceptance":{"prove_by":["compile and check constructed values"]}}
    ]
  }
}
JSON

out_exit=$(p render quest --stage exit --quest demo-q) || fail "quest exit render failed: $out_exit"
echo "$out_exit" | jq -e '.ok == true and .stage == "exit" and .target == "quest:demo-q" and ([.passes[].id] == ["red-chair","simplifier"]) and all(.passes[]; .skipped == false)' >/dev/null || fail "quest exit json: $out_exit"
exit_simp=$(echo "$out_exit" | jq -r '.passes[1].brief_path')
grep -qF "Lifecycle: alpha (source: repo)" "$exit_simp" || fail "lifecycle missing in exit brief"
grep -qF "Deletion-First Cut List" "$exit_simp" || fail "exit simplifier heading missing"

# Exercise delivery, not a simulated reviewer verdict.
grep -qF 'docs/quests/demo-q/quest.json' "$exit_simp" || fail "missing sample Book"
grep -qF 'propose a concrete split' "$exit_simp" || fail "missing split question"
grep -qF 'test that fails today' "$exit_simp" || fail "missing proof per responsibility"
grep -qF 'invariant' "$exit_simp" || fail "missing indivisibility challenge"
grep -qF 'guidance, not gates' "$exit_simp" || fail "hard size gate"
echo "exit simplifier: $(grep -F 'propose a concrete split' "$exit_simp")"

# 4. red-ink Entry auto-skips populated preflight_research & simplifier.*, overridden by --force
out_ri=$(p render red-ink --stage entry --quest demo-q) || fail "red-ink entry failed: $out_ri"
echo "$out_ri" | jq -e '.ok == true and all(.passes[]; .skipped == true and .brief_path == null and .prompt_stub == null) and .passes[0].skip_reason == "preflight_research already populated" and .passes[2].skip_reason == "simplifier findings already recorded"' >/dev/null || fail "red-ink skip json: $out_ri"

out_ri_f=$(p render red-ink --stage entry --quest demo-q --force) || fail "red-ink entry --force failed: $out_ri_f"
echo "$out_ri_f" | jq -e '.ok == true and all(.passes[]; .skipped == false and (.brief_path | length) > 0)' >/dev/null || fail "red-ink force json: $out_ri_f"

# 5. Map Book render works and prefers map.red-ink.json when present
cat > docs/maps/demo-m/map.json <<'JSON'
{ "version": 1, "map": "demo-m", "status": "proposed", "lifecycle": "beta", "title": "Demo Map", "quests": [] }
JSON
cat > docs/maps/demo-m/map.red-ink.json <<'JSON'
{ "version": 1, "map": "demo-m", "status": "proposed", "lifecycle": "prod", "title": "Working Copy Map", "quests": [] }
JSON
out_map=$(p render map --stage exit --map demo-m) || fail "map exit render failed: $out_map"
echo "$out_map" | jq -e '.ok == true and .skill == "map" and .target == "map:demo-m" and (.passes | length) == 2' >/dev/null || fail "map exit json: $out_map"
map_rc=$(echo "$out_map" | jq -r '.passes[0].brief_path')
grep -qF "docs/maps/demo-m/map.red-ink.json" "$map_rc" || fail "did not prefer map.red-ink.json"
grep -qF "Lifecycle: prod (source: map)" "$map_rc" || fail "map lifecycle not resolved"

# 6. Multiple custom prompt_file lenses in backpack.json (both rendered cleanly; missing file -> E_NOT_FOUND)
printf 'Check tail slippage and VaR invariants.\n' > docs/passes/quant-risk.md
printf 'Audit capability boundaries and secret handling.\n' > docs/passes/sec-audit.md
cat > backpack.json <<'JSON'
{
  "version": 1,
  "repo": "pass-fx",
  "lifecycle": "alpha",
  "planning": {
    "passes": {
      "entry": [
        { "id": "quant-risk", "model": "pro", "prompt_file": "docs/passes/quant-risk.md" },
        { "id": "sec-audit", "prompt_file": "docs/passes/sec-audit.md" }
      ]
    }
  }
}
JSON
out_cust=$(p render quest --stage entry --intent "Order router") || fail "custom prompt_file render failed: $out_cust"
echo "$out_cust" | jq -e '.ok == true and (.passes | length) == 2 and .passes[0].id == "quant-risk" and .passes[0].model == "pro" and .passes[1].id == "sec-audit" and .passes[1].model == null' >/dev/null || fail "custom passes json: $out_cust"
c0=$(echo "$out_cust" | jq -r '.passes[0].brief_path')
c1=$(echo "$out_cust" | jq -r '.passes[1].brief_path')
grep -qF "Check tail slippage and VaR invariants." "$c0" || fail "custom prompt 0 missing"
grep -qF "Audit capability boundaries and secret handling." "$c1" || fail "custom prompt 1 missing"

rm docs/passes/sec-audit.md
if err_nf=$(p render quest --stage entry --intent "Order router" 2>&1); then fail "missing prompt_file accepted"; fi
echo "$err_nf" | jq -e '.ok == false and .error.code == "E_NOT_FOUND"' >/dev/null || fail "missing prompt_file code: $err_nf"

# 7. Refusals: --quest + --map, --intent on exit, missing target on exit/red-ink, missing quest book, legacy grade key
printf '{"version":1,"repo":"pass-fx","lifecycle":"alpha"}\n' > backpack.json
if err_both=$(p render quest --stage exit --quest demo-q --map demo-m 2>&1); then fail "both --quest and --map accepted"; fi
echo "$err_both" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "both targets code: $err_both"

if err_int=$(p render quest --stage exit --quest demo-q --intent "nope" 2>&1); then fail "--intent on exit accepted"; fi
echo "$err_int" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "intent on exit code: $err_int"

if err_notgt=$(p render quest --stage exit 2>&1); then fail "exit without target accepted"; fi
echo "$err_notgt" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "exit without target code: $err_notgt"

if err_rinotgt=$(p render red-ink --stage entry 2>&1); then fail "red-ink without target accepted"; fi
echo "$err_rinotgt" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "red-ink without target code: $err_rinotgt"

if err_miss=$(p render quest --stage exit --quest no-such-quest 2>&1); then fail "missing quest book accepted"; fi
echo "$err_miss" | jq -e '.ok == false and .error.code == "E_NOT_FOUND"' >/dev/null || fail "missing quest code: $err_miss"

printf '{"version":1,"repo":"pass-fx","lifecycle":"alpha","grade":{"gate":"make check"}}\n' > backpack.json
if err_leg=$(p list 2>&1); then fail "legacy grade key accepted by pass list"; fi
echo "$err_leg" | jq -e '.ok == false and .error.code == "E_INVALID_CONFIG" and (.error.facts.detail | contains("execution"))' >/dev/null || fail "legacy grade code: $err_leg"

# 8. Single and composable multi-domain posture and uses_tools appear in pass briefs when configured and are omitted when absent
printf '{"version":1,"repo":"pass-fx","lifecycle":"alpha","domain":"llm-tool","uses_tools":["dewey","margin"]}\n' > backpack.json
out_dom=$(p render quest --stage entry --intent "Add verb") || fail "llm-tool pass render failed: $out_dom"
dom_b0=$(echo "$out_dom" | jq -r '.passes[0].brief_path')
grep -qF "Domain: llm-tool — Dewey 4-class HTTP JSON stdout envelope" "$dom_b0" || fail "Domain posture missing from brief: $(cat "$dom_b0")"
grep -qF "Uses tools: dewey, margin" "$dom_b0" || fail "Uses tools missing from brief: $(cat "$dom_b0")"
printf '{"version":1,"repo":"pass-fx","lifecycle":"alpha","domains":["llm-tool","web-automation","rich-web-ui"]}\n' > backpack.json
out_multi=$(p render quest --stage entry --intent "Add discord provider") || fail "multi-domain pass render failed: $out_multi"
multi_b0=$(echo "$out_multi" | jq -r '.passes[0].brief_path')
grep -qF "Domain: llm-tool — Dewey 4-class HTTP JSON stdout envelope" "$multi_b0" || fail "multi-domain llm-tool posture missing: $(cat "$multi_b0")"
grep -qF "Domain: web-automation — API-first" "$multi_b0" || fail "multi-domain web-automation posture missing: $(cat "$multi_b0")"
grep -qF "Domain: rich-web-ui — Pure OCaml HTTP/JSON" "$multi_b0" || fail "multi-domain rich-web-ui posture missing: $(cat "$multi_b0")"
printf '{"version":1,"repo":"pass-fx","lifecycle":"alpha"}\n' > backpack.json
out_nodom=$(p render quest --stage entry --intent "Add verb") || fail "plain pass render failed: $out_nodom"
nodom_b0=$(echo "$out_nodom" | jq -r '.passes[0].brief_path')
if grep -qF "Domain:" "$nodom_b0"; then fail "Domain should be omitted when absent"; fi
if grep -qF "Uses tools:" "$nodom_b0"; then fail "Uses tools should be omitted when absent"; fi

echo "pass tests: ok"

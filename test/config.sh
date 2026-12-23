#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
sed 's/^max_cycles: .*/max_cycles: 1/' "$work/repo/plans/default.yaml" > "$work/repo/plans/default.yaml.tmp"; mv "$work/repo/plans/default.yaml.tmp" "$work/repo/plans/default.yaml"
cd "$work/repo"
git init -q -b master
git config user.email t@t.t; git config user.name t
echo base > a.txt; git add .; git commit -qm base

export BP3_HARNESS=muse-code BP3_MODEL=test-model
export BP3_DESKS_DIR="$work/desks"
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
q() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
c() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 config "$@"; }
db() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 db "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
store="$work/repo/.git/bp3"

# --- help: documented flags, exit 0, no state read ---
out=$(c -h) || fail "config -h exit"
echo "$out" | grep -q -- "--format" || fail "config help names --format: $out"
[ ! -e "$store" ] || fail "config -h created the store"

# --- strict argv: dup, unknown, =-form, stray, bad format value ---
if out=$(c --source --source 2>&1); then fail "dup --source accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "dup --source code: $out"
if out=$(c --bogus 2>&1); then fail "unknown flag accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "unknown flag code: $out"
if out=$(c --source=1 2>&1); then fail "unknown --flag=value accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "unknown --flag=value code: $out"
out=$(c --format=json) || fail "config --format=json rejected: $out"
echo "$out" | jq -e '.ok == true' >/dev/null || fail "config --format=json verdict: $out"
if out=$(c --format=json --format table 2>&1); then fail "dup --format accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "dup --format code: $out"
if out=$(c --format list 2>&1); then fail "config --format list accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "config --format list code: $out"
if out=$(c stray 2>&1); then fail "stray positional accepted"; fi
if out=$(c --format xml 2>&1); then fail "bad --format value accepted"; fi
[ ! -e "$store" ] || fail "usage errors created the store"

# --- outside a git repo: no store, typed refusal; help still works ---
mkdir -p "$work/nogit/bin"
cp "$root/bin/bp3" "$work/nogit/bin/"
if out=$(cd "$work/nogit" && BP3_Q_BIN="$work/repo/g-bin" "$work/nogit/bin/bp3" config 2>&1); then fail "config outside git accepted"; fi
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "outside-git code: $out"
(cd "$work/nogit" && BP3_Q_BIN="$work/repo/g-bin" "$work/nogit/bin/bp3" config -h >/dev/null) || fail "config -h outside git"

# --- strictly read-only view: defaults, never creates .git/bp3/ or backpack.json ---
out=$(c)
echo "$out" | jq -e '.ok == true and .mode == "host" and .thresholds.setup_slow_s == 180 and .thresholds.depth_cap == 3 and .desks == [] and .repo_config == null and (.warnings | length) == 1 and .warnings[0].code == "W_NO_REPO_CONFIG"' \
  >/dev/null || fail "empty view: $out"
echo "$out" | jq -e '.config_dir | endswith(".git/bp3")' >/dev/null || fail "config_dir: $out"
[ ! -e "$store" ] || fail "read-only bp3 config created .git/bp3"
[ ! -e "$work/repo/backpack.json" ] || fail "read-only bp3 config created backpack.json"
[ -z "$(git status --porcelain)" ] || fail "read-only bp3 config dirtied git status"
out=$(c --format table) || fail "config --format table exit"
echo "$out" | grep -q "thresholds" || fail "table view names thresholds: $out"

# --- read-only .git/ still succeeds (sandbox safety) ---
chmod 500 "$work/repo/.git"
out=$(c) || { chmod 700 "$work/repo/.git"; fail "read-only .git/ failed bp3 config"; }
chmod 700 "$work/repo/.git"
echo "$out" | jq -e '.ok == true' >/dev/null || fail "read-only .git/ verdict: $out"

# --- kv_config thresholds are honored via bp3 db config without dirtying git ---
db config set setup_slow_s 42 >/dev/null
out=$(c)
echo "$out" | jq -e '.thresholds.setup_slow_s == 42 and .thresholds.depth_cap == 3' >/dev/null \
  || fail "edited threshold not honored: $out"
[ -z "$(git status --porcelain)" ] || fail "threshold edit dirtied git status"

# --- desks appear in config view without touching repo .bp3/ ---
q c demo >/dev/null
d1_path=$(BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness desk prepare demo node-1 --run D1 | jq -r .path)
[ ! -e "$work/repo/.bp3" ] || fail "desk prepare created repo .bp3/"
out=$(c)
echo "$out" | jq -e --arg p "$d1_path" '.desks == [$p]' >/dev/null || fail "desks view: $out"

# --- all worktrees resolve the same config_dir and identical desks (even without pinned BP3_ROOT) ---
git worktree add -q "$work/wt2" -b wt2
mkdir -p "$work/wt2/bin"
cp "$root/bin/bp3" "$work/wt2/bin/"
main_cfg=$(c)
wt_cfg=$(cd "$work/wt2" && env -u BP3_ROOT "$work/repo/g-bin" config)
[ "$(echo "$main_cfg" | jq -r .config_dir)" = "$(echo "$wt_cfg" | jq -r .config_dir)" ] \
  || fail "worktree config_dir differs: $main_cfg vs $wt_cfg"
[ "$(echo "$main_cfg" | jq -c .desks)" = "$(echo "$wt_cfg" | jq -c .desks)" ] \
  || fail "worktree desks differs: $main_cfg vs $wt_cfg"

# --- valid backpack.json populates repo_config with planning.passes & execution.{gate,graders} ---
printf '{"version":1,"repo":"demo-repo","lifecycle":"alpha","lifecycle_note":"early alpha","execution":{"gate":"dune test"},"warden":{"grade_wall_s":600},"release":{"target":"master"}}\n' > "$work/repo/backpack.json"
out=$(c)
echo "$out" | jq -e '.ok == true and .repo_config.version == 1 and .repo_config.repo == "demo-repo" and .repo_config.lifecycle == "alpha" and .repo_config.lifecycle_note == "early alpha" and .repo_config.domains == [] and .repo_config.tool == null and .repo_config.uses_tools == [] and ([.repo_config.planning.passes.entry[].id] == ["codebase-spirit","external-sota","simplifier"]) and ([.repo_config.planning.passes.exit[].id] == ["red-chair","simplifier"]) and .repo_config.execution.gate == "dune test" and .repo_config.execution.graders.standard == {"correctness":"flash","craft":"flash"} and .repo_config.execution.graders["high-blast-radius"] == {"correctness":"flash","craft":"pro","red-chair":"pro"} and .repo_config.warden.grade_wall_s == 600 and .repo_config.release.target == "master" and .context.present == false and .concepts == null and (has("warnings") | not)' \
  >/dev/null || fail "valid backpack.json view: $out"
# domain/domains/tool/uses_tools surface in repo_config (byte-compatible when new fields unset)
printf '{"version":1,"repo":"demo-repo","lifecycle":"alpha","domains":["llm-tool","web-automation","rich-web-ui"],"tool":{"bin":"dw","skill":"SKILL.md"},"uses_tools":["dewey","margin"]}\n' > "$work/repo/backpack.json"
out_dom=$(c)
echo "$out_dom" | jq -e '.ok == true and .repo_config.domains == ["llm-tool","web-automation","rich-web-ui"] and .repo_config.tool == {"bin":"dw","skill":"SKILL.md"} and .repo_config.uses_tools == ["dewey","margin"] and (.repo_config | has("provides") | not) and (.repo_config | has("requires") | not) and (.repo_config | has("deployment") | not)' \
  >/dev/null || fail "domain/tool/uses_tools config view: $out_dom"
# extended tool/provides/requires/deployment surface in repo_config
printf '{"version":1,"repo":"demo-repo","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"dw","aliases":["d"],"build":["make","build"],"skills_dir":"skills","pi_extension":"extensions/dw"},"provides":["knowledge:vault"],"requires":["hci:canvas:excalidraw"],"deployment":{"targets":[{"name":"demo","kind":"local_service","trigger":"on_release","deploy_cmd":["make","deploy"],"requires_human_in_beta_prod":false}]}}\n' > "$work/repo/backpack.json"
out_ext=$(c)
echo "$out_ext" | jq -e '.ok == true and .repo_config.tool.aliases == ["d"] and .repo_config.tool.build == ["make","build"] and .repo_config.tool.skills_dir == "skills" and .repo_config.tool.pi_extension == "extensions/dw" and .repo_config.provides == ["knowledge:vault"] and .repo_config.requires == ["hci:canvas:excalidraw"] and .repo_config.deployment.targets[0].name == "demo"' \
  >/dev/null || fail "extended registry config view: $out_ext"
printf '{"version":1,"repo":"demo-repo","lifecycle":"alpha","lifecycle_note":"early alpha","execution":{"gate":"dune test"},"warden":{"grade_wall_s":600},"release":{"target":"master"}}\n' > "$work/repo/backpack.json"
# chapters.1: root context.json populates .context summary (terms, rules, grading_rules, claims, stale_claims)
cat > "$work/repo/context.json" <<'JSON'
{
  "version": 1,
  "repo": "demo-repo",
  "summary": "Demo repo book",
  "chapters": {
    "terms": {"terms": [{"name": "quest", "definition": "DAG"}, {"name": "chapter", "definition": "Section"}]},
    "rules": {
      "languages": [{"name": "ocaml", "ext": [".ml"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
      "data": {"ext": [".json"], "files": []},
      "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
      "rules": [{"id": "r1", "severity": "critical", "scope": "stack", "enforcement": "owner_signoff", "text": "Sign off"}],
      "signoffs": [{"date": "2026-12-02", "who": "owner", "owner_words": "ok", "signed": "stack"}]
    },
    "grading": {
      "title": "Grade",
      "gate": {"command": "./scripts/receipt", "notes": "run"},
      "severity_policy": {"needs_fix_on": ["critical", "major"], "ship_with_followups_on": ["minor"]},
      "rules": [{"id": "g1", "severity": "major", "scope": "grade", "enforcement": "grader", "text": "Check"}]
    },
    "claims": {
      "refresh_days": 90,
      "dossier": "docs/dossiers/d.md",
      "claims": [
        {"id": "c-old", "topic": "storage", "claim": "Old", "sources": [{"label": "R", "url": "https://x"}], "checked": "2020-01-01"}
      ],
      "lessons": []
    },
    "craft": {
      "rules": [
        {"id": "craft.railway", "scope": "errors", "when": "IO", "prefer": "Result let*", "avoid": "raise", "severity": "major", "enforcement": "grader"}
      ]
    }
  }
}
JSON
out_ctx=$(c)
echo "$out_ctx" | jq -e '.ok == true and .context.present == true and .context.repo == "demo-repo" and .context.terms == 2 and .context.rules == 1 and .context.grading_rules == 1 and .context.craft_rules == 1 and .context.craft_rule_ids == ["craft.railway"] and .context.claims == 1 and .context.stale_claims == ["c-old"] and .concepts.repo == "demo-repo" and (.concepts.terms | length) == 2' \
  >/dev/null || fail "valid context.json config view: $out_ctx"
# Forbidden lifecycle or repo mismatch in context.json fails E_INVALID_CONCEPTS
jq '. + {"lifecycle":"alpha"}' "$work/repo/context.json" > "$work/repo/context.json.tmp" && mv "$work/repo/context.json.tmp" "$work/repo/context.json"
if out_badc=$(c 2>&1); then fail "context.json with forbidden lifecycle accepted"; fi
echo "$out_badc" | jq -e '.ok == false and .error.code == "E_INVALID_CONCEPTS"' >/dev/null || fail "forbidden lifecycle context code: $out_badc"
jq 'del(.lifecycle) | .repo = "other-repo"' "$work/repo/context.json" > "$work/repo/context.json.tmp" && mv "$work/repo/context.json.tmp" "$work/repo/context.json"
if out_badc=$(c 2>&1); then fail "context.json with repo mismatch accepted"; fi
echo "$out_badc" | jq -e '.ok == false and .error.code == "E_INVALID_CONCEPTS"' >/dev/null || fail "repo mismatch context code: $out_badc"
rm -f "$work/repo/context.json"
# single-cli cli.1: direct binary from a subdirectory without BP3_ROOT resolves git toplevel for config & icebox
mkdir -p "$work/repo/sub/nested" "$work/repo/docs/icebox"
printf '{"version":1,"slug":"2026-11-27-sub","title":"Subdir icebox","status":"frozen","date":"2026-11-27","promoted":null}\n' > "$work/repo/docs/icebox/2026-11-27-sub.json"
sub_cfg=$(cd "$work/repo/sub/nested" && env -u BP3_ROOT "$work/repo/g-bin" config)
echo "$sub_cfg" | jq -e '.ok == true and .repo_config.repo == "demo-repo" and .repo_config.lifecycle == "alpha" and (has("warnings") | not)' \
  >/dev/null || fail "subdir config without BP3_ROOT: $sub_cfg"
sub_ice=$(cd "$work/repo/sub/nested" && env -u BP3_ROOT "$work/repo/g-bin" q icebox r)
echo "$sub_ice" | jq -e '.ok == true and ([.entries[].slug] | index("2026-11-27-sub") != null)' \
  >/dev/null || fail "subdir icebox without BP3_ROOT: $sub_ice"
rm -rf "$work/repo/sub" "$work/repo/docs/icebox"
printf '{"version":1,"repo":"demo-repo"}\n' > "$work/repo/backpack.json"
if out=$(c 2>&1); then fail "backpack.json missing lifecycle accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_INVALID_CONFIG"' >/dev/null || fail "missing lifecycle code: $out"
printf '{"version":99,"repo":"demo-repo","lifecycle":"alpha"}\n' > "$work/repo/backpack.json"
if out=$(c 2>&1); then fail "invalid backpack.json accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_INVALID_CONFIG"' >/dev/null || fail "invalid backpack.json code: $out"
# Legacy root key 'grade' fails E_INVALID_CONFIG with crisp migration hint naming 'execution'
printf '{"version":1,"repo":"demo-repo","lifecycle":"alpha","grade":{"gate":"make check-full"}}\n' > "$work/repo/backpack.json"
if out=$(c 2>&1); then fail "legacy grade key accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_INVALID_CONFIG" and (.error.facts.detail | contains("execution"))' >/dev/null || fail "legacy grade hint: $out"
rm -f "$work/repo/backpack.json"

# --- reserved config slug still refused ---
if out=$(q c config 2>&1); then fail "quest named config accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "reserved config slug code: $out"

# --- cli-output-standard doors.2: db / repo / ticket --format=val, dup refusal, and --format list ---
rp() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 repo "$@"; }
tk() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 ticket "$@"; }
out_dbi=$(db info --format=json) || fail "db info --format=json failed: $out_dbi"
echo "$out_dbi" | jq -e '.ok == true' >/dev/null || fail "db info --format=json verdict: $out_dbi"
out_dbck=$(db check --format=table) || fail "db check --format=table failed: $out_dbck"
echo "$out_dbck" | grep -q "integrity" || fail "db check --format=table output: $out_dbck"
out_dbset=$(db config set depth_cap 4 --format=json) || fail "db config set --format=json failed: $out_dbset"
echo "$out_dbset" | jq -e '.ok == true and .value == "4"' >/dev/null || fail "db config set verdict: $out_dbset"
for bad_db in \
  "info --format=json --format table" \
  "info --format list" \
  "check --format=list" \
  "config --format=json --format=table" \
  "config set depth_cap 5 --format list"; do
  rc=0
  # shellcheck disable=SC2086
  out_b=$(db $bad_db 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "db $bad_db expected exit 2, got $rc: $out_b"
  echo "$out_b" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "db $bad_db expected E_USAGE: $out_b"
done
# repo list --format=list & --format=json & dup refusal
mkdir -p "$work/extra-repo" && git -C "$work/extra-repo" init -q -b master
rp add "$work/extra-repo" --name cfg-repo >/dev/null || fail "repo add failed"
out_rpl=$(rp list --format=list) || fail "repo list --format=list failed: $out_rpl"
echo "$out_rpl" | grep -qx "cfg-repo" || fail "repo list --format=list missing cfg-repo: $out_rpl"
out_rpj=$(rp list --format=json) || fail "repo list --format=json failed: $out_rpj"
echo "$out_rpj" | jq -e '.ok == true and any(.repos[]; .name == "cfg-repo")' >/dev/null || fail "repo list --format=json verdict: $out_rpj"
rc=0; out_rpd=$(rp list --format=json --format list 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "repo list dup --format expected exit 2, got $rc: $out_rpd"
echo "$out_rpd" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "repo list dup --format code: $out_rpd"
# ticket list --format=list (empty + populated), ticket read --format=table, & non-collection list refusal
out_tkl_empty=$(tk list --to cfg-repo --format=list) || fail "empty ticket list --format=list failed: $out_tkl_empty"
[ -z "$out_tkl_empty" ] || fail "empty ticket list --format=list expected empty, got: $out_tkl_empty"
tid=$(tk add --to cfg-repo --from cfg-repo --title "format list check" | jq -r .ticket.id)
out_tkl=$(tk list --to cfg-repo --format=list) || fail "ticket list --format=list failed: $out_tkl"
[ "$out_tkl" = "$tid" ] || fail "ticket list --format=list expected $tid, got: $out_tkl"
out_tkr=$(tk read "$tid" --format=table) || fail "ticket read --format=table failed: $out_tkr"
echo "$out_tkr" | grep -q "format list check" || fail "ticket read --format=table output: $out_tkr"
for bad_tk in \
  "list --format=json --format table" \
  "read $tid --format=list" \
  "read $tid --format json --format=table"; do
  rc=0
  # shellcheck disable=SC2086
  out_bt=$(tk $bad_tk 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "ticket $bad_tk expected exit 2, got $rc: $out_bt"
  echo "$out_bt" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "ticket $bad_tk expected E_USAGE: $out_bt"
done

echo "config tests: ok"

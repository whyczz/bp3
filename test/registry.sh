#!/usr/bin/env bash
# shellcheck disable=SC2016 # Literal jq expressions using $b.
# Fixture E2E tests for `bp3 registry list|find|status|up|rollback|history`.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-registry-tests.XXXXXX")
work=$(cd "$work" && pwd -P)
trap 'rm -rf -- "$work"' EXIT

export BP3_Q_BIN="$repo/_build/default/src/quest/main.exe"
[ -x "$BP3_Q_BIN" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 1; }
export BP3_DB="$work/bp3.sqlite"
export BP3_GLOBAL_HOME="$work/home"
export BP3_TOOL_BIN_DIR="$work/bin"
export BP3_TOOL_PI_EXT_DIR="$work/pi-ext"
export BP3_DESKS_DIR="$work/desks"
export BP3_HARNESS="pi" BP3_MODEL="test-model"

mkdir -p "$BP3_GLOBAL_HOME" "$BP3_TOOL_BIN_DIR" "$BP3_TOOL_PI_EXT_DIR" "$work/nogit"

checks=0
assert() { "$@" || { printf 'FAIL: %s\n' "$*" >&2; exit 1; }; checks=$((checks + 1)); }
run_rc() {
  local want="$1"; shift
  local rc=0
  "$@" >"$work/out" 2>"$work/err" || rc=$?
  [ "$rc" -eq "$want" ] || {
    printf 'FAIL: expected rc %s, got %s for: %s\nout=%s\nerr=%s\n' \
      "$want" "$rc" "$*" "$(cat "$work/out")" "$(cat "$work/err")" >&2
    exit 1
  }
  checks=$((checks + 1))
}

bp3() { "$repo/bin/bp3" "$@"; }

# ---------- 1. Help & read-only outside git never creates absent BP3_DB ----------
out=$(cd "$work/nogit" && bp3 registry -h)
assert grep -q 'bp3 registry list' <<< "$out"
assert grep -q 'bp3 registry rollback' <<< "$out"

out_list=$(cd "$work/nogit" && bp3 registry list)
assert jq -e '.ok == true and .entries == []' <<< "$out_list" >/dev/null
out_find=$(cd "$work/nogit" && bp3 registry find --provides 'hci:*')
assert jq -e '.ok == true and .count == 0 and .ambiguous == false and .matches == []' <<< "$out_find" >/dev/null
out_st=$(cd "$work/nogit" && bp3 registry status)
assert jq -e '.ok == true and .probed == false and .entries == []' <<< "$out_st" >/dev/null
out_hist=$(cd "$work/nogit" && bp3 registry history)
assert jq -e '.ok == true and .deployments == []' <<< "$out_hist" >/dev/null
assert test ! -e "$BP3_DB"

# ---------- 2. Strict argv / E_USAGE checks (exit 2) ----------
run_rc 2 bp3 registry bogus
assert jq -e '.ok == false and .error.code == "E_USAGE"' "$work/out" >/dev/null
run_rc 2 bp3 registry find
assert jq -e '.ok == false and .error.code == "E_USAGE"' "$work/out" >/dev/null
run_rc 2 bp3 registry up
assert jq -e '.ok == false and .error.code == "E_USAGE"' "$work/out" >/dev/null
run_rc 2 bp3 registry up --all margin
assert jq -e '.ok == false and .error.code == "E_USAGE"' "$work/out" >/dev/null
run_rc 2 bp3 registry up --all --type service
assert jq -e '.ok == false and .error.code == "E_USAGE"' "$work/out" >/dev/null
run_rc 2 bp3 registry rollback predictor
assert jq -e '.ok == false and .error.code == "E_USAGE"' "$work/out" >/dev/null
run_rc 2 bp3 registry history --last 0
assert jq -e '.ok == false and .error.code == "E_USAGE"' "$work/out" >/dev/null
assert test ! -e "$BP3_DB"

# ---------- 3. Build fixture repos (2A tools + 2B service) ----------
mk_ctx() {
  local dir="$1" rname="$2" summary="$3"
  cat > "$dir/context.json" <<EOF
{
  "version": 1,
  "repo": "$rname",
  "summary": "$summary",
  "chapters": {
    "terms": { "terms": [{ "name": "item", "definition": "An item" }] },
    "rules": {
      "languages": [{ "name": "bash", "ext": [".sh"], "files": [], "shebang": ["sh"], "runs_in": [], "libs": [] }],
      "data": { "ext": [".json"], "files": [] },
      "surfaces": { "bp3_cli": [], "skills": "md", "driven_harnesses": [], "forbidden_without_signoff": [] },
      "rules": [{ "id": "r1", "severity": "major", "scope": "stack", "enforcement": "owner_signoff", "text": "ok" }],
      "signoffs": [{ "date": "2026-12-12", "who": "owner", "owner_words": "ok", "signed": "ok" }]
    }
  }
}
EOF
}

mk_tool_stub() {
  local dest="$1" bname="$2"
  mkdir -p "$(dirname "$dest")"
  cat > "$dest" <<EOF
#!/bin/sh
v="0.1.0"
dir="\$(cd "\$(dirname "\$0")/.." && pwd)"
if [ -f "\$dir/VERSION" ]; then
  v=\$(tr -d ' \t\r\n' < "\$dir/VERSION")
fi
case "\$1" in
  health)
    printf '{"ok":true,"status":200,"data":{"status":"ok","version":"%s","binary":"%s"}}\n' "\$v" "$bname"
    exit 0 ;;
  schema)
    printf '{"ok":true,"status":200,"data":{"version":"%s","verbs":["health","schema"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0,"caller":2}}}\n' "\$v"
    exit 0 ;;
  *)
    printf '{"ok":false,"status":400,"error":{"code":"E_USAGE","facts":{},"guidance":"bad"}}\n'
    exit 2 ;;
esac
EOF
  chmod +x "$dest"
}

init_git() {
  local dir="$1"
  git -C "$dir" init -q -b master
  git -C "$dir" config user.email t@t.t
  git -C "$dir" config user.name t
  git -C "$dir" add .
  git -C "$dir" commit -qm init
}

# 3a. margin (2A tool with --build, aliases, skills_dir, pi_extension, provides)
margin_dir="$work/repos/margin"
mkdir -p "$margin_dir/skills/canvas" "$margin_dir/skills/doc" "$margin_dir/ext"
cat > "$margin_dir/build.sh" <<'EOF'
#!/bin/sh
set -e
mkdir -p bin
cat > bin/margin <<'BIN'
#!/bin/sh
case "$1" in
  health) printf '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"margin"}}\n'; exit 0 ;;
  schema) printf '{"ok":true,"status":200,"data":{"version":"0.1.0","verbs":["health","schema"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0,"caller":2}}}\n'; exit 0 ;;
  *) printf '{"ok":false,"status":400,"error":{"code":"E_USAGE","facts":{},"guidance":"bad"}}\n'; exit 2 ;;
esac
BIN
chmod +x bin/margin
EOF
chmod +x "$margin_dir/build.sh"
printf -- '---\nname: canvas\ndescription: "Excalidraw canvas"\n---\n# Canvas\n' > "$margin_dir/skills/canvas/SKILL.md"
printf '# Markdown doc skill\n' > "$margin_dir/skills/doc/SKILL.md"
printf 'export default {};\n' > "$margin_dir/ext/index.ts"
mk_ctx "$margin_dir" margin "HCI tool for Excalidraw and Markdown"
cat > "$margin_dir/backpack.json" <<'JSON'
{
  "version": 1,
  "repo": "margin",
  "lifecycle": "alpha",
  "domain": "llm-tool",
  "tool": {
    "bin": "margin",
    "aliases": ["mg"],
    "build": ["./build.sh"],
    "skills_dir": "skills",
    "pi_extension": "ext"
  },
  "provides": ["hci:canvas:excalidraw", "hci:doc:markdown"]
}
JSON
init_git "$margin_dir"

# 3b. book-eater (2A tool requiring hci:canvas:excalidraw, single skill)
be_dir="$work/repos/book-eater"
mkdir -p "$be_dir"
mk_tool_stub "$be_dir/bin/be" be
printf -- '---\nname: book-eater\ndescription: "Book tutor"\n---\n# Book Eater\n' > "$be_dir/SKILL.md"
mk_ctx "$be_dir" book-eater "Reading tutor CLI"
cat > "$be_dir/backpack.json" <<'JSON'
{
  "version": 1,
  "repo": "book-eater",
  "lifecycle": "alpha",
  "domain": "llm-tool",
  "tool": { "bin": "be", "skill": "SKILL.md" },
  "provides": ["study:tutor"],
  "requires": ["hci:canvas:excalidraw"]
}
JSON
init_git "$be_dir"

# 3c. predictor (2B beta service with demo -> prod promotion, ref_env TO, verify_cmd, rollback_cmd)
pred_dir="$work/repos/predictor"
svc_log="$work/svc.log"
mkdir -p "$pred_dir"
cat > "$pred_dir/deploy.sh" <<EOF
#!/bin/sh
printf 'ACT=%s REPO=%s TGT=%s REF=%s TO=%s SHA=%s\n' "\$1" "\$BP3_DEPLOY_REPO" "\$BP3_DEPLOY_TARGET" "\${BP3_DEPLOY_REF:-<unset>}" "\${TO:-<unset>}" "\${BP3_DEPLOY_COMMIT:-<unset>}" >> "$svc_log"
exit 0
EOF
chmod +x "$pred_dir/deploy.sh"
cat > "$pred_dir/verify.sh" <<'EOF'
#!/bin/sh
echo "service healthy"
exit 0
EOF
chmod +x "$pred_dir/verify.sh"
cat > "$pred_dir/backpack.json" <<'JSON'
{
  "version": 1,
  "repo": "predictor",
  "lifecycle": "beta",
  "deployment": {
    "targets": [
      {
        "name": "demo",
        "kind": "local_service",
        "trigger": "on_release",
        "deploy_cmd": ["./deploy.sh", "demo"],
        "verify_cmd": ["./verify.sh"],
        "ref_env": "TO",
        "requires_human_in_beta_prod": false
      },
      {
        "name": "prod",
        "kind": "remote_service",
        "trigger": "manual",
        "promote_from": "demo",
        "deploy_cmd": ["./deploy.sh", "prod"],
        "verify_cmd": ["./verify.sh"],
        "rollback_cmd": ["./deploy.sh", "rollback"],
        "ref_env": "TO",
        "requires_human_in_beta_prod": true
      }
    ]
  }
}
JSON
init_git "$pred_dir"
git -C "$pred_dir" tag v0.1.0

bp3 repo add "$margin_dir" --name margin >/dev/null
bp3 repo add "$be_dir" --name book-eater >/dev/null
bp3 repo add "$pred_dir" --name predictor >/dev/null

# ---------- 4. list & find ----------
list_all=$(bp3 registry list)
assert jq -e '.ok == true and (.entries | length == 3)' <<< "$list_all" >/dev/null
list_tools=$(bp3 registry list --type tool)
assert jq -e '.ok == true and ([.entries[].name] == ["book-eater","margin"])' <<< "$list_tools" >/dev/null
list_svc=$(bp3 registry list --type service --format table)
assert grep -q 'predictor' <<< "$list_svc"

find_exact=$(bp3 registry find --provides hci:canvas:excalidraw)
assert jq -e '.ok == true and .count == 1 and .ambiguous == false and .matches[0].name == "margin" and .matches[0].match_kind == "exact" and .matches[0].wired == false and .matches[0].remediation_cmd == "bp3 registry up margin" and .matches[0].teach_cmd == "bp3 tool teach margin"' <<< "$find_exact" >/dev/null
find_prefix=$(bp3 registry find --provides 'hci:*')
assert jq -e '.ok == true and .count == 1 and .matches[0].match_kind == "prefix"' <<< "$find_prefix" >/dev/null
find_kw=$(bp3 registry find Excalidraw --format table)
assert grep -q 'margin' <<< "$find_kw"

# ---------- 5. 2A tool drift, foreign symlink conflict vs --force, --build, skills_dir, probe ----------
# Pre-plant stale live foreign symlink at $BP3_TOOL_BIN_DIR/be (like an old uv shim)
foreign_bin="$work/foreign-be"
printf '#!/bin/sh\necho foreign\n' > "$foreign_bin"
chmod +x "$foreign_bin"
ln -s "$foreign_bin" "$BP3_TOOL_BIN_DIR/be"

run_rc 1 bp3 registry status --type tool
assert jq -e '.ok == false and (.entries | length == 2)' "$work/out" >/dev/null

# Without --force: foreign live symlink refused with E_PROTECTED_FILE (exit 1)
run_rc 1 bp3 registry up book-eater
assert jq -e '.ok == false and .error.code == "E_PROTECTED_FILE"' "$work/out" >/dev/null

# Missing binary on margin before --build -> E_NOT_FOUND (exit 2)
run_rc 2 bp3 registry up margin
assert jq -e '.ok == false and .error.code == "E_NOT_FOUND"' "$work/out" >/dev/null

# Bring all 2A tools up in one shot with --build --force
up_tools=$(bp3 registry up --all --type tool --build --force)
assert jq -e '.ok == true and .dry_run == false and (.results | length == 2) and (.results | all(.ok == true and .status == "ok"))' <<< "$up_tools" >/dev/null
assert test "$(readlink "$BP3_TOOL_BIN_DIR/margin")" = "$margin_dir/bin/margin"
assert test "$(readlink "$BP3_TOOL_BIN_DIR/mg")" = "$margin_dir/bin/margin"
assert test "$(readlink "$BP3_TOOL_BIN_DIR/be")" = "$be_dir/bin/be"
assert test "$(readlink "$BP3_TOOL_PI_EXT_DIR/margin")" = "$margin_dir/ext"
assert test -f "$BP3_GLOBAL_HOME/.pi/agent/skills/canvas/SKILL.md"
assert test -f "$BP3_GLOBAL_HOME/.pi/agent/skills/doc/SKILL.md"

# Wired find & status --probe pass (including book-eater requires[] satisfaction)
find_wired=$(bp3 registry find --provides hci:canvas:excalidraw)
assert jq -e --arg b "$BP3_TOOL_BIN_DIR/margin" '.matches[0].wired == true and .matches[0].bin_resolved == $b and (.matches[0] | has("remediation_cmd") | not)' <<< "$find_wired" >/dev/null

st_tools=$(bp3 registry status --type tool --probe)
assert jq -e '.ok == true and .probed == true and (.entries | all(.ok == true and .tool_health.state == "ok")) and (.entries[] | select(.name == "book-eater") | .requires[0].ok == true and .requires[0].providers == ["margin"])' <<< "$st_tools" >/dev/null

# Cross-repo skill name collision refused with E_PROTECTED_FILE
col_dir="$work/repos/collider"
mkdir -p "$col_dir/skills/canvas"
mk_tool_stub "$col_dir/bin/collider" collider
printf '# Colliding canvas\n' > "$col_dir/skills/canvas/SKILL.md"
mk_ctx "$col_dir" collider "Colliding tool"
cat > "$col_dir/backpack.json" <<'JSON'
{"version":1,"repo":"collider","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"collider","skills_dir":"skills"}}
JSON
init_git "$col_dir"
bp3 repo add "$col_dir" --name collider >/dev/null
run_rc 1 bp3 registry up collider
assert jq -e '.ok == false and .error.code == "E_PROTECTED_FILE"' "$work/out" >/dev/null

# ---------- 6. 2B service deploy, promote_from, lifecycle gate, probe, rollback, history ----------
# Multi-target repo without --target -> E_USAGE (exit 2)
run_rc 2 bp3 registry up predictor
assert jq -e '.ok == false and .error.code == "E_USAGE"' "$work/out" >/dev/null

# prod without BP3_DECIDER=human -> E_HUMAN_REQUIRED (exit 1)
run_rc 1 bp3 registry up predictor --target prod
assert jq -e '.ok == false and .error.code == "E_HUMAN_REQUIRED"' "$work/out" >/dev/null

# prod with human before demo -> E_PROMOTE_UNMET (exit 1)
run_rc 1 env BP3_DECIDER=human "$repo/bin/bp3" registry up predictor --target prod
assert jq -e '.ok == false and .error.code == "E_PROMOTE_UNMET"' "$work/out" >/dev/null

# dry-run demo runs zero subprocesses
dry_out=$(bp3 registry up predictor --target demo --dry-run)
assert jq -e '.ok == true and .dry_run == true and .results[0].status == "dry_run"' <<< "$dry_out" >/dev/null
assert test ! -e "$svc_log"

# deploy demo -> ok, then promote prod -> ok
demo_out=$(bp3 registry up predictor --target demo)
assert jq -e '.ok == true and .results[0].status == "ok" and .results[0].deployment_id > 0' <<< "$demo_out" >/dev/null
prod_out=$(BP3_DECIDER=human bp3 registry up predictor --target prod)
assert jq -e '.ok == true and .results[0].status == "ok" and .results[0].deployment_id > 0' <<< "$prod_out" >/dev/null

# status --probe passes for predictor
st_svc=$(bp3 registry status predictor --probe)
assert jq -e '.ok == true and .probed == true and (.entries[0].service_targets | all(.state == "ok" and .health.state == "ok"))' <<< "$st_svc" >/dev/null

# rollback --to v0.1.0 exports BP3_DEPLOY_REF & TO; omitted --to leaves both unset
rb1=$(BP3_DECIDER=human bp3 registry rollback predictor --target prod --to v0.1.0)
assert jq -e '.ok == true and .status == "rolled_back" and .ref == "v0.1.0"' <<< "$rb1" >/dev/null
rb2=$(BP3_DECIDER=human BP3_DEPLOY_REF=leaked TO=leaked bp3 registry rollback predictor --target prod)
assert jq -e '.ok == true and .status == "rolled_back" and (has("ref") | not)' <<< "$rb2" >/dev/null

assert grep -q 'ACT=rollback REPO=predictor TGT=prod REF=v0.1.0 TO=v0.1.0' "$svc_log"
assert grep -q 'ACT=rollback REPO=predictor TGT=prod REF=<unset> TO=<unset>' "$svc_log"

# history (json + table)
hist_json=$(bp3 registry history predictor --last 5)
assert jq -e '.ok == true and (.deployments | length == 4) and .deployments[0].status == "rolled_back"' <<< "$hist_json" >/dev/null
hist_tbl=$(bp3 registry history predictor --last 5 --format table)
assert grep -q '^ID' <<< "$hist_tbl"
assert grep -q 'predictor' <<< "$hist_tbl"

# ---------- 7. Unified bp3 release --no-deploy post-tag rollout (commit + map + failure retry) ----------
# Combining --no-deploy and --no-install -> E_USAGE (exit 2)
run_rc 2 env BP3_DECIDER=human BP3_ROOT="$pred_dir" "$repo/bin/bp3" release --commit HEAD --bump patch --no-gh --no-deploy --no-install
assert jq -e '.ok == false and .error.code == "E_USAGE"' "$work/out" >/dev/null

# --dry-run skips deploy and creates no tag/row
before_cnt=$(bp3 registry history predictor --last 50 | jq '.deployments | length')
rel_dry=$(cd "$pred_dir" && BP3_ROOT="$pred_dir" bp3 release --commit HEAD --bump patch --no-gh --dry-run)
assert jq -e '.ok == true and .dry_run == true and .deploy_status == "skipped" and .deployments == []' <<< "$rel_dry" >/dev/null
after_dry=$(bp3 registry history predictor --last 50 | jq '.deployments | length')
assert test "$before_cnt" -eq "$after_dry"

# --no-deploy cuts tag without deploying
rel_skip=$(cd "$pred_dir" && BP3_DECIDER=human BP3_ROOT="$pred_dir" bp3 release --commit HEAD --bump patch --no-gh --no-deploy)
assert jq -e '.ok == true and .tag == "v0.1.1" and .deploy_status == "skipped" and .deployments == []' <<< "$rel_skip" >/dev/null
after_skip=$(bp3 registry history predictor --last 50 | jq '.deployments | length')
assert test "$before_cnt" -eq "$after_skip"

# Normal service release auto-runs ONLY on_release targets (demo, not manual prod) and logs deployment
rel_svc=$(cd "$pred_dir" && BP3_DECIDER=human BP3_ROOT="$pred_dir" bp3 release --commit HEAD --bump patch --no-gh)
assert jq -e '.ok == true and .tag == "v0.1.2" and .deploy_status == "ok" and (.deployments | length == 1) and .deployments[0].target == "demo" and .deployments[0].status == "ok"' <<< "$rel_svc" >/dev/null
hist_rel=$(bp3 registry history predictor --last 1)
assert jq -e '.deployments[0].triggered_by == "bp3_release" and .deployments[0].ref_tag == "v0.1.2" and .deployments[0].target == "demo"' <<< "$hist_rel" >/dev/null

# Tool repo release auto-runs local_tool refresh (VERSION synced by bp3 release -> health/schema match v0.0.1)
printf '0.0.0\n' > "$be_dir/VERSION"
git -C "$be_dir" add VERSION && git -C "$be_dir" commit -qm "add VERSION"
rel_tool=$(cd "$be_dir" && BP3_DECIDER=human BP3_ROOT="$be_dir" bp3 release --commit HEAD --bump patch --no-gh)
assert jq -e '.ok == true and .tag == "v0.0.1" and .deploy_status == "ok" and (.deployments | length == 1) and .deployments[0].target == "local_tool" and .deployments[0].status == "ok"' <<< "$rel_tool" >/dev/null

# Ticket #151 stale-binary regression: v0.2.0 release with stale v0.1.0 binary (built:false) MUST fail closed
# BEFORE mutating symlinks or installing v0.1.0 skills; rebuilding via tool.build installs fresh v0.2.0 skills.
cap_dir="$work/repos/cap-fx"
mkdir -p "$cap_dir/bin"
cat > "$cap_dir/bin/cap-fx" <<'EOF'
#!/bin/sh
case "$1" in
  health) printf '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"cap-fx"}}\n'; exit 0 ;;
  schema) printf '{"ok":true,"status":200,"data":{"version":"0.1.0","verbs":["health","schema","v1-only"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0,"caller":2}}}\n'; exit 0 ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$cap_dir/bin/cap-fx"
printf '0.1.0\n' > "$cap_dir/VERSION"
mk_ctx "$cap_dir" "cap-fx" "Capture tool fixture."
cat > "$cap_dir/backpack.json" <<'JSON'
{
  "version": 1,
  "repo": "cap-fx",
  "lifecycle": "alpha",
  "domain": "llm-tool",
  "tool": { "bin": "cap-fx" }
}
JSON
init_git "$cap_dir"
git -C "$cap_dir" tag -a v0.1.0 -m "v0.1.0"
bp3 repo add "$cap_dir" --name cap-fx >/dev/null

# Release v0.2.0 with stale v0.1.0 binary and no tool.build -> E_DEPLOY_FAILED, zero stale symlink/skill written
run_rc 1 env BP3_DECIDER=human BP3_ROOT="$cap_dir" "$repo/bin/bp3" release --commit HEAD --bump minor --no-gh
assert jq -e '.ok == false and .error.code == "E_DEPLOY_FAILED" and .local_tagged == true and .tag == "v0.2.0" and .deploy_status == "failed" and .deployments[0].built == false and (.retry_commands | index("bp3 registry up cap-fx --target local_tool --ref v0.2.0") != null)' "$work/out" >/dev/null
assert test ! -e "$BP3_TOOL_BIN_DIR/cap-fx"
assert test ! -e "$BP3_GLOBAL_HOME/.pi/agent/skills/cap-fx/SKILL.md"

# Add tool.build that compiles fresh VERSION into bin/cap-fx -> next release v0.2.1 builds first, checks 4/4, writes v0.2.1 skills
cat > "$cap_dir/build.sh" <<'EOF'
#!/bin/sh
set -e
ver=$(tr -d ' \t\r\n' < VERSION)
cat > bin/cap-fx <<BIN
#!/bin/sh
case "\$1" in
  health) printf '{"ok":true,"status":200,"data":{"status":"ok","version":"$ver","binary":"cap-fx"}}\n'; exit 0 ;;
  schema) printf '{"ok":true,"status":200,"data":{"version":"$ver","verbs":["health","schema","v2-fresh"],"error_codes":["E_USAGE","E_FRESH"],"exit_codes":{"ok":0,"caller":2}}}\n'; exit 0 ;;
  *) exit 2 ;;
esac
BIN
chmod +x bin/cap-fx
EOF
chmod +x "$cap_dir/build.sh"
cat > "$cap_dir/backpack.json" <<'JSON'
{
  "version": 1,
  "repo": "cap-fx",
  "lifecycle": "alpha",
  "domain": "llm-tool",
  "tool": { "bin": "cap-fx", "build": ["./build.sh"] }
}
JSON
git -C "$cap_dir" add build.sh backpack.json && git -C "$cap_dir" commit -qm "add tool.build"
rel_cap_fresh=$(cd "$cap_dir" && BP3_DECIDER=human BP3_ROOT="$cap_dir" bp3 release --commit HEAD --bump patch --no-gh)
assert jq -e '.ok == true and .tag == "v0.2.1" and .deploy_status == "ok" and .deployments[0].built == true and .deployments[0].status == "ok"' <<< "$rel_cap_fresh" >/dev/null
assert test -L "$BP3_TOOL_BIN_DIR/cap-fx"
assert grep -qF "v0.2.1" "$BP3_GLOBAL_HOME/.pi/agent/skills/cap-fx/SKILL.md"
assert grep -qF "v2-fresh" "$BP3_GLOBAL_HOME/.pi/agent/skills/cap-fx/SKILL.md"

# Failed post-tag deploy preserves git tag, exits 1 with E_DEPLOY_FAILED + local_tagged:true + retry_commands[]
cat > "$pred_dir/deploy.sh" <<'EOF'
#!/bin/sh
echo "simulated deploy failure"
exit 42
EOF
chmod +x "$pred_dir/deploy.sh"
git -C "$pred_dir" add deploy.sh
git -C "$pred_dir" commit -qm "break deploy"
run_rc 1 env BP3_DECIDER=human BP3_ROOT="$pred_dir" "$repo/bin/bp3" release --commit HEAD --bump patch --no-gh
assert jq -e '.ok == false and .error.code == "E_DEPLOY_FAILED" and .local_tagged == true and .tag == "v0.1.3" and .deploy_status == "failed" and (.retry_commands | index("bp3 registry up predictor --target demo --ref v0.1.3") != null)' "$work/out" >/dev/null
assert test "$(git -C "$pred_dir" tag -l v0.1.3)" = "v0.1.3"

# Map release cleans up map desk BEFORE post-tag deploy and runs on_release target
map_repo="$work/repos/map-svc"
mkdir -p "$map_repo/plans" "$map_repo/docs/maps/demo-map" "$map_repo/docs/quests/2026-12-12-mq1"
cp "$repo"/plans/*.yaml "$map_repo/plans/"
cat > "$map_repo/deploy.sh" <<'EOF'
#!/bin/sh
echo "map deploy ok"
exit 0
EOF
chmod +x "$map_repo/deploy.sh"
cat > "$map_repo/backpack.json" <<'JSON'
{
  "version": 1,
  "repo": "map-svc",
  "lifecycle": "alpha",
  "deployment": {
    "targets": [
      {
        "name": "demo",
        "kind": "local_service",
        "trigger": "on_release",
        "deploy_cmd": ["./deploy.sh"],
        "requires_human_in_beta_prod": false
      }
    ]
  }
}
JSON
cat > "$map_repo/docs/quests/2026-12-12-mq1/quest.json" <<'JSON'
{
  "version": 1,
  "quest": "2026-12-12-mq1",
  "status": "proposed",
  "date": "2026-12-12",
  "title": "Map quest 1",
  "tldr": "Direct node",
  "bump": "patch",
  "lifecycle": "alpha",
  "chapters": {
    "nodes": [
      {
        "id": "node-1",
        "title": "direct-work",
        "tldr": "Direct change",
        "kind": "direct",
        "intent": "Add work.txt",
        "output": "work.txt",
        "depends_on": [],
        "acceptance": {
          "objective": "Add work.txt",
          "prove_by": ["test -f work.txt"],
          "done_when": "work.txt exists",
          "trace": ["work.txt"]
        }
      }
    ]
  }
}
JSON
cat > "$map_repo/docs/maps/demo-map/map.json" <<'JSON'
{
  "version": 1,
  "id": "demo-map",
  "title": "Demo Map",
  "tldr": "Map release deploy test",
  "context": "ctx",
  "status": "proposed",
  "lifecycle": "alpha",
  "tracks": [{ "id": "core", "title": "Core" }],
  "quests": [{ "slug": "2026-12-12-mq1", "track": "core", "summary": "q1" }]
}
JSON
init_git "$map_repo"
bp3 repo add "$map_repo" --name map-svc >/dev/null
map_desk=$(cd "$map_repo" && BP3_ROOT="$map_repo" bp3 harness desk prepare --map demo-map | jq -r .path)
q_desk=$(cd "$map_repo" && BP3_ROOT="$map_repo" bp3 q c 2026-12-12-mq1 --file docs/quests/2026-12-12-mq1/quest.json --prepare-desk --base map/demo-map | jq -r .desk)
echo hello > "$q_desk/work.txt"
git -C "$q_desk" add work.txt
git -C "$q_desk" commit -qm "direct work"
q_sha=$(git -C "$q_desk" rev-parse HEAD)
(cd "$q_desk" && BP3_ROOT="$q_desk" bp3 q 2026-12-12-mq1 n node-1 e handoff --commit "$q_sha" --reason "done") >/dev/null
git -C "$map_desk" merge --no-ff -m "merge q1" quest/2026-12-12-mq1 >/dev/null
m_sha=$(git -C "$map_desk" rev-parse HEAD)
(cd "$map_repo" && BP3_ROOT="$map_repo" bp3 map merged demo-map --quest 2026-12-12-mq1 --commit "$m_sha" --reason "merged") >/dev/null
(cd "$map_repo" && BP3_ROOT="$map_repo" bp3 map wave-pass demo-map --wave 1 --commit "$m_sha" --reason "wave ok") >/dev/null
(cd "$map_repo" && BP3_ROOT="$map_repo" bp3 harness desk release --quest 2026-12-12-mq1) >/dev/null
rel_map=$(cd "$map_repo" && BP3_DECIDER=human BP3_ROOT="$map_repo" bp3 release --map demo-map --no-gh)
assert jq -e '.ok == true and .mode == "map" and .tag == "v0.0.1" and .deploy_status == "ok" and (.deployments | length == 1) and .deployments[0].target == "demo" and (.released_desks | length >= 1)' <<< "$rel_map" >/dev/null
assert test ! -d "$map_desk"

printf 'registry tests: ok (%s assertions)\n' "$checks"

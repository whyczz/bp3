#!/usr/bin/env bash
# E2E fixture suite for `bp3 tool list|teach|install|check` (2026-12-11-llm-tool-domain).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

export BP3_DB="$work/bp3.sqlite"
export BP3_GLOBAL_HOME="$work/home"
export BP3_TOOL_PROBE_TIMEOUT_S=1
bp3_bin="$root/_build/default/src/quest/main.exe"
[ -x "$bp3_bin" ] || fail "built main.exe not found at $bp3_bin"
mkdir -p "$work/home" "$work/nogit"

bp3() { "$bp3_bin" "$@"; }

mk_git_repo() {
  local dir="$1"
  mkdir -p "$dir"
  git -C "$dir" init -q -b master
  git -C "$dir" config user.email t@t.t
  git -C "$dir" config user.name t
  echo base > "$dir/README.md"
  git -C "$dir" add README.md && git -C "$dir" commit -qm init
}

# 1. Empty catalog works outside git repos without creating BP3_DB
out=$(cd "$work/nogit" && bp3 tool list --format json) || fail "empty list outside git failed: $out"
echo "$out" | jq -e '.ok == true and .tools == []' >/dev/null || fail "empty list json: $out"
[ ! -e "$BP3_DB" ] || fail "read-only bp3 tool list created BP3_DB"
out_h=$(cd "$work/nogit" && bp3 tool -h) || fail "tool -h failed"
echo "$out_h" | grep -qF "bp3 tool list" || fail "tool -h missing list: $out_h"

# 2. Build mock llm-tool repos + one host repo declaring uses_tools
mk_tool_repo() {
  local name="$1"
  local dir="$work/repos/$name"
  mk_git_repo "$dir"
  (cd "$dir" && bp3 init-repo --lifecycle alpha --domain llm-tool >/dev/null) || fail "init-repo $name"
  mkdir -p "$dir/bin"
  cat > "$dir/bin/$name"
  chmod +x "$dir/bin/$name"
  bp3 repo add "$dir" --name "$name" >/dev/null || fail "repo add $name"
}

mk_tool_repo "mock-ok" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  health)
    echo "diagnostic log line" >&2
    printf '%s\n' '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"mock-ok"}}'
    exit 0 ;;
  schema)
    printf '%s\n' '{"ok":true,"status":200,"data":{"version":"0.1.0","verbs":["health","schema","search"],"verb_docs":[{"name":"search","summary":"Search items","usage":"mock-ok search <q>","example":"mock-ok search foo"}],"error_codes":["E_USAGE","E_NOT_FOUND"],"exit_codes":{"2xx":0,"4xx":2,"424":3,"500":1},"env_precedence":["MOCK_OK_DB"],"config_lookup":"--config > ./mock.json"}}'
    exit 0 ;;
  *)
    printf '%s\n' '{"ok":false,"status":400,"error":{"code":"E_USAGE","facts":{},"guidance":"unknown verb"}}'
    exit 2 ;;
esac
SH

mk_tool_repo "mock-bad-exit" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  health)
    printf '%s\n' '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"mock-bad-exit"}}'
    exit 1 ;;
  schema)
    printf '%s\n' '{"ok":true,"status":200,"data":{"version":"0.1.0","verbs":["health","schema"],"error_codes":["E_USAGE"],"exit_codes":{"2xx":0}}}'
    exit 0 ;;
esac
SH

mk_tool_repo "mock-bad-schema" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  health)
    printf '%s\n' '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"mock-bad-schema"}}'
    exit 0 ;;
  schema)
    printf '%s\n' '{"ok":true,"status":200,"data":{"version":"0.1.0","verbs":["health","schema"],"error_codes":["E_USAGE"],"exit_map":{"2xx":0}}}'
    exit 0 ;;
esac
SH

mk_tool_repo "mock-nonjson" <<'SH'
#!/usr/bin/env bash
echo "plain text not json"
exit 0
SH

mk_tool_repo "mock-hang" <<'SH'
#!/usr/bin/env bash
sleep 10
exit 0
SH

# Ticket #93: mixed-envelope tool (Dewey HTTP JSON on health/schema probes, custom {ok,data}/{ok,error:{code,message,facts,hint}} on data verbs)
mk_tool_repo "mock-mixed" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  health)
    printf '%s\n' '{"ok":true,"status":200,"data":{"status":"ok","version":"0.9.0","binary":"mock-mixed"}}'
    exit 0 ;;
  schema)
    printf '%s\n' '{"ok":true,"status":200,"data":{"version":"0.9.0","verbs":["health","schema","plan"],"verb_docs":[{"name":"plan","summary":"Plan tasks","usage":"mock-mixed plan"}],"error_codes":["E_USAGE","E_CONFLICT"],"exit_codes":{"ok":0,"usage":2,"internal":1},"data_wire_format":["ok: {\"ok\":true,\"data\":...}","err: {\"ok\":false,\"error\":{\"code\":\"E_*\",\"message\":\"...\",\"facts\":{},\"hint\":\"...\"}}"]}}'
    exit 0 ;;
  *)
    printf '%s\n' '{"ok":true,"data":{"planned":true}}'
    exit 0 ;;
esac
SH

mk_tool_repo "mock-bad-wire" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  health)
    printf '%s\n' '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"mock-bad-wire"}}'
    exit 0 ;;
  schema)
    printf '%s\n' '{"ok":true,"status":200,"data":{"version":"0.1.0","verbs":["health","schema"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0},"data_wire_format":123}}'
    exit 0 ;;
esac
SH

# Host repo (NOT domain=llm-tool) declaring uses_tools: ["mock-ok"]
host_dir="$work/repos/host-app"
mk_git_repo "$host_dir"
printf '{"version":1,"repo":"host-app","lifecycle":"alpha","uses_tools":["mock-ok"]}\n' > "$host_dir/backpack.json"
bp3 repo add "$host_dir" --name host-app >/dev/null

# Multi-domain ["llm-tool", "web-automation"] repo (MUST be discovered by bp3 tool)
multi_dir="$work/repos/mock-multi"
mk_git_repo "$multi_dir"
(cd "$multi_dir" && bp3 init-repo --lifecycle alpha --domain llm-tool --domain web-automation >/dev/null)
mkdir -p "$multi_dir/bin"
cp "$work/repos/mock-ok/bin/mock-ok" "$multi_dir/bin/mock-multi"
chmod +x "$multi_dir/bin/mock-multi"
bp3 repo add "$multi_dir" --name mock-multi >/dev/null

# Standalone ["web-automation"] and ["rich-web-ui"] repos (MUST NOT be discovered by bp3 tool)
wa_dir="$work/repos/wa-only"
mk_git_repo "$wa_dir"
(cd "$wa_dir" && bp3 init-repo --lifecycle alpha --domain web-automation >/dev/null)
bp3 repo add "$wa_dir" --name wa-only >/dev/null

ui_dir="$work/repos/ui-only"
mk_git_repo "$ui_dir"
(cd "$ui_dir" && bp3 init-repo --lifecycle alpha --domain rich-web-ui >/dev/null)
bp3 repo add "$ui_dir" --name ui-only >/dev/null

# 3. bp3 tool list (outside git, JSON + table; includes multi-domain llm-tool, excludes host-app, wa-only, ui-only)
list_json=$(cd "$work/nogit" && bp3 tool list --format json) || fail "tool list failed: $list_json"
echo "$list_json" | jq -e '.ok == true and ([.tools[].name] | index("mock-ok") != null and index("mock-multi") != null and index("host-app") == null and index("wa-only") == null and index("ui-only") == null) and (.tools[] | select(.name == "mock-ok") | .domains == ["llm-tool"] and (has("domain") | not) and .bin == "mock-ok" and (.bin_resolved | endswith("/bin/mock-ok"))) and (.tools[] | select(.name == "mock-multi") | .domains == ["llm-tool","web-automation"])' >/dev/null || fail "tool list json: $list_json"
list_tbl=$(cd "$work/nogit" && bp3 tool list --format table) || fail "tool list table failed"
echo "$list_tbl" | grep -qF "TOOL" || fail "list table header: $list_tbl"
echo "$list_tbl" | grep -qF "mock-ok" || fail "list table row: $list_tbl"

# 4. bp3 tool check: compliant pass + 4 failure modes + auto-resolution + outside git
chk_ok=$(cd "$work/nogit" && bp3 tool check mock-ok --format json) || fail "check mock-ok failed: $chk_ok"
echo "$chk_ok" | jq -e '.ok == true and (.results | length) == 1 and .results[0].ok == true and ([.results[0].checks[].name] == ["binary","health","schema","context"]) and all(.results[0].checks[]; .ok == true)' >/dev/null || fail "check mock-ok json: $chk_ok"
chk_tbl=$(cd "$work/nogit" && bp3 tool check mock-ok --format table) || fail "check table failed"
echo "$chk_tbl" | grep -qF "PASS" || fail "check table PASS: $chk_tbl"

# Inside mock-ok with no args -> self-checks mock-ok
chk_self=$(cd "$work/repos/mock-ok" && bp3 tool check --format json) || fail "self check failed: $chk_self"
echo "$chk_self" | jq -e '.ok == true and .results[0].name == "mock-ok"' >/dev/null || fail "self check json: $chk_self"

# Inside host-app with no args -> resolves uses_tools
chk_host=$(cd "$host_dir" && bp3 tool check --format json) || fail "host uses_tools check failed: $chk_host"
echo "$chk_host" | jq -e '.ok == true and .results[0].name == "mock-ok"' >/dev/null || fail "host check json: $chk_host"

# Bad exit code parity -> exit 1
rc=0; chk_be=$(cd "$work/nogit" && bp3 tool check mock-bad-exit --format json) || rc=$?
[ "$rc" -eq 1 ] || fail "mock-bad-exit expected rc=1, got $rc: $chk_be"
echo "$chk_be" | jq -e '.ok == false and (.results[0].checks[] | select(.name == "health") | .ok == false and (.detail | contains("exit code 1 != expected 0")))' >/dev/null || fail "bad-exit detail: $chk_be"

# Missing canonical exit_codes key -> exit 1
rc=0; chk_bs=$(cd "$work/nogit" && bp3 tool check mock-bad-schema --format json) || rc=$?
[ "$rc" -eq 1 ] || fail "mock-bad-schema expected rc=1, got $rc: $chk_bs"
echo "$chk_bs" | jq -e '.ok == false and (.results[0].checks[] | select(.name == "schema") | .ok == false and (.detail | contains("exit_codes")))' >/dev/null || fail "bad-schema detail: $chk_bs"

# Non-JSON stdout -> exit 1
rc=0; chk_nj=$(cd "$work/nogit" && bp3 tool check mock-nonjson --format json) || rc=$?
[ "$rc" -eq 1 ] || fail "mock-nonjson expected rc=1, got $rc: $chk_nj"
echo "$chk_nj" | jq -e '.ok == false and (.results[0].checks[] | select(.name == "health") | .ok == false and (.detail | contains("malformed JSON")))' >/dev/null || fail "nonjson detail: $chk_nj"

# Hung probe -> timeout exit 1 (bounded by BP3_TOOL_PROBE_TIMEOUT_S=1)
rc=0; chk_hg=$(cd "$work/nogit" && bp3 tool check mock-hang --format json) || rc=$?
[ "$rc" -eq 1 ] || fail "mock-hang expected rc=1, got $rc: $chk_hg"
echo "$chk_hg" | jq -e '.ok == false and (.results[0].checks[] | select(.name == "health") | .ok == false and (.detail | contains("timed out")))' >/dev/null || fail "hang detail: $chk_hg"

# Unknown tool & non-llm-tool repo -> exit 2 E_NOT_FOUND
rc=0; nf=$(cd "$work/nogit" && bp3 tool check does-not-exist 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "unknown tool expected rc=2, got $rc: $nf"
echo "$nf" | jq -e '.ok == false and .error.code == "E_NOT_FOUND"' >/dev/null || fail "unknown tool json: $nf"
rc=0; nf_host=$(cd "$work/nogit" && bp3 tool check host-app 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "non-llm-tool expected rc=2, got $rc: $nf_host"
echo "$nf_host" | jq -e '.ok == false and .error.code == "E_NOT_FOUND"' >/dev/null || fail "non-llm-tool json: $nf_host"

# 5. bp3 tool teach: live_schema, --offline context_fallback, host uses_tools, <=4096B
teach_md=$(cd "$work/nogit" && bp3 tool teach mock-ok) || fail "teach md failed: $teach_md"
echo "$teach_md" | grep -qF "Dewey 4-class HTTP JSON" || fail "teach md missing wire contract: $teach_md"
echo "$teach_md" | grep -qF "mock-ok search <q>" || fail "teach md missing verb_doc usage: $teach_md"
echo "$teach_md" | grep -qF "stdout-http-json" || fail "teach md missing invariant: $teach_md"
[ "$(printf '%s' "$teach_md" | wc -c | tr -d ' ')" -le 4096 ] || fail "teach md exceeded 4096B"

teach_json=$(cd "$host_dir" && bp3 tool teach --format json) || fail "host teach json failed: $teach_json"
echo "$teach_json" | jq -e '.ok == true and .tools[0].name == "mock-ok" and .tools[0].source == "live_schema" and (.tools[0].card | length) <= 4096' >/dev/null || fail "host teach json: $teach_json"

teach_off=$(cd "$work/nogit" && bp3 tool teach mock-ok --offline --format json) || fail "teach offline failed: $teach_off"
echo "$teach_off" | jq -e '.ok == true and .tools[0].source == "context_fallback" and (.tools[0].card | contains("context.json fallback")) and (.tools[0].card | contains("Dewey 4-class HTTP JSON") | not)' >/dev/null || fail "teach offline json: $teach_off"

# Ticket #93: mixed-envelope tool passes bp3 tool check 4/4 and renders discovery-scoped wire + Data wire contract + Exit codes
chk_mix=$(cd "$work/nogit" && bp3 tool check mock-mixed --format json) || fail "check mock-mixed failed: $chk_mix"
echo "$chk_mix" | jq -e '.ok == true and .results[0].ok == true and all(.results[0].checks[]; .ok == true)' >/dev/null || fail "check mock-mixed json: $chk_mix"
teach_mix=$(cd "$work/nogit" && bp3 tool teach mock-mixed) || fail "teach mock-mixed failed: $teach_mix"
echo "$teach_mix" | grep -qF "## Discovery probe wire contract (health & schema — Dewey 4-class HTTP JSON)" || fail "teach mixed missing discovery probe header: $teach_mix"
echo "$teach_mix" | grep -qF "## Data wire contract" || fail "teach mixed missing Data wire contract: $teach_mix"
echo "$teach_mix" | grep -qF '"hint":"..."' || fail "teach mixed missing custom error hint wire doc: $teach_mix"
echo "$teach_mix" | grep -qF "## Exit codes" || fail "teach mixed missing Exit codes section: $teach_mix"
echo "$teach_mix" | grep -qF "\`ok -> 0\`, \`usage -> 2\`, \`internal -> 1\`" || fail "teach mixed missing exit_codes entries: $teach_mix"
[ "$(printf '%s' "$teach_mix" | wc -c | tr -d ' ')" -le 4096 ] || fail "teach mixed exceeded 4096B"

# Malformed data_wire_format fails closed in bp3 tool check
rc=0; chk_bw=$(cd "$work/nogit" && bp3 tool check mock-bad-wire --format json) || rc=$?
[ "$rc" -eq 1 ] || fail "mock-bad-wire expected rc=1, got $rc: $chk_bw"
echo "$chk_bw" | jq -e '.ok == false and (.results[0].checks[] | select(.name == "schema") | .ok == false and (.detail | contains("data_wire_format")))' >/dev/null || fail "bad-wire detail: $chk_bw"

# 6. bp3 tool install: global non-clobbering YAML-frontmattered SKILL.md + disjoint marker + idempotent re-run
inst1=$(cd "$work/nogit" && bp3 tool install mock-ok --harness=all) || fail "tool install all failed: $inst1"
echo "$inst1" | jq -e '.ok == true and (.installed | length) == 5 and (.skipped | length) == 0' >/dev/null || fail "install1 json: $inst1"
agy_skill="$work/home/.gemini/config/skills/mock-ok/SKILL.md"
[ -f "$agy_skill" ] || fail "agy tool skill not written: $agy_skill"
head -n 1 "$agy_skill" | grep -qx -- "---" || fail "missing YAML frontmatter start"
grep -qF "<!-- GENERATED by bp3 tool install" "$agy_skill" || fail "missing bp3 tool install marker"
if grep -qF "<!-- GENERATED from skills/" "$agy_skill"; then fail "tool skill collided with Skills.notice_prefix"; fi

# Idempotent re-run skips unchanged files
inst2=$(cd "$work/nogit" && bp3 tool install mock-ok --harness agy) || fail "tool install re-run failed: $inst2"
echo "$inst2" | jq -e '.ok == true and (.installed | length) == 0 and (.skipped | length) == 1' >/dev/null || fail "install2 json: $inst2"

# Unowned pre-existing SKILL.md -> E_PROTECTED_FILE exit 1, file untouched
printf '# Hand-written user skill\n' > "$agy_skill"
rc=0; prot=$(cd "$work/nogit" && bp3 tool install mock-ok --harness agy 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "unowned SKILL.md expected rc=1, got $rc: $prot"
echo "$prot" | jq -e '.ok == false and .error.code == "E_PROTECTED_FILE"' >/dev/null || fail "protected code: $prot"
grep -qF "Hand-written user skill" "$agy_skill" || fail "unowned SKILL.md was clobbered"

# 7. Strict CLI usage refusals (exit 2 E_USAGE) & --format=<val> parity
eq_list=$(cd "$work/nogit" && bp3 tool list --format=json) || fail "list --format=json failed: $eq_list"
echo "$eq_list" | jq -e '.ok == true' >/dev/null || fail "list --format=json verdict: $eq_list"
eq_teach=$(cd "$work/nogit" && bp3 tool teach mock-ok --format=json) || fail "teach --format=json failed: $eq_teach"
echo "$eq_teach" | jq -e '.ok == true and .tools[0].name == "mock-ok"' >/dev/null || fail "teach --format=json verdict: $eq_teach"
eq_chk=$(cd "$work/nogit" && bp3 tool check mock-ok --format=table) || fail "check --format=table failed: $eq_chk"
echo "$eq_chk" | grep -qF "PASS" || fail "check --format=table PASS: $eq_chk"

for bad_args in \
  "list --format json --format table" \
  "list --format=json --format table" \
  "teach mock-ok --format table" \
  "teach mock-ok --format=table" \
  "teach mock-ok --offline --offline" \
  "install mock-ok --harness agy --harness pi" \
  "install mock-ok --harness=bogus" \
  "check mock-ok --bogus" \
  "bogus-verb"; do
  rc=0
  # shellcheck disable=SC2086 # intentional word split on test vector
  err_out=$(cd "$work/nogit" && bp3 tool $bad_args 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "bad args '$bad_args' expected rc=2, got $rc: $err_out"
  echo "$err_out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "bad args '$bad_args' json: $err_out"
done
rc=0; no_arg=$(cd "$work/nogit" && bp3 tool teach 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "teach outside git with no args expected rc=2, got $rc: $no_arg"
echo "$no_arg" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "teach no args json: $no_arg"

# 8. Completions smoke check for bp3 tool and init-repo --domain (bash; zsh covered in test/completion.sh)
# shellcheck source=/dev/null
source "$root/completions/bp3.bash"
cands=$(BP3_COMPLETION_BP3="$bp3_bin" _bp3_candidates "")
echo "$cands" | grep -qx "tool" || fail "bash completion missing tool door"
cands=$(BP3_COMPLETION_BP3="$bp3_bin" _bp3_candidates init-repo "--")
echo "$cands" | grep -qx -- "--domain" || fail "bash completion missing init-repo --domain"
cands=$(BP3_COMPLETION_BP3="$bp3_bin" _bp3_candidates init-repo --domain "")
echo "$cands" | grep -qx "llm-tool" || fail "bash completion init-repo --domain missing llm-tool: $cands"
echo "$cands" | grep -qx "web-automation" || fail "bash completion init-repo --domain missing web-automation: $cands"
echo "$cands" | grep -qx "rich-web-ui" || fail "bash completion init-repo --domain missing rich-web-ui: $cands"
cands=$(BP3_COMPLETION_BP3="$bp3_bin" _bp3_candidates tool teach mock-ok --format "")
echo "$cands" | grep -qx "md" || fail "bash completion teach --format missing md: $cands"
echo "$cands" | grep -qx "json" || fail "bash completion teach --format missing json: $cands"
if echo "$cands" | grep -qx "table"; then fail "bash completion teach --format leaked table: $cands"; fi
cands=$(BP3_COMPLETION_BP3="$bp3_bin" _bp3_candidates tool check mock-ok --format "")
echo "$cands" | grep -qx "json" || fail "bash completion check --format missing json: $cands"
echo "$cands" | grep -qx "table" || fail "bash completion check --format missing table: $cands"

echo "tool tests: ok"

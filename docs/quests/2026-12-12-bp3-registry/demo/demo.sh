#!/usr/bin/env bash
# Runnable scratch-sandbox demo for quest 2026-12-12-bp3-registry.
# Never touches real $HOME or this repo's bp3.sqlite.
set -euo pipefail

repo=$(cd "$(dirname "$0")/../../../.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-registry-demo.XXXXXX")
work=$(cd "$work" && pwd -P)
trap 'rm -rf -- "$work"' EXIT

export BP3_Q_BIN="$repo/_build/default/src/quest/main.exe"
export BP3_DB="$work/bp3.sqlite"
export BP3_GLOBAL_HOME="$work/home"
export BP3_TOOL_BIN_DIR="$work/bin"
export BP3_TOOL_PI_EXT_DIR="$work/pi-ext"
export BP3_DESKS_DIR="$work/desks"
export BP3_HARNESS="pi" BP3_MODEL="demo-model"
mkdir -p "$BP3_GLOBAL_HOME" "$BP3_TOOL_BIN_DIR" "$BP3_TOOL_PI_EXT_DIR"

bp3() { "$repo/bin/bp3" "$@"; }
step() { printf '\n=== %s ===\n' "$1"; }

# Build fixture repos: margin (2A tool), book-eater (2A consumer), predictor (2B beta service)
mk_ctx() {
  cat > "$1/context.json" <<EOF
{
  "version": 1, "repo": "$2", "summary": "$3",
  "chapters": {
    "terms": { "terms": [{ "name": "item", "definition": "Item" }] },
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

init_git() {
  git -C "$1" init -q -b master
  git -C "$1" config user.email demo@local
  git -C "$1" config user.name demo
  git -C "$1" add .
  git -C "$1" commit -qm init
}

margin="$work/repos/margin"
mkdir -p "$margin/bin" "$margin/skills/canvas" "$margin/ext"
cat > "$margin/bin/margin" <<'EOF'
#!/bin/sh
case "$1" in
  health) printf '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"margin"}}\n'; exit 0 ;;
  schema) printf '{"ok":true,"status":200,"data":{"version":"1","verbs":["health","schema"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0,"caller":2}}}\n'; exit 0 ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$margin/bin/margin"
printf -- '---\nname: canvas\ndescription: "Excalidraw canvas"\n---\n# Canvas\n' > "$margin/skills/canvas/SKILL.md"
printf 'export default {};\n' > "$margin/ext/index.ts"
mk_ctx "$margin" margin "HCI tool for Excalidraw and Markdown"
cat > "$margin/backpack.json" <<'JSON'
{
  "version": 1, "repo": "margin", "lifecycle": "alpha", "domain": "llm-tool",
  "tool": { "bin": "margin", "aliases": ["mg"], "skills_dir": "skills", "pi_extension": "ext" },
  "provides": ["hci:canvas:excalidraw", "hci:doc:markdown"]
}
JSON
init_git "$margin"

be="$work/repos/book-eater"
mkdir -p "$be/bin"
cat > "$be/bin/be" <<'EOF'
#!/bin/sh
case "$1" in
  health) printf '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"be"}}\n'; exit 0 ;;
  schema) printf '{"ok":true,"status":200,"data":{"version":"1","verbs":["health","schema"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0,"caller":2}}}\n'; exit 0 ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$be/bin/be"
printf -- '---\nname: book-eater\ndescription: "Reading tutor"\n---\n# Book Eater\n' > "$be/SKILL.md"
mk_ctx "$be" book-eater "Reading tutor CLI"
cat > "$be/backpack.json" <<'JSON'
{
  "version": 1, "repo": "book-eater", "lifecycle": "alpha", "domain": "llm-tool",
  "tool": { "bin": "be", "skill": "SKILL.md" },
  "requires": ["hci:canvas:excalidraw"]
}
JSON
init_git "$be"

pred="$work/repos/predictor"
mkdir -p "$pred"
printf '#!/bin/sh\necho "deployed $1 ref=${BP3_DEPLOY_REF:-HEAD} to=${TO:-unset}"\n' > "$pred/deploy.sh"
printf '#!/bin/sh\necho "healthy"\n' > "$pred/verify.sh"
chmod +x "$pred/deploy.sh" "$pred/verify.sh"
cat > "$pred/backpack.json" <<'JSON'
{
  "version": 1, "repo": "predictor", "lifecycle": "beta",
  "deployment": {
    "targets": [
      { "name": "demo", "kind": "local_service", "trigger": "on_release", "deploy_cmd": ["./deploy.sh", "demo"], "verify_cmd": ["./verify.sh"], "ref_env": "TO", "requires_human_in_beta_prod": false },
      { "name": "prod", "kind": "remote_service", "trigger": "manual", "promote_from": "demo", "deploy_cmd": ["./deploy.sh", "prod"], "verify_cmd": ["./verify.sh"], "rollback_cmd": ["./deploy.sh", "rollback"], "ref_env": "TO", "requires_human_in_beta_prod": true }
    ]
  }
}
JSON
init_git "$pred"
git -C "$pred" tag v0.1.0

bp3 repo add "$margin" --name margin >/dev/null
bp3 repo add "$be" --name book-eater >/dev/null
bp3 repo add "$pred" --name predictor >/dev/null

step "1. Unified fleet inventory (tools + services)"
bp3 registry list --format table

step "2. Capability discovery (dependency inversion via provides[])"
bp3 registry find --provides hci:canvas:excalidraw --format table

step "3. Refusal path: stale foreign symlink blocked without --force (E_PROTECTED_FILE)"
printf '#!/bin/sh\necho old-uv-shim\n' > "$work/old-be"
chmod +x "$work/old-be"
ln -s "$work/old-be" "$BP3_TOOL_BIN_DIR/be"
if bp3 registry up book-eater; then echo "ERROR: expected refusal"; exit 1; fi

step "4. Recovery: bring all 2A tools up with --force (atomic symlinks + skills_dir + Pi ext + 4/4 check)"
bp3 registry up --all --type tool --force --format table
bp3 registry status --type tool --probe --format table

step "5. Refusal path: 2B beta service gates (E_HUMAN_REQUIRED + E_PROMOTE_UNMET)"
if bp3 registry up predictor --target prod; then echo "ERROR: expected E_HUMAN_REQUIRED"; exit 1; fi
if BP3_DECIDER=human bp3 registry up predictor --target prod; then echo "ERROR: expected E_PROMOTE_UNMET"; exit 1; fi

step "6. Happy path: 2B deploy demo -> promote prod -> rollback -> history"
bp3 registry up predictor --target demo --format table
BP3_DECIDER=human bp3 registry up predictor --target prod --format table
BP3_DECIDER=human bp3 registry rollback predictor --target prod --to v0.1.0 --format table
bp3 registry history predictor --last 5 --format table

step "7. Unified bp3 release post-tag auto-rollout"
(cd "$pred" && BP3_DECIDER=human BP3_ROOT="$pred" bp3 release --commit HEAD --bump patch --no-gh | jq '{ok, tag, deploy_status, deployments: [.deployments[] | {target, status}]}')

printf '\nDemo complete: all happy, refusal, and recovery paths verified.\n'

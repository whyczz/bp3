#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$work/repo/scripts" "$work/repo/src/quest"
cp "$root/scripts/release-check" "$work/repo/scripts/"
printf 'let bp3_version = "0.2.0"\n' > "$work/repo/src/quest/gitx.ml"
cd "$work/repo"
git init -q -b master
git config user.email t@t.t; git config user.name t
git add .; git commit -qm base

# no tag -> refuse
if out=$(./scripts/release-check 2>&1); then fail "release-check accepted missing tag: $out"; fi
echo "$out" | grep -q "tag v0.2.0 missing" || fail "missing-tag message: $out"

# lightweight tag -> refuse (must be annotated)
git tag v0.2.0
if out=$(./scripts/release-check 2>&1); then fail "release-check accepted lightweight tag: $out"; fi
echo "$out" | grep -q "not an annotated tag" || fail "lightweight message: $out"
git tag -d v0.2.0 >/dev/null

# annotated tag at HEAD -> ok, prints version
git tag -a v0.2.0 -m "bp3 v0.2.0"
out=$(./scripts/release-check) || fail "release-check refused good tag"
[ "$out" = "0.2.0" ] || fail "release-check version: $out"

# tag behind HEAD -> refuse
echo x >> x.txt; git add .; git commit -qm next
if out=$(./scripts/release-check 2>&1); then fail "release-check accepted stale tag: $out"; fi
echo "$out" | grep -q "HEAD is" || fail "stale-tag message: $out"

# --version prints exactly the constant from src/quest/gitx.ml
bp3_ver=$(sed -n 's/.*bp3_version = "\(.*\)".*/\1/p' "$root/src/quest/gitx.ml" | head -1)
mkdir -p bin plans
cp "$root/bin/bp3" bin/
cp "$root/_build/default/src/quest/main.exe" g-bin
out=$(BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q --version)
[ "$out" = "$bp3_ver" ] || fail "--version: $out (expected $bp3_ver)"

echo "release tests: ok"

# publish-once with a stubbed gh: first create ok, second refuses
mkdir -p "$work/fakebin"
cat > "$work/fakebin/gh" <<'GH'
#!/usr/bin/env bash
state=${GH_STATE:?}
case "$1 $2" in
  "release view") [ -f "$state" ] ;;
  "release create") [ ! -f "$state" ] || exit 1; touch "$state"; echo created ;;
  *) echo "unexpected gh: $*" >&2; exit 1 ;;
esac
GH
chmod +x "$work/fakebin/gh"
cd "$work/repo"
git tag -d v0.2.0 >/dev/null; git tag -a v0.2.0 -m "bp3 v0.2.0"
cp "$root/scripts/release-publish" scripts/
git remote add origin git@github.com:whyczz/bp3.git
echo asset > asset.bin
out=$(GH_STATE="$work/gh1" PATH="$work/fakebin:$PATH" ./scripts/release-publish asset.bin) || fail "publish first: $out"
echo "$out" | grep -q "published v0.2.0" || fail "publish print: $out"
if out=$(GH_STATE="$work/gh1" PATH="$work/fakebin:$PATH" ./scripts/release-publish asset.bin 2>&1); then fail "second publish accepted"; fi
echo "$out" | grep -q "already published" || fail "publish-once message: $out"

# --- scripts/check-bump (JSON-only quest.json) ---
cb_ok="$work/cb-ok"
mkdir -p "$cb_ok/docs/quests/2026-11-23-landed" "$cb_ok/docs/quests/2026-11-23-good"
printf '{"version":1,"quest":"2026-11-23-landed","status":"landed","date":"2026-11-23","title":"L","tldr":"t","bump":"none","chapters":{"nodes":[]}}\n' > "$cb_ok/docs/quests/2026-11-23-landed/quest.json"
printf '{"version":1,"quest":"2026-11-23-good","status":"active","date":"2026-11-23","title":"G","tldr":"t","bump":"minor","chapters":{"nodes":[]}}\n' > "$cb_ok/docs/quests/2026-11-23-good/quest.json"
out=$("$root/scripts/check-bump" --root "$cb_ok") || fail "check-bump valid tree: $out"
echo "$out" | grep -q "check-bump: ok" || fail "check-bump ok output: $out"

cb_missing="$work/cb-missing"
mkdir -p "$cb_missing/docs/quests/2026-11-23-missing"
printf '{"version":1,"quest":"2026-11-23-missing","status":"proposed","date":"2026-11-23","title":"M","tldr":"t","chapters":{"nodes":[]}}\n' > "$cb_missing/docs/quests/2026-11-23-missing/quest.json"
if out=$("$root/scripts/check-bump" --root "$cb_missing" 2>&1); then fail "check-bump accepted missing bump: $out"; fi
echo "$out" | grep -q "quest.json needs bump" || fail "check-bump missing msg: $out"

cb_bad="$work/cb-bad"
mkdir -p "$cb_bad/docs/quests/2026-11-23-bad"
printf '{"version":1,"quest":"2026-11-23-bad","status":"active","date":"2026-11-23","title":"B","tldr":"t","bump":"big","chapters":{"nodes":[]}}\n' > "$cb_bad/docs/quests/2026-11-23-bad/quest.json"
if out=$("$root/scripts/check-bump" --root "$cb_bad" 2>&1); then fail "check-bump accepted invalid bump: $out"; fi
echo "$out" | grep -q "invalid bump: big" || fail "check-bump invalid msg: $out"

# check-bump passes on the real repo
"$root/scripts/check-bump" >/dev/null || fail "check-bump failed on real repo"

# spec.1: forward-only check-bump (date > 2026-12-02) enforces lifecycle + blast_radius on quest.json
cb_fx="$work/cb-fx"
mkdir -p "$cb_fx/docs/quests/2026-12-03-future"
printf '{"version":1,"repo":"cb-fx","lifecycle":"beta"}\n' > "$cb_fx/backpack.json"
printf '{"version":1,"quest":"2026-12-03-future","status":"proposed","date":"2026-12-03","title":"F","tldr":"t","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}\n' > "$cb_fx/docs/quests/2026-12-03-future/quest.json"
if "$root/scripts/check-bump" --root "$cb_fx" >/dev/null 2>&1; then fail "check-bump accepted 2026-12-03 beta quest missing blast_radius"; fi
printf '{"version":1,"quest":"2026-12-03-future","status":"proposed","date":"2026-12-03","title":"F","tldr":"t","bump":"minor","blast_radius":{"surfaces":["cli"],"backwards_compat":"beta minor"},"chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}\n' > "$cb_fx/docs/quests/2026-12-03-future/quest.json"
"$root/scripts/check-bump" --root "$cb_fx" >/dev/null || fail "check-bump rejected valid 2026-12-03 beta quest with blast_radius"
printf '{"version":1,"repo":"cb-fx","lifecycle":"prod"}\n' > "$cb_fx/backpack.json"
if "$root/scripts/check-bump" --root "$cb_fx" >/dev/null 2>&1; then fail "check-bump accepted 2026-12-03 prod quest missing rollback"; fi
printf '{"version":1,"quest":"2026-12-03-future","status":"proposed","date":"2026-12-03","title":"F","tldr":"t","bump":"minor","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}\n' > "$cb_fx/docs/quests/2026-12-03-future/quest.json"
"$root/scripts/check-bump" --root "$cb_fx" >/dev/null || fail "check-bump rejected 2026-12-03 alpha override quest"

# status.1: quest.json status enum validation & mandatory status
cb_st="$work/cb-status"
mkdir -p "$cb_st/docs/quests/2026-12-02-json-only"
printf '{"version":1,"repo":"cb-st","lifecycle":"alpha"}\n' > "$cb_st/backpack.json"
printf '{"version":1,"quest":"2026-12-02-json-only","title":"J","tldr":"t","bump":"minor","chapters":{"nodes":[]}}\n' > "$cb_st/docs/quests/2026-12-02-json-only/quest.json"
if out=$("$root/scripts/check-bump" --root "$cb_st" 2>&1); then fail "check-bump accepted quest.json missing status: $out"; fi
echo "$out" | grep -q "quest.json needs status" || fail "check-bump missing status msg: $out"
printf '{"version":1,"quest":"2026-12-02-json-only","status":"bogus","title":"J","tldr":"t","bump":"minor","chapters":{"nodes":[]}}\n' > "$cb_st/docs/quests/2026-12-02-json-only/quest.json"
if out=$("$root/scripts/check-bump" --root "$cb_st" 2>&1); then fail "check-bump accepted invalid quest.json status: $out"; fi
echo "$out" | grep -q "invalid status: bogus" || fail "check-bump invalid status msg: $out"
printf '{"version":1,"quest":"2026-12-02-json-only","status":"proposed","title":"J","tldr":"t","bump":"minor","chapters":{"nodes":[]}}\n' > "$cb_st/docs/quests/2026-12-02-json-only/quest.json"
"$root/scripts/check-bump" --root "$cb_st" >/dev/null || fail "check-bump rejected valid quest.json"

#!/usr/bin/env bash
# check-constraints fixtures (strictly context.json Repo Book):
# one planted repo per case, each a copy of a clean context.json repo
# plus one break; every break exits 1 and names its file, the clean
# repo and the near misses (comments, strings, lookups) pass, and
# missing context.json exits 2. Fixture tier.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
lint="$root/scripts/check-constraints"
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-check-constraints.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
checks=0
fail() { echo "FAIL: $*" >&2; exit 1; }
# a clean repo: one file per language and a planted context.json
clean="$work/clean"
mkdir -p "$clean/src" "$clean/scripts" "$clean/ext"
printf '{"version":1,"repo":"ctx-fx","lifecycle":"alpha"}\n' > "$clean/backpack.json"
cat > "$clean/context.json" <<'EOF'
{
  "version": 1,
  "repo": "ctx-fx",
  "summary": "Fixture repo book",
  "chapters": {
    "terms": {"terms": [{"name": "quest", "definition": "DAG"}]},
    "rules": {
      "languages": [
        {"name": "ocaml", "ext": [".ml"], "files": ["dune"], "shebang": [], "runs_in": [], "libs": ["unix", "yojson"]},
        {"name": "bash", "ext": [".sh"], "files": [], "shebang": ["bash", "sh"], "runs_in": [], "libs": ["git", "jq"]},
        {"name": "node", "ext": [".mjs"], "files": [], "shebang": ["node"], "runs_in": [], "libs": ["node:*", "@scope/pkg"]},
        {"name": "zsh", "ext": [], "files": ["completions/_x"], "shebang": [], "runs_in": ["scripts/zt"], "libs": []}
      ],
      "data": {"ext": [".md", ".json", ".txt"], "files": ["Brewfile", "Makefile"]},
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
      "dossier": "docs/dossiers/x.md",
      "claims": [{"id": "c1", "topic": "storage", "claim": "Old claim >90d passes lint", "sources": [{"label": "S", "url": "https://x"}], "checked": "2020-01-01"}],
      "lessons": []
    }
  }
}
EOF
printf 'let () = ()\n' > "$clean/src/a.ml"
printf '(library (name mine) (libraries unix yojson))\n(executable (name main) (libraries mine))\n' > "$clean/src/dune"
printf '#!/usr/bin/env bash\n# port of the python version\necho "then run python3 by hand"\ngit status\n' > "$clean/scripts/tool"
printf 'import fs from "node:fs";\nimport { x } from "@scope/pkg/sub";\nimport y from "./local.mjs";\n' > "$clean/ext/a.mjs"
printf '{"name": "x"}\n' > "$clean/ext/package.json"
printf 'brew "jq"\n' > "$clean/Brewfile"
printf 'notes\n' > "$clean/notes.txt"
mkdir -p "$clean/docs" && printf 'print(1)\n' > "$clean/docs/sketch.py"   # docs/ is prose
mkdir -p "$clean/completions"
printf '#compdef x\n' > "$clean/completions/_x"
printf '#!/usr/bin/env bash\nzsh -c true\n' > "$clean/scripts/zt"   # runs-in: zsh may run here
printf '#!/usr/bin/env -S node --no-warnings\nconsole.log(1)\n' > "$clean/scripts/envs"
printf 'all:\n\techo ok\n' > "$clean/Makefile"
cat > "$clean/scripts/near" <<'EOF'
#!/usr/bin/env bash
# old: git log | python3 x
git status  # was (perl -pi) once
case "$1" in
  ruby|python3) echo "named, not run" ;;
esac
command -v python3 > /dev/null
command -pv python3 > /dev/null
echo "$(printf "%s" "it's")"
echo "${MSG:-"it's unset"}"
true;# it's fine
case "$s" in
  zsh | bash) echo named ;;
  fish | -fish) echo named ;;
esac
x=$((1 << 2)); y=$(( x<<1 ))
IFS=$'\t' read -r a b <<< "$x"
EOF
(cd "$clean" && git init -q && git add -A)
run() { # case-dir -> rc, output in $work/<case>.out
  local rc=0
  (cd "$1" && "$lint") > "$1.out" 2>&1 || rc=$?
  echo "$rc"
}
[ "$(run "$clean")" = 0 ] || fail "clean repo failed: $(cat "$clean.out")"
grep -qx 'check-constraints: ok (4 languages, 14 files)' "$clean.out" || fail "clean ok line: $(cat "$clean.out")"
checks=$((checks + 2))
plant() { # name: a fresh copy of the clean repo at $work/<name>
  rm -rf "${work:?}/$1"; cp -R "$clean" "$work/$1"
}
want() { # name want-rc want-line: stage the plant, run, check
  (cd "$work/$1" && git add -A)
  local rc; rc=$(run "$work/$1")
  [ "$rc" = "$2" ] || fail "$1: exit $rc, want $2: $(cat "$work/$1.out")"
  grep -qxF -- "$3" "$work/$1.out" || fail "$1: want [$3], got: $(cat "$work/$1.out")"
  checks=$((checks + 1))
}
plant py;        mkdir "$work/py/tools"; printf 'print(1)\n' > "$work/py/tools/x.py"
want py 1 'check-constraints: FAIL tools/x.py: language .py not in context.json'
plant shebang;   printf '#!/usr/bin/env python3\nprint(1)\n' > "$work/shebang/scripts/gen"
want shebang 1 'check-constraints: FAIL scripts/gen: language python3 (shebang) not in context.json'
plant perl;      printf 'perl -e "print 1"\n' >> "$work/perl/scripts/tool"
want perl 1 'check-constraints: FAIL scripts/tool:5: interpreter perl not in context.json'
plant heredoc;   printf 'python3 - <<EOF\nprint(1)\nEOF\n' >> "$work/heredoc/scripts/tool"
want heredoc 1 'check-constraints: FAIL scripts/tool:5: interpreter python3 not in context.json'
plant envpre
# shellcheck disable=SC2016  # a literal $( planted into the script
printf 'x=$(TMPDIR=/t python3 f.py)\n' >> "$work/envpre/scripts/tool"
want envpre 1 'check-constraints: FAIL scripts/tool:5: interpreter python3 not in context.json'
plant piped;     printf 'git log | ruby -ne 1\n' >> "$work/piped/scripts/tool"
want piped 1 'check-constraints: FAIL scripts/tool:5: interpreter ruby not in context.json'
plant dune;      printf '(executable (name t) (libraries mine lwt))\n' >> "$work/dune/src/dune"
want dune 1 'check-constraints: FAIL src/dune: library lwt (ocaml) not in context.json'
plant import;    printf 'import { z } from "zod";\n' >> "$work/import/ext/a.mjs"
want import 1 'check-constraints: FAIL ext/a.mjs: library zod (node) not in context.json'
plant dep;       printf '{"name": "x", "devDependencies": {"left-pad": "1"}}\n' > "$work/dep/ext/package.json"
want dep 1 'check-constraints: FAIL ext/package.json: library left-pad (node) not in context.json'
plant brew;      printf 'brew "fzf"\n' >> "$work/brew/Brewfile"
want brew 1 'check-constraints: FAIL Brewfile:2: library fzf (bash) not in context.json'
plant oddext;    printf 'x\n' > "$work/oddext/data.toml"
want oddext 1 'check-constraints: FAIL data.toml: language .toml not in context.json'
plant tomlok;    jq '.chapters.rules.data.ext += [".toml"]' "$clean/context.json" > "$work/tomlok/context.json"; printf 'version = 1\nrepo = "clean"\n' > "$work/tomlok/backpack.toml"
want tomlok 0 'check-constraints: ok (4 languages, 15 files)'
plant nofile;    rm "$work/nofile/context.json"
want nofile 2 'check-constraints: no context.json found'
plant ifthen;    printf 'if python3 x; then :; fi\n' >> "$work/ifthen/scripts/tool"
want ifthen 1 'check-constraints: FAIL scripts/tool:5: interpreter python3 not in context.json'
plant xargs;     printf 'git ls-files | xargs -0 perl -pi -e 1\n' >> "$work/xargs/scripts/tool"
want xargs 1 'check-constraints: FAIL scripts/tool:5: interpreter perl not in context.json'
plant bg;        printf 'git fetch & ruby x\n' >> "$work/bg/scripts/tool"
want bg 1 'check-constraints: FAIL scripts/tool:5: interpreter ruby not in context.json'
plant makeat;    printf '\t@python3 x\n' >> "$work/makeat/Makefile"
want makeat 1 'check-constraints: FAIL Makefile:3: interpreter python3 not in context.json'
plant zsh;       printf 'zsh -c true\n' >> "$work/zsh/scripts/tool"
want zsh 1 'check-constraints: FAIL scripts/tool:5: interpreter zsh not in context.json'
plant makeenv;   printf '\tenv -i python3 x\n' >> "$work/makeenv/Makefile"
want makeenv 1 'check-constraints: FAIL Makefile:3: interpreter python3 not in context.json'
plant makexargs; printf '\tgit ls-files | xargs -0 perl -pi\n' >> "$work/makexargs/Makefile"
want makexargs 1 'check-constraints: FAIL Makefile:3: interpreter perl not in context.json'
plant arith
# shellcheck disable=SC2016  # a literal $(( planted into the script
printf 'x=$((1 << n))\nperl real\n' >> "$work/arith/scripts/tool"
want arith 1 'check-constraints: FAIL scripts/tool:6: interpreter perl not in context.json'
plant dashdoc;   printf 'cat <<END-OF\nperl only named\nEND-OF\nperl real\n' >> "$work/dashdoc/scripts/tool"
want dashdoc 1 'check-constraints: FAIL scripts/tool:8: interpreter perl not in context.json'
plant quotedlt;  printf 'echo "<<X" ; cat <<EOF\nbody\nEOF\npython3 real\n' >> "$work/quotedlt/scripts/tool"
want quotedlt 1 'check-constraints: FAIL scripts/tool:8: interpreter python3 not in context.json'
plant unclosed;  printf 'cat <<EOF\nperl x\n' >> "$work/unclosed/scripts/tool"
want unclosed 1 'check-constraints: FAIL scripts/tool:6: interpreter perl not in context.json'
plant openq;     printf 'echo "never closed\nperl x\n' >> "$work/openq/scripts/tool"
want openq 1 'check-constraints: FAIL scripts/tool:6: interpreter perl not in context.json'
plant heredocfp; printf "cat <<'EOF'\nperl is named here\nEOF\n" >> "$work/heredocfp/scripts/tool"
want heredocfp 1 'check-constraints: FAIL scripts/tool:6: interpreter perl not in context.json'
plant mlsubst
# shellcheck disable=SC2016  # a literal $( planted into the script
printf 'out="$(\n  perl -e 1\n)"\n' >> "$work/mlsubst/scripts/tool"
want mlsubst 1 'check-constraints: FAIL scripts/tool:6: interpreter perl not in context.json'
plant nestedq
# shellcheck disable=SC2016  # a literal $( planted into the script
printf 'msg="$(printf "%%s" "it'"'"'s")"\nperl real\nmsg2="$(printf "%%s" "that'"'"'s")"\n' >> "$work/nestedq/scripts/tool"
want nestedq 1 'check-constraints: FAIL scripts/tool:6: interpreter perl not in context.json'
plant makewarn
# shellcheck disable=SC2016  # literal make $( planted into the Makefile
printf '$(warning X isn'"'"'t set)\nall2:\n\tperl x\n$(info that'"'"'s it)\n' >> "$work/makewarn/Makefile"
want makewarn 1 'check-constraints: FAIL Makefile:5: interpreter perl not in context.json'
plant makespace; printf '\t- @perl x\n' >> "$work/makespace/Makefile"
want makespace 1 'check-constraints: FAIL Makefile:3: interpreter perl not in context.json'
plant envq;      printf "env 'X=1' perl x\n" >> "$work/envq/scripts/tool"
want envq 1 'check-constraints: FAIL scripts/tool:5: interpreter perl not in context.json'
plant hashq
# shellcheck disable=SC2016  # literal shell planted into the script
printf '%s\n' 'title="$(printf "PR #%s" "$n")" && python3 post.py "$title"' >> "$work/hashq/scripts/tool"
want hashq 1 'check-constraints: FAIL scripts/tool:5: interpreter python3 not in context.json'
plant hashparam
# shellcheck disable=SC2016  # literal shell planted into the script
printf '%s\n' 'x=${y%% #*}; perl x' >> "$work/hashparam/scripts/tool"
want hashparam 1 'check-constraints: FAIL scripts/tool:5: interpreter perl not in context.json'
plant hashdq
# shellcheck disable=SC2016  # literal shell planted into the script
printf '%s\n' 'echo "${x:-"y #z"}"; perl x' >> "$work/hashdq/scripts/tool"
want hashdq 1 'check-constraints: FAIL scripts/tool:5: interpreter perl not in context.json'
plant hashansi;  printf '%s\n' "echo \$'a\\'b #c'; perl x" >> "$work/hashansi/scripts/tool"
want hashansi 1 'check-constraints: FAIL scripts/tool:5: interpreter perl not in context.json'
plant hashtick
# shellcheck disable=SC2016  # literal shell planted into the script
printf '%s\n' 'echo "`echo " #"`" | perl x' >> "$work/hashtick/scripts/tool"
want hashtick 1 'check-constraints: FAIL scripts/tool:5: interpreter perl not in context.json'
plant utf8;      printf '#!/usr/bin/env bash\nperl x\n' > "$work/utf8/scripts/tööl.sh"
want utf8 1 'check-constraints: FAIL scripts/tööl.sh:2: interpreter perl not in context.json'
plant nohup;     printf 'nohup ruby x &\n' >> "$work/nohup/scripts/tool"
want nohup 1 'check-constraints: FAIL scripts/tool:5: interpreter ruby not in context.json'
plant crlf;      printf '#!/bin/bash\r\necho hi\r\n' > "$work/crlf/scripts/crlf"
want crlf 0 'check-constraints: ok (4 languages, 15 files)'
plant dirlink;   ln -s scripts "$work/dirlink/linkdir"
want dirlink 0 'check-constraints: ok (4 languages, 14 files)'
plant deleted;   printf '#!/usr/bin/env bash\ntrue\n' > "$work/deleted/scripts/a.sh"; printf '#!/usr/bin/env bash\nperl x\n' > "$work/deleted/scripts/z.sh"
(cd "$work/deleted" && git add -A) && rm "$work/deleted/scripts/a.sh"
[ "$(run "$work/deleted")" = 1 ] || fail "deleted: want exit 1: $(cat "$work/deleted.out")"
grep -qxF 'check-constraints: FAIL scripts/z.sh:2: interpreter perl not in context.json' "$work/deleted.out" || fail "deleted: $(cat "$work/deleted.out")"
checks=$((checks + 2))
plant dropped;   jq '.chapters.rules.languages[0].libs = ["unix"]' "$clean/context.json" > "$work/dropped/context.json"
want dropped 1 'check-constraints: FAIL src/dune: library yojson (ocaml) not in context.json'
plant ctx_nosign;   jq '.chapters.rules.signoffs = []' "$clean/context.json" > "$work/ctx_nosign/context.json"
want ctx_nosign 1 'check-constraints: FAIL context.json: chapters.rules.signoffs must be a non-empty array'
plant ctx_badrepo;  jq '.repo = "wrong"' "$clean/context.json" > "$work/ctx_badrepo/context.json"
want ctx_badrepo 1 'check-constraints: FAIL context.json: context.repo (wrong) does not match backpack.json repo (ctx-fx)'
plant ctx_baddate;  jq '.chapters.claims.claims[0].checked = "bad-date"' "$clean/context.json" > "$work/ctx_baddate/context.json"
want ctx_baddate 1 'check-constraints: FAIL context.json: chapters.claims.claims[0].checked must be YYYY-MM-DD'
plant ctx_imposs;   jq '.chapters.claims.claims[0].checked = "2026-13-45"' "$clean/context.json" > "$work/ctx_imposs/context.json"
want ctx_imposs 1 'check-constraints: FAIL context.json: chapters.claims.claims[0].checked must be YYYY-MM-DD'
plant ctx_badsev;   jq '.chapters.grading.rules[0].severity = "bogus"' "$clean/context.json" > "$work/ctx_badsev/context.json"
want ctx_badsev 1 'check-constraints: FAIL context.json: chapters.grading.rules[0].severity must be critical|major|minor'
plant ctx_dupclaim; jq '.chapters.claims.claims += [.chapters.claims.claims[0]]' "$clean/context.json" > "$work/ctx_dupclaim/context.json"
want ctx_dupclaim 1 'check-constraints: FAIL context.json: duplicate claim id: c1'
plant ctx_badgrade; jq '.chapters.grading.rules = []' "$clean/context.json" > "$work/ctx_badgrade/context.json"
want ctx_badgrade 1 'check-constraints: FAIL context.json: chapters.grading.rules must be a non-empty array'
plant ts_scoped_ok
jq '.chapters.rules.languages[2].ext += [".ts"] | .chapters.rules.languages[2].paths = ["ext/", "scripts/envs"]' "$clean/context.json" > "$work/ts_scoped_ok/context.json"
printf 'import * as fs from "node:fs";\nexport const x = fs;\n' > "$work/ts_scoped_ok/ext/ok.ts"
want ts_scoped_ok 0 'check-constraints: ok (4 languages, 15 files)'
plant ts_outside
jq '.chapters.rules.languages[2].ext += [".ts"] | .chapters.rules.languages[2].paths = ["ext/", "scripts/envs"]' "$clean/context.json" > "$work/ts_outside/context.json"
printf 'export const x = 1;\n' > "$work/ts_outside/src/leak.ts"
want ts_outside 1 'check-constraints: FAIL src/leak.ts: language .ts (outside allowed path for node) not in context.json'
plant ts_badimp
jq '.chapters.rules.languages[2].ext += [".ts"] | .chapters.rules.languages[2].paths = ["ext/", "scripts/envs"]' "$clean/context.json" > "$work/ts_badimp/context.json"
printf 'import z from "zod";\nexport const x = z;\n' > "$work/ts_badimp/ext/bad.ts"
want ts_badimp 1 'check-constraints: FAIL ext/bad.ts: library zod (node) not in context.json'
plant ts_docs_leak
jq '.chapters.rules.languages[2].ext += [".ts"] | .chapters.rules.languages[2].paths = ["ext/", "scripts/envs"]' "$clean/context.json" > "$work/ts_docs_leak/context.json"
mkdir -p "$work/ts_docs_leak/docs"
printf 'import z from "zod";\nexport const x = z;\n' > "$work/ts_docs_leak/docs/leak.ts"
want ts_docs_leak 1 'check-constraints: FAIL docs/leak.ts: language .ts (outside allowed path for node) not in context.json'
# the real repo passes its own lint
(cd "$root" && "$lint") > "$work/repo.out" 2>&1 || fail "the repo fails its own lint: $(cat "$work/repo.out")"
checks=$((checks + 1))
echo "check-constraints tests: ok ($checks assertions)"

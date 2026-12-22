#!/usr/bin/env bash
# Synthetic review only. Requires the repo's Dune switch and script(1).
set -euo pipefail
root=$(cd "$(dirname "$0")/../../../.." && pwd)
scratch=$(mktemp -d)
trap 'cd / && find "$scratch" -depth -delete' EXIT
mkdir -p "$scratch/evals" "$scratch/test/unit/eval_review"
cp "$root/dune-project" "$scratch/"
cp "$root"/evals/{dune,evals.ml,evals.mli,review.ml,review.mli} "$scratch/evals/"
cp "$root"/test/unit/eval_review/{dune,*.ml} "$scratch/test/unit/eval_review/"
cd "$scratch"
if ! command -v dune >/dev/null; then eval "$(opam env)"; fi
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
if [[ -d $sdk ]]; then export SDKROOT="$sdk"; fi

echo '+ dune build test/unit/eval_review/{test_review,test_terminal,terminal_probe}.exe'
if ! dune build --root . test/unit/eval_review/{test_review,test_terminal,terminal_probe}.exe >build.log 2>&1; then
  tail -40 build.log >&2
  exit 1
fi
bin=_build/default/test/unit/eval_review
echo '+ test_review.exe -runner sequential  # stale writes, replay, regrant, withdrawal'
"$bin/test_review.exe" -runner sequential
echo '+ test_terminal.exe -runner sequential  # two domains, quoted previews, cancellation'
"$bin/test_terminal.exe" -runner sequential

echo '+ terminal_probe.exe </dev/null  # refuse before displaying anything'
"$bin/terminal_probe.exe" </dev/null >out 2>err
test ! -s out
test "$(<err)" = 'OK: Not_interactive'
echo 'OK: Not_interactive; stdout empty'

echo '+ script: terminal_probe.exe on a disposable tty, with child stdout captured'
case $(uname -s) in
  Darwin) script -q /dev/null sh -c "exec $bin/terminal_probe.exe >out" </dev/null >tty.log ;;
  Linux) script -qec "exec $bin/terminal_probe.exe >out" /dev/null </dev/null >tty.log ;;
  *) echo 'Need BSD or util-linux script(1)' >&2; exit 1 ;;
esac
test ! -s out
grep -Fq '"synthetic"' tty.log
grep -Fq 'OK: SIGINT, tty settings and sentinel restored' tty.log
echo 'OK: private display reached stderr only; SIGINT restored tty and sentinel'

#!/bin/zsh
# The quick checks: no accounts, no network, no window on the screen. They run in an empty home folder of their own. The
# program without its bundle keeps its settings under "Luar", not under the app's id; they are taken away at the end.
#
#   scripts/check.sh              builds (debug) and checks
#   scripts/check.sh --no-build   checks what is there
#   LUAR_BIN=<program> scripts/check.sh --no-build
cd "${0:A:h}/.." || exit 1
if [[ "$1" != "--no-build" ]]; then swift build || exit 1; fi
B=${${LUAR_BIN:-.build/debug/Luar}:A}; H=${B:h}
[[ -x $B ]] || { echo "nothing built at $B" >&2; exit 2; }
T=$(mktemp -d -t luar-check); T=${T:A}
N=${B:t}; HAD=0; defaults read $N >/dev/null 2>&1 && HAD=1
trap '(( HAD )) || { defaults delete $N; rm -f "$HOME/Library/Preferences/${N:?}.plist" } >/dev/null 2>&1; rm -rf "${T:?}"' EXIT
mkdir -p $T/home/Library/Preferences $T/support
bad=0
run() {
  local name=$1 log=$T/$1.log; shift
  local s=$SECONDS
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=$T/home CFFIXED_USER_HOME=$T/home TMPDIR=$T/ USER=$USER LANG=en_US.UTF-8 \
    MOCHI_LOOK=akari MOCHI_SUPPORT_DIR=$T/support MOCHI_CONTROL_SOCK=$T/c.sock "$@" > $log 2>&1 &
  local pid=$! n=0
  while kill -0 $pid 2>/dev/null; do sleep 0.5; (( ++n > 360 )) && { kill $pid; echo "took longer than three minutes" >> $log; }; done
  wait $pid; local r=$?
  if (( r == 0 )); then echo "ok      $name ($((SECONDS - s)) s)"
  else echo "FAILED  $name (exit $r)"; grep -aE '^ *(FAIL|not ok|✗)|"ok":false|Fatal|rror:' $log | head -20 | sed 's/^/          /'; tail -3 $log | sed 's/^/          /'; bad=$((bad + 1)); fi
}
run status-line     python3 scripts/status-line-test.py $H/mochi-status
run versions        $B --component-png news $T/news --check
run sidebar         $B --component-png akari-side check
run panes           $B --pane-check
run settings        $B --component-png settings $T/settings --check
run links           $B --term-selftest links
run undo-a-turn     $B --term-selftest turns
run files-change    $B --term-selftest repowatch
echo
(( bad == 0 )) && echo "All quick checks passed." || { echo "$bad failed."; exit 1; }

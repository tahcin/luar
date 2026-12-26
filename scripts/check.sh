#!/bin/zsh
# The quick checks: no accounts, no network, no window on the screen. They run in an empty home folder of their own. macOS
# keeps a program's settings under its name whatever home it is given, so they run a copy with a name of its own, and what it kept
# is taken away at the end.
#
#   scripts/check.sh              builds (debug) and checks
#   scripts/check.sh --no-build   checks what is there
#   scripts/check.sh --release-only   only reads the code through as the release build sees it (before a release build)
#   LUAR_BIN=<program> scripts/check.sh --no-build
cd "${0:A:h}/.." || exit 1
if [[ "$1" != "--no-build" && "$1" != "--release-only" ]]; then swift build || exit 1; fi
B=${${LUAR_BIN:-.build/debug/Luar}:A}; H=${B:h}
[[ -x $B || "$1" == "--release-only" ]] || { echo "nothing built at $B" >&2; exit 2; }
T=$(mktemp -d -t luar-check); T=${T:A}
N=LuarCheck$$
trap '{ defaults delete $N; rm -f "$HOME/Library/Preferences/${N:?}.plist" } >/dev/null 2>&1; rm -rf "${T:?}"' EXIT
if [[ -x $B ]]; then mkdir $T/bin; cp -c $B $T/bin/$N; cp -c $H/luar-ptyd $H/luar-status $T/bin/; B=$T/bin/$N H=$T/bin; fi
mkdir -p $T/home/Library/Preferences $T/support
bad=0
# The release has no DEBUG: a name that only the tests have, used outside `#if DEBUG`, compiles all day and stops the release
# build at the end. So the app's own files are read through as the release sees them, without building anything (`--release-only`:
# just this; LUAR_LEAN is the release without the parts only the pictures need).
release() {
  local app=(Sources/*/App.swift(N)) m r=0 lean s=$SECONDS; app=${app[1]:h}
  m=(.build/{debug,release,out/Products/Debug,out/Products/Release}/SwiftTerm.swiftmodule(N) .build/debug/Modules/SwiftTerm.swiftmodule(N))
  [[ -d $app && -n $m ]] || { echo "FAILED  release, read through (build once first)"; bad=$((bad + 1)); return }
  for lean in "" -DLUAR_LEAN; do
    nice -n 10 xcrun swiftc -typecheck -wmo -module-name ${app:t} -swift-version 5 -target arm64-apple-macos14.0 -sdk "$(xcrun --sdk macosx --show-sdk-path)" -DSWIFT_PACKAGE $lean -suppress-warnings \
      -I ${m[1]:h} $app/**/*.swift > $T/release.log 2>&1 || { r=1; echo "FAILED  release${lean:+, lean}, read through"; grep -a 'error:' $T/release.log | sort -u | head -12 | sed "s|$PWD/||; s/^/          /" }
  done
  (( r )) && bad=$((bad + 1)) || echo "ok      release, read through ($((SECONDS - s)) s)"
}
run() {
  local name=$1 log=$T/$1.log; shift
  local s=$SECONDS
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=$T/home CFFIXED_USER_HOME=$T/home TMPDIR=$T/ USER=$USER LANG=en_US.UTF-8 \
    LUAR_LOOK=paper LUAR_SUPPORT_DIR=$T/support LUAR_CONTROL_SOCK=$T/c.sock "$@" > $log 2>&1 &
  local pid=$! n=0
  while kill -0 $pid 2>/dev/null; do sleep 0.5; (( ++n > 360 )) && { kill $pid; echo "took longer than three minutes" >> $log; }; done
  wait $pid; local r=$?
  if (( r == 0 )); then echo "ok      $name ($((SECONDS - s)) s)"
  else echo "FAILED  $name (exit $r)"; grep -aE '^ *(FAIL|not ok|✗)|"ok":false|Fatal|rror:' $log | head -20 | sed 's/^/          /'; tail -3 $log | sed 's/^/          /'; bad=$((bad + 1)); fi
}
release
[[ "$1" == "--release-only" ]] && exit $bad
[[ -f scripts/old-names.py ]] && run old-names   python3 -I scripts/old-names.py   # (not in the public copy: it is looked through when it is made)
run status-line     python3 scripts/status-line-test.py $H/luar-status
run versions        $B --component-png news $T/news --check
run sidebar         $B --component-png side check
run panes           $B --pane-check
run settings        $B --component-png settings $T/settings --check
run links           $B --term-selftest links
run hooks           $B --term-selftest blocks-exec
run closing         $B --term-selftest closing
run closing-bare    $B --term-selftest closing-no-hooks
run undo-a-turn     $B --term-selftest turns
run files-change    $B --term-selftest repowatch
echo
(( bad == 0 )) && echo "All quick checks passed." || { echo "$bad failed."; exit 1; }

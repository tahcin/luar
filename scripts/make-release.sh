#!/bin/zsh
# Builds Luar and packs it for others. Publishes nothing.
#
#   scripts/make-release.sh          the app, Luar-<version>.dmg, its checksum and the release notes
#   scripts/make-release.sh --app    only the app
#   ... --bin <folder>               pack programs that are built already: a trial, and named so everywhere
#   ... --out <folder>               default .build/release-out
#   ... --no-try                     don't start a copy at the end
#   ... --expect <state>             stop unless scripts/source-state.sh says exactly this (the state another build was made of)
#   scripts/make-release.sh --only-try   only start a copy of the app that lies in the out folder, and quit it again
#
# Version and build number: the file VERSION (line 1 and 2). Everything else about the app's identity: Info.plist.
#
# Signing. With a "Developer ID Application" certificate in the keychain it signs with that, and has Apple check
# (notarise) the image when there is also a notarytool profile called "luar" (xcrun notarytool store-credentials luar).
# LUAR_SIGN_ID picks a certificate by name; otherwise it signs for this Mac only and says what that means.
set -e
setopt pipefail
cd "${0:A:h}/.."
HERE=$PWD
APPONLY=0 BIN="" OUT="$HERE/.build/release-out" TRY=1 ONLYTRY=0 EXPECT=""
while (( $# )); do
  case $1 in
    --app) APPONLY=1 ;;
    --bin) BIN=${2:A}; shift ;;
    --out) OUT=${2:A}; shift ;;
    --no-try) TRY=0 ;;
    --only-try) ONLYTRY=1 ;;
    --expect) EXPECT=$2; shift ;;
    *) echo "unknown: $1 (see the top of this file)" >&2; exit 2 ;;
  esac
  shift
done
say() { print -P "%B$1%b" }
stop() { echo "STOPPED: $1" >&2; exit 1; }
[[ -n $OUT && $OUT != / && $OUT != $HOME ]] || stop "not into \"$OUT\""

# The place it is developed in has private things around it. There, the public copy is made and checked first, and the
# release is built from a clone of that copy, in a folder whose name says nothing (paths end up inside programs).
if [[ -f scripts/public-copy.sh ]] && (( ! ONLYTRY )); then
  say "The public copy"
  STATE=$(scripts/source-state.sh)
  [[ -z $EXPECT || $EXPECT == $STATE ]] || stop "the source is $STATE now, not $EXPECT"
  LUAR_STATE=$STATE scripts/public-copy.sh "$HERE/.build/public/luar"
  [[ $(scripts/source-state.sh) == $STATE ]] || stop "somebody changed the source while it was copied; run this again"
  echo "source: $STATE"
  WORK=/private/tmp/luar-release
  # The place is open to every user of this Mac: take it only if it is ours alone.
  [[ -e $WORK ]] || mkdir -m 700 $WORK
  [[ -d $WORK && ! -L $WORK && $(stat -f '%u %Lp' $WORK) == "$(id -u) 700" ]] || stop "$WORK is there and not mine alone (owner and mode: $(stat -f '%Su %Lp' $WORK))"
  touch $WORK/.luar-release
  OLD=$WORK/before-$(date +%s); [[ -d $WORK/luar ]] && mv $WORK/luar $OLD
  git clone -q "$HERE/.build/public/luar" $WORK/luar
  # what was built last time saves most of the work; SwiftPM looks at the files' contents
  if [[ -d $OLD/.build ]]; then mv $OLD/.build $WORK/luar/.build; fi
  if [[ -d $OLD ]]; then rm -rf "${OLD:?}"; fi
  # Everything goes to a side folder first, and stays there only until it was found clean.
  NEW="$OUT/.unchecked"; mkdir -p "$NEW"
  ARGS=(--out "$NEW"); (( APPONLY )) && ARGS+=(--app); [[ -n $BIN ]] && ARGS+=(--bin "$BIN"); (( TRY )) || ARGS+=(--no-try)
  LUAR_SOURCE=$STATE $WORK/luar/scripts/make-release.sh $ARGS
  say "Private words in what came out"
  CLEAN=1; python3 -I scripts/public/check.py --app "$NEW" || CLEAN=0
  for f in "$NEW"/*.dmg(N); do   # the image as it opens: its window's settings and picture too
    M=$(mktemp -d /private/tmp/luar-look.XXXXXX); D=$(hdiutil attach -nobrowse -noautoopen -readonly -mountpoint $M "$f" 2>/dev/null | awk '/^\/dev/{print $1; exit}')
    if [[ -d $M/Luar.app ]]; then python3 -I scripts/public/check.py --app $M || CLEAN=0
    else print -u2 "The image could not be opened to look into it"; CLEAN=0; fi
    hdiutil detach -quiet $D 2>/dev/null; rmdir $M
  done
  if (( ! CLEAN )); then
    rm -rf "${NEW:?}"; stop "nothing was kept: the finished app has something private in it, or it couldn't be told"
  fi
  rsync -a --delete "$NEW/Luar.app/" "$OUT/Luar.app/"
  for f in "$NEW"/*(.N); do mv -f "$f" "$OUT/"; done
  rm -rf "${NEW:?}"
  say "In $OUT:"; ls "$OUT"
  exit 0
fi

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$2" 2>/dev/null }
PLIST=Info.plist; [[ -f scripts/luar/Info.plist ]] && PLIST=scripts/luar/Info.plist
VERSION=$(sed -n 1p VERSION) BUILD=$(sed -n 2p VERSION)
[[ $VERSION =~ '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$' && $BUILD =~ '^[0-9]+$' ]] || stop "VERSION should be a version and, on its second line, a number"
SHORT=${VERSION%%-*}
python3 -I scripts/history.py --check --dated || stop "every version says what it changed, and when (Resources/History.json)"
python3 -I scripts/history.py --write --check || stop "the changelog is another one"
ID=$(plist CFBundleIdentifier $PLIST) NAME=$(plist CFBundleName $PLIST) PROGRAM=$(plist CFBundleExecutable $PLIST)
[[ $NAME =~ '^[A-Za-z]+$' && -n $ID && -n $PROGRAM ]] || stop "Info.plist has no identity"
INCODE=$(sed -n 's/.*luarId *= *"\([^"]*\)".*/\1/p' Sources/*/AppIdentity.swift 2>/dev/null | head -1)
[[ $INCODE == $ID ]] || stop "the app's id is \"$ID\" in Info.plist and \"$INCODE\" in AppIdentity.swift"

STAGE=$(mktemp -d /private/tmp/luar-stage.XXXXXX); DEVICE="" COPY="" H="" HAD=1 BAD=0
tidy() {
  if [[ -n $COPY ]]; then kill $COPY 2>/dev/null; sleep 2; fi
  (( HAD )) || { defaults delete $TRIAL >/dev/null 2>&1; rm -f "$HOME/Library/Preferences/${TRIAL:?}.plist"; }
  [[ -n $H ]] && rm -rf "${H:?}"
  [[ -n $DEVICE ]] && hdiutil detach -quiet $DEVICE 2>/dev/null
  rm -rf "${STAGE:?}"
  [[ -f $STAGE.stamp ]] && mv $STAGE.stamp Sources/Luar/BuildStamp.swift
  return 0
}
trap tidy EXIT

if (( ! ONLYTRY )); then
GIVEN=$BIN DIRTY=$(git status --porcelain 2>/dev/null || echo "no git")
if [[ -z $BIN ]]; then
  say "Building $NAME $VERSION ($BUILD)"
  cp Sources/Luar/BuildStamp.swift $STAGE.stamp
  printf '/// When this copy was built; scripts/make-release.sh writes the time here. Built by hand it says so.\nlet buildStamp = "%s"\n' "$(TZ=UTC date '+%Y-%m-%d %H:%M') UTC" > Sources/Luar/BuildStamp.swift
  # The checks and sample pictures stay out of it.
  swift build -c release -Xswiftc -DMOCHI_LEAN
  BIN=$(swift build -c release -Xswiftc -DMOCHI_LEAN --show-bin-path)
fi
MAIN=$BIN/Luar; [[ -x $MAIN ]] || MAIN=$BIN/Mochi
for f in $MAIN $BIN/mochi-ptyd $BIN/mochi-status; do [[ -x $f ]] || stop "$f is not there"; done

# What wasn't built here from a clean copy of the source is a trial, and says so in its name, its notes and its version.
TRIAL_ONLY=""
[[ -n $GIVEN ]] && TRIAL_ONLY="packed from programs that were built somewhere else"
[[ -z $TRIAL_ONLY && -n $DIRTY ]] && TRIAL_ONLY="built from source that differs from its last commit"
FILE="$NAME-$VERSION"; [[ -n $TRIAL_ONLY ]] && FILE="$NAME-$VERSION-TRIAL"

say "The app"
APP="$STAGE/$NAME.app" C="$STAGE/$NAME.app/Contents"
mkdir -p $C/MacOS $C/Helpers $C/Resources
cp $MAIN $C/MacOS/$PROGRAM; cp $BIN/mochi-ptyd $C/Helpers/luar-ptyd; cp $BIN/mochi-status $C/Helpers/luar-status
strip -x $C/MacOS/$PROGRAM $C/Helpers/luar-ptyd $C/Helpers/luar-status
cp Info.plist $C/Info.plist
set_key() { /usr/libexec/PlistBuddy -c "Set :$1 $2" $C/Info.plist 2>/dev/null || /usr/libexec/PlistBuddy -c "Add :$1 string $2" $C/Info.plist }
set_key CFBundleShortVersionString $SHORT; set_key CFBundleVersion $BUILD; set_key LuarRelease $VERSION
[[ -n $TRIAL_ONLY ]] && set_key LuarTrial "$TRIAL_ONLY"
rsync -a --exclude 'AppIcon-*' --exclude .DS_Store Resources/ $C/Resources/
scripts/export-appicon.sh --icns $C/Resources/AppIcon.icns >/dev/null
cp LICENSE THIRD-PARTY.md PRIVACY.md scripts/allow-keep-awake.sh $C/Resources/
xattr -cr $APP

SIGN=${LUAR_SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)}
if [[ $SIGN == "Developer ID Application"* ]]; then HOW="developer id"; OPTS=(--options runtime --timestamp)
elif [[ -n $SIGN ]]; then HOW="local certificate"; OPTS=()
else SIGN="-"; HOW="ad hoc"; OPTS=(); fi
# What a hardened app has to ask for: voice input in a session, and nothing else.
cat > $STAGE/rights.plist <<'X'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.device.audio-input</key><true/></dict></plist>
X
codesign --force $OPTS --sign "$SIGN" --identifier $ID.ptyd --entitlements $STAGE/rights.plist $C/Helpers/luar-ptyd
codesign --force $OPTS --sign "$SIGN" --identifier $ID.status $C/Helpers/luar-status
codesign --force $OPTS --sign "$SIGN" --identifier $ID --entitlements $STAGE/rights.plist $APP
codesign --verify --strict --deep $APP
mkdir -p "$OUT"
rsync -a --delete $APP/ "${OUT:?}/${NAME:?}.app/"
echo "$OUT/$NAME.app  $(du -sh "$OUT/$NAME.app" | cut -f1 | tr -d ' '), $(lipo -archs $C/MacOS/$PROGRAM), macOS $(xcrun vtool -show-build $C/MacOS/$PROGRAM | awk '/minos/{print $2; exit}') or later, signed: $HOW"

if (( ! APPONLY )); then
  say "The disk image"
  DMG="$OUT/$FILE.dmg"
  xcrun swiftc -O scripts/dmg-art.swift -o $STAGE/dmg-art
  SIZE=$(( $(du -sm $APP | cut -f1) + 24 ))
  [[ -e /Volumes/$NAME ]] && stop "a disk called $NAME is mounted; eject it and try again"
  # Under its final name, because the picture is found by it, but not shown in Finder.
  hdiutil create -quiet -size ${SIZE}m -fs HFS+ -volname $NAME -type UDIF $STAGE/rw.dmg
  DEVICE=$(hdiutil attach -nobrowse -noautoopen -readwrite $STAGE/rw.dmg | awk '/^\/dev/{print $1; exit}')
  V=/Volumes/$NAME
  [[ -d $V ]] || stop "the image isn't at $V"
  ditto $APP "$V/$NAME.app"; ln -s /Applications "$V/Applications"
  mkdir "$V/.background"; $STAGE/dmg-art paint Resources/Art/papers.json "$V/.background/dawn.tiff" "Drag $NAME into Applications"
  $STAGE/dmg-art place "$V" .background/dawn.tiff "$NAME.app"
  sync; hdiutil detach -quiet $DEVICE; DEVICE=""
  hdiutil convert -quiet -ov $STAGE/rw.dmg -format ULFO -o "$DMG"
  if [[ $HOW == "developer id" ]]; then
    codesign --force --timestamp --sign "$SIGN" "$DMG"
    if xcrun notarytool history --keychain-profile luar >/dev/null 2>&1; then
      xcrun notarytool submit "$DMG" --keychain-profile luar --wait
      xcrun stapler staple "$DMG"; HOW="developer id, checked by Apple"
    else echo "Not sent to Apple: there is no notarytool profile called \"luar\"."; fi
  fi
  ( cd "$OUT" && shasum -a 256 "${DMG:t}" > "${DMG:t}.sha256" )

  # The notes: this version's part of the changelog, then how to install.
  {
    echo "# $NAME $VERSION"; echo
    [[ -n $TRIAL_ONLY ]] && echo "**TRIAL, not for anybody else:** $TRIAL_ONLY." && echo
    python3 -I scripts/history.py --notes | sed 's/](README/](..\/..\/blob\/main\/README/g'
    echo; echo "## Install"; echo
    echo "Open \`${DMG:t}\` and drag $NAME into Applications. It needs a Mac with Apple silicon, macOS $(plist LSMinimumSystemVersion Info.plist) or later, and Claude Code."; echo
    [[ $HOW == *Apple ]] || echo "Apple has not checked this beta, so macOS blocks it the first time. Try to open it once, then go to System Settings, Privacy & Security, and choose **Open Anyway** next to $NAME. The readme says more about this. Only do it if you trust where the file came from."
    echo; echo "Built $(TZ=UTC date '+%Y-%m-%d %H:%M') UTC, build $BUILD, from source \`${LUAR_SOURCE:-$(git rev-parse --short HEAD 2>/dev/null)}\`."
    echo; echo "SHA-256: \`$(cut -d' ' -f1 "$DMG.sha256")\`"
    echo; echo "$NAME is not made or endorsed by Anthropic."
  } > "$OUT/release-notes.md"

  say "Looking at what came out"
  ( cd "$OUT" && shasum -c "${DMG:t}.sha256" )
  hdiutil verify -quiet "$DMG" && echo "the image is whole"
  M=$STAGE/mnt; mkdir $M
  DEVICE=$(hdiutil attach -nobrowse -noautoopen -readonly -mountpoint $M "$DMG" | awk '/^\/dev/{print $1; exit}')
  codesign --verify --strict --deep "$M/$NAME.app" && echo "the app in it is signed and unchanged"
  codesign -dv "$M/$NAME.app" 2>&1 | grep -E '^(Identifier|Authority|TeamIdentifier|Signature)' || true
  [[ $(readlink $M/Applications) == /Applications ]] || stop "no link to Applications"
  $STAGE/dmg-art read $M/.DS_Store | sed 's/^/  /' | cut -c1-560
  spctl --assess --type execute "$M/$NAME.app" 2>/dev/null && echo "macOS would open it without a word" || echo "macOS will block the first opening (expected without Apple's check)"
fi

fi   # not only trying

if (( TRY )); then
  say "Trying it in an empty home folder, off screen"
  SRC="$OUT/$NAME.app"; (( APPONLY || ONLYTRY )) || SRC="$M/$NAME.app"
  # A short name: the path of a socket may not be long.
  H=$(mktemp -d /private/tmp/luar-try.XXXXXX); mkdir -p $H/home/Library/Preferences $H/s; ditto "$SRC" $H/$NAME.app
  # A test copy (--debug-control): its window opens far off every screen, it takes no keyboard and has folders of its own.
  # macOS keeps settings in the real home folder whatever it is told, so this copy goes by the id for rehearsals
  # (AppIdentity.swift): the same app in everything, with settings of its own, which are taken away afterwards.
  TRIAL=$ID.rehearsal; HAD=0; defaults read $TRIAL >/dev/null 2>&1 && HAD=1
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $TRIAL" $H/$NAME.app/Contents/Info.plist
  codesign --force --sign - --identifier $TRIAL $H/$NAME.app 2>/dev/null
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=$H/home CFFIXED_USER_HOME=$H/home TMPDIR=$H/ USER=$USER LANG=en_US.UTF-8 SHELL=/bin/zsh \
    MOCHI_SUPPORT_DIR=$H/s MOCHI_CONTROL_SOCK=$H/c.sock $H/$NAME.app/Contents/MacOS/$PROGRAM --debug-control --no-menu-bar --terminal-window > $H/out.log 2>&1 &
  COPY=$!
  ask() { printf "$1\n" | nc -U $H/c.sock }
  for i in {1..60}; do [[ -S $H/c.sock ]] && break; kill -0 $COPY 2>/dev/null || { cat $H/out.log; stop "it ended by itself"; }; sleep 0.5; done
  [[ -S $H/c.sock ]] || stop "it didn't answer in 30 seconds"
  sleep 3
  echo "it runs (pid $COPY), built $(ask version)"
  ask open >/dev/null; sleep 2
  ask "png $OUT/first-start.png" >/dev/null || true
  [[ -s "$OUT/first-start.png" ]] && echo "its first window: $OUT/first-start.png"
  # A real shell in it, held by the helper: it has to answer.
  ask "shell $H/home" >/dev/null
  for i in {1..20}; do sleep 0.5; TAB=$(ask tabs | awk '$1 == "*" {print $2} $1 != "*" {print $1}' | grep -v '^$' | head -1) || true; [[ -n $TAB ]] && break; done
  if [[ -n $TAB ]]; then
    sleep 2; print -r -- "send $TAB echo here-"'$((6*7))\n' | nc -U $H/c.sock >/dev/null; sleep 2
    ask "text $TAB" | grep -q "^here-42" && echo "a shell in it answers" || { BAD=1; echo "PROBLEM: the shell in it doesn't answer: $(ask "text $TAB" | tail -5)"; }
    ask tabs | sed 's/^/  /' | cut -c1-160
  else BAD=1; echo "PROBLEM: no shell opened: $(ask "shell $H/home") $(tail -3 $H/out.log)"; fi
  kill -TERM $COPY
  for i in {1..40}; do kill -0 $COPY 2>/dev/null || break; sleep 0.25; done
  kill -0 $COPY 2>/dev/null && stop "it didn't quit (pid $COPY)"
  COPY=""
  sleep 2
  LEFT=$(pgrep -f "^$H/$NAME.app/" || true)
  if [[ -z $LEFT ]]; then echo "it quit, and so did its helper"; else echo "still running: $LEFT; ending these"; kill ${=LEFT}; fi
  echo "it wrote: $(cd $H && find home s -type f | grep -v '/Caches/' | head -20 | tr '\n' ' ')"
  if (( BAD )); then stop "the trial found a problem (above)"; fi
fi

(( ONLYTRY )) && exit 0
echo; say "$FILE is ready in $OUT"
[[ -n $TRIAL_ONLY ]] && echo "A TRIAL: $TRIAL_ONLY. Don't publish it."
[[ $HOW == "ad hoc" ]] && echo "Signed ad hoc: it runs, but macOS blocks the first opening on other Macs and asks for permissions again after every update."
[[ $HOW == "local certificate" ]] && echo "Signed with \"$SIGN\", a certificate only this Mac knows: macOS blocks the first opening on other Macs."
exit 0

#!/bin/zsh
# Lets the app switch the Mac's sleep off and on without a password: a sudo rule for this user and exactly two commands,
# `pmset -a disablesleep 0` and `… 1`. macOS asks for the password once. Does nothing when a rule like that works already.
#
#   allow-keep-awake.sh                 checks, and installs /etc/sudoers.d/<name> if it has to
#   allow-keep-awake.sh --remove        takes that file away again
#   allow-keep-awake.sh --rehearse DIR  runs the root part on a made-up /etc in DIR, as this user
#
# No file waits anywhere while the password question is open: root gets the rule's text itself, inside the command that
# is being allowed, writes it in a folder only root can write to, checks it there and renames it into place.
set -e
NAME=luar APP=Luar
ME=$(/usr/bin/id -un)
[[ $ME =~ '^[A-Za-z0-9_][A-Za-z0-9_.-]*$' ]] || { echo "This user name can't stand in a sudo rule: keep awake stays off." >&2; exit 1 }
RULE="$ME ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"

# What root runs. $1: the folder of sudoers (/private/etc), $2: the rule, $3: the file's name.
AS_ROOT='set -e; umask 077; PATH=/usr/bin:/bin:/usr/sbin:/sbin
grep -Eq "^[#@]includedir /(private/)?etc/sudoers.d" "$1/sudoers"
t=$(mktemp "$1/sudoers.d/.new.XXXXXX")   # sudo passes over names with a dot in them
trap "rm -f \"$t\"" EXIT
printf "%s\n" "$2" > "$t"
[ "$(cat "$t")" = "$2" ] && [ "$(stat -f %u "$t")" = "$(id -u)" ] && [ ! -L "$t" ]
visudo -cf "$t" >/dev/null
[ "$(id -u)" != 0 ] || chown root:wheel "$t"
chmod 0440 "$t"
old=""; if [ -e "$1/sudoers.d/$3" ]; then old=$(mktemp "$1/sudoers.d/.old.XXXXXX"); cp -p "$1/sudoers.d/$3" "$old"; fi
mv -f "$t" "$1/sudoers.d/$3"
if ! visudo -cf "$1/sudoers" >/dev/null; then
  if [ -n "$old" ]; then mv -f "$old" "$1/sudoers.d/$3"; else rm -f "$1/sudoers.d/$3"; fi; exit 1
fi
[ -z "$old" ] || rm -f "$old"'

if [[ $1 == --rehearse ]]; then /bin/sh -c "$AS_ROOT" sh "${2:?}" "$RULE" $NAME; exit; fi
if [[ $1 == --remove ]]; then
  /usr/bin/osascript -e "do shell script \"/bin/rm -f /private/etc/sudoers.d/$NAME\" with prompt \"$APP needs your password once to take its keep-awake rule away.\" with administrator privileges" >/dev/null
  exit
fi
[[ -z $1 ]] || { echo "Unknown: $1" >&2; exit 2 }

# -k: a password typed for something else a moment ago doesn't count.
works() { sudo -k -n -l /usr/bin/pmset -a disablesleep 1 >/dev/null 2>&1 && sudo -k -n -l /usr/bin/pmset -a disablesleep 0 >/dev/null 2>&1 }
works && exit 0
echo "macOS will ask for your password once, to install /etc/sudoers.d/$NAME"
/usr/bin/osascript - "$AS_ROOT" "$RULE" $NAME $APP <<'APPLESCRIPT'
on run argv
    do shell script "/bin/sh -c " & quoted form of (item 1 of argv) & " sh /private/etc " & quoted form of (item 2 of argv) & " " & quoted form of (item 3 of argv) ¬
        with prompt (item 4 of argv) & " needs your password once so it can keep your Mac awake with the lid closed." with administrator privileges
end run
APPLESCRIPT

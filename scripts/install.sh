#!/bin/zsh
# Builds and installs the app, its login item and the system blocker.
# Asks for an administrator password only when the blocker is new or changed.
set -euo pipefail
cd "${0:A:h}/.."
./scripts/build-app.sh

ID=com.abhi.selfcontrol-limits
APP="/Applications/SelfControl Limits.app"
AGENT="$HOME/Library/LaunchAgents/$ID.plist"
BLOCKER="/Library/PrivilegedHelperTools/$ID.blocker"
DAEMON="/Library/LaunchDaemons/$ID.blocker.plist"
REQUEST="$HOME/Library/Application Support/SelfControlLimits/block-request.json"

sum_of() { shasum -a 256 "$1" | cut -d' ' -f1 }

# launchd_plist <file> <label> <program> [arguments...]
launchd_plist() {
  local file=$1 label=$2; shift 2
  rm -f "$file"
  plutil -create xml1 "$file"
  plutil -insert Label -string "$label" "$file"
  plutil -insert ProgramArguments -array "$file"
  for argument in "$@"; do plutil -insert ProgramArguments -string "$argument" -append "$file"; done
  plutil -insert RunAtLoad -bool true "$file"
  plutil -insert KeepAlive -bool true "$file"
}

launchd_plist build/blocker.plist "$ID.blocker" "$BLOCKER" "$REQUEST" /etc/hosts "/Library/Application Support/SelfControlLimits"
plutil -insert StandardOutPath -string /Library/Logs/SelfControlLimits.log build/blocker.plist
if ! cmp -s .build/release/LimitsBlocker "$BLOCKER" || ! cmp -s build/blocker.plist "$DAEMON" \
   || ! launchctl print "system/$ID.blocker" >/dev/null 2>&1; then
  # The commands are passed as text, and the files are checked after copying, so nothing can be swapped
  # while the password prompt is open.
  osascript - "$(cat <<ROOT
set -e
mkdir -p /Library/PrivilegedHelperTools
install -o root -g wheel -m 755 ${(qq)PWD}/.build/release/LimitsBlocker '$BLOCKER.new'
install -o root -g wheel -m 644 ${(qq)PWD}/build/blocker.plist '$DAEMON.new'
if ! printf '%s\n' '$(sum_of .build/release/LimitsBlocker)  $BLOCKER.new' '$(sum_of build/blocker.plist)  $DAEMON.new' | shasum -a 256 -c -; then
  rm -f '$BLOCKER.new' '$DAEMON.new'
  exit 1
fi
mv -f '$BLOCKER.new' '$BLOCKER'
mv -f '$DAEMON.new' '$DAEMON'
launchctl bootout system/$ID.blocker 2>/dev/null || true
for try in 1 2 3 4 5; do launchctl bootstrap system '$DAEMON' && exit 0; sleep 1; done
exit 1
ROOT
)" <<'AS'
on run {rootCommands}
  do shell script rootCommands with prompt "SelfControl Limits needs your password to install its site blocker." with administrator privileges
end run
AS
  echo "Installed the blocker"
fi

STAGED="/Applications/.SelfControl Limits.new.app"
rm -rf "$STAGED"
mv build/SelfControlLimits.app "$STAGED"
launchctl bootout "gui/$UID/$ID" 2>/dev/null || true
pkill -x SelfControlLimits || true
while pgrep -xq SelfControlLimits; do sleep 0.2; done
rm -rf "$APP"
mv "$STAGED" "$APP"
mkdir -p "$HOME/Library/LaunchAgents"
launchd_plist "$AGENT" "$ID" "$APP/Contents/MacOS/SelfControlLimits"
for try in 1 2 3 4 5; do launchctl bootstrap "gui/$UID" "$AGENT" && break; sleep 1; done
launchctl print "gui/$UID/$ID" >/dev/null || { echo "The app is installed but did not start"; exit 1 }
echo "Installed $APP"

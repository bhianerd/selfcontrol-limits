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
if ! cmp -s .build/release/LimitsBlocker "$BLOCKER" || ! cmp -s build/blocker.plist "$DAEMON"; then
  cat > build/install-blocker.sh <<ROOT
set -e
mkdir -p /Library/PrivilegedHelperTools
rm -f '$BLOCKER'
install -o root -g wheel -m 755 '$PWD/.build/release/LimitsBlocker' '$BLOCKER'
install -o root -g wheel -m 644 '$PWD/build/blocker.plist' '$DAEMON'
launchctl bootout system/$ID.blocker 2>/dev/null || true
for try in 1 2 3 4 5; do launchctl bootstrap system '$DAEMON' && exit 0; sleep 1; done
exit 1
ROOT
  osascript - "$PWD/build/install-blocker.sh" <<'AS'
on run {rootScript}
  do shell script "/bin/sh " & quoted form of rootScript with prompt "SelfControl Limits needs your password once to install its site blocker." with administrator privileges
end run
AS
  echo "Installed the blocker"
fi

launchctl bootout "gui/$UID/$ID" 2>/dev/null || true
pkill -x SelfControlLimits || true
while pgrep -xq SelfControlLimits; do sleep 0.2; done
rm -rf "$APP"
mv build/SelfControlLimits.app "$APP"
mkdir -p "$HOME/Library/LaunchAgents"
launchd_plist "$AGENT" "$ID" "$APP/Contents/MacOS/SelfControlLimits"
for try in 1 2 3 4 5; do launchctl bootstrap "gui/$UID" "$AGENT" && break; sleep 1; done
echo "Installed $APP"

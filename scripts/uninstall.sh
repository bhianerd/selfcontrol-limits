#!/bin/zsh
# Removes the app, its login item and the system blocker. Your limits and log are kept.
set -euo pipefail
ID=com.abhi.selfcontrol-limits
# The blocker is stopped before the check, so a block cannot start in between.
osascript - "$(cat <<ROOT
DAEMON=/Library/LaunchDaemons/$ID.blocker.plist
launchctl bootout system/$ID.blocker 2>/dev/null
sleep 1
# The blocker saves a block before it writes /etc/hosts, so its saved end time counts too.
# It is in seconds since 2001, the format Swift's JSONEncoder uses for dates.
STATE='/Library/Application Support/SelfControlLimits/blocked.json'
UNTIL=\$(plutil -extract until raw -o - "\$STATE" 2>/dev/null || echo 0)
UNTIL=\${UNTIL%.*}
case "\$UNTIL" in ''|*[!0-9-]*) UNTIL=0 ;; esac
if grep -q 'BEGIN SELFCONTROL LIMITS BLOCK' /etc/hosts || [ "\$UNTIL" -gt \$((\$(date +%s) - 978307200)) ]; then
  for try in 1 2 3 4 5; do launchctl bootstrap system "\$DAEMON" && break; sleep 1; done
  echo 'A block is running until midnight. Try again after that.' >&2
  exit 1
fi
rm -f /Library/PrivilegedHelperTools/$ID.blocker "\$DAEMON"
rm -rf '/Library/Application Support/SelfControlLimits'
ROOT
)" <<'AS'
on run {rootCommands}
  do shell script rootCommands with prompt "SelfControl Limits needs your password to remove its site blocker." with administrator privileges
end run
AS
launchctl bootout "gui/$UID/$ID" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$ID.plist"
rm -rf "/Applications/SelfControl Limits.app"
echo "Removed"

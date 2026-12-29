#!/bin/zsh
# Removes the app, its login item and the system blocker. Your limits and log are kept.
set -euo pipefail
ID=com.abhi.selfcontrol-limits
if grep -q "BEGIN SELFCONTROL LIMITS BLOCK" /etc/hosts; then
  echo "A block is running until midnight. Try again after that."
  exit 1
fi
osascript -e "do shell script \"launchctl bootout system/$ID.blocker; rm -f /Library/PrivilegedHelperTools/$ID.blocker /Library/LaunchDaemons/$ID.blocker.plist; rm -rf '/Library/Application Support/SelfControlLimits'\" with administrator privileges"
rm -f "$HOME/Library/LaunchAgents/$ID.plist"
launchctl bootout "gui/$UID/$ID" 2>/dev/null || true
rm -rf "/Applications/SelfControl Limits.app"
echo "Removed"

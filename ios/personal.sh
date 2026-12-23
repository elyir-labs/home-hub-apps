#!/bin/sh
# Points the Personal build at a free Apple Account's Personal Team, so Xcode can put the app on a phone
# without the Apple Developer Program. Pass a team ID, or let it find the Personal Team Xcode signed in to.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
team=${1:-}
if [ -z "$team" ]; then
  team=$(defaults export com.apple.dt.Xcode - 2>/dev/null | python3 -c '
import plistlib, sys
prefs = plistlib.loads(sys.stdin.buffer.read())
for key in ("IDEProvisioningTeamByIdentifier", "IDEProvisioningTeams"):
    for teams in prefs.get(key, {}).values():
        for t in teams:
            if t.get("isFreeProvisioningTeam"):
                print(t["teamID"]); sys.exit()
' || true)
fi
if [ -z "$team" ]; then
  echo "No Personal Team found. Add your Apple Account in Xcode > Settings > Accounts, then run this again," >&2
  echo "or pass the team ID: ios/personal.sh ABCDE12345" >&2
  exit 1
fi
printf 'DEVELOPMENT_TEAM = %s\n' "$team" > "$here/Personal/Team.xcconfig"
echo "Personal build will sign with team $team. In Xcode choose the \"Houses Personal\" scheme and your phone, then Run."

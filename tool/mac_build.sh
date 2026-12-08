#!/bin/bash
# Run on the Mac from the project folder:  ./tool/mac_build.sh
# Builds the iOS app, saves everything it prints to mac-build.log, and pushes
# that log to the "mac-logs" branch on GitHub so it can be read from the
# Windows machine. The main branch is not touched.
set -u
cd "$(dirname "$0")/.."

log=mac-build.log
{
  echo "=== $(date) ==="
  sw_vers
  xcodebuild -version
  flutter --version
  echo "pod: $(pod --version 2>&1)"
  echo "=== git ==="
  git log --oneline -1
  git status --short
  echo "=== flutter pub get ==="
  flutter pub get
  echo "=== flutter build ios ==="
  flutter build ios --no-codesign "$@"
  echo "=== exit code: $? ==="
} 2>&1 | tee "$log"

# Publish the log on its own branch, without disturbing the working folder.
tmp=$(mktemp -d)
git worktree add -q --detach "$tmp" 2>/dev/null || { echo "Could not prepare the log branch"; exit 1; }
(
  cd "$tmp"
  git checkout -q --orphan mac-logs
  git rm -rfq . 2>/dev/null
  cp "$OLDPWD/$log" .
  git add "$log"
  git commit -qm "Mac build log $(date '+%Y-%m-%d %H:%M')"
  git push -qf origin mac-logs
) && echo "Log pushed to the mac-logs branch." || echo "Could not push the log; it is still in $log"
git worktree remove --force "$tmp" 2>/dev/null
git branch -Dq mac-logs 2>/dev/null

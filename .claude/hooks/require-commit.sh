#!/bin/sh
# Stop / TaskCompleted hook: every task ends in a commit. While the working tree is dirty,
# exit 2 blocks the stop (or the task completion) and tells Claude to commit first.
input=$(cat)
# Already blocked once this turn (e.g. the commit was declined): let it stop instead of looping.
[ "$(printf '%s' "$input" | jq -r '.stop_hook_active // false')" = true ] && exit 0
cd "$(printf '%s' "$input" | jq -r '.cwd // empty')" 2>/dev/null || cd "${CLAUDE_PROJECT_DIR:-.}" || exit 0
dirty=$(git status --porcelain 2>/dev/null) || exit 0 # not a git repo
[ -z "$dirty" ] && exit 0
printf 'Uncommitted changes. Each task must end in a git commit: review the diff, stage only files this task changed, and commit with a descriptive message before finishing.\n%s\n' \
  "$(printf '%s\n' "$dirty" | head -20)" >&2
exit 2

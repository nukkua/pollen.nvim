#!/usr/bin/env bash
# Commits each fix in its own worktree, pushes its branch and opens the PR.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
wt=/home/nkjda/projects/nvim/pollen.nvim/.claude/worktrees
while IFS='|' read -r n id title; do
  d=$wt/agent-$id
  [ ! -f "$here/$n-extra.patch" ] || git -C "$d" apply "$here/$n-extra.patch"
  git -C "$d" commit -qam "$title"
  git -C "$d" push origin "HEAD:refs/heads/10wh/$n"
  (cd "$d" && gh pr create --base main --head "10wh/$n" --title "$title" --body-file "$here/$n.md")
done <<'L'
1-head|ab9a67dc156af62c1|perf: do not wait for a body on HEAD
2-run-all|a0e5ea4c9ae24eb55|perf: render only the visible response of :Pollen all
3-undo|a2f4c7fb773323111|perf: keep old bodies out of the response undo history
4-expect|aa8539cd9780bad34|perf: wait 50 ms, not 1 s, for a 100-continue
5-hidden-views|a1fdcd52cc1bc82f9|perf: format the body only in views that show it
6-body-buffer|a61be417ec9b88426|perf: keep the body buffer when switching views
7-jq|a7fe39e4f71a4b21c|perf: run the jq filter in the background
L

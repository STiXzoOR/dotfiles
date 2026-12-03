#!/bin/bash
#
# WorktreeRemove hook: the pair of worktree-create.sh.
#
# Claude Code runs it when a worktree session ends with "remove", or when it
# removes a clean worktree on its own. It never deletes the branch of a
# hook-created worktree, so this does: worktree-<name> goes only when it is
# merged (`git branch -d`), and a branch carrying unmerged commits stays.
#
# Contract: JSON on stdin with `worktree_path`; a non-zero exit fails the
# removal if the directory is still there. Subagent worktrees are never passed
# here -- Claude Code keeps them.

set -uo pipefail
# Appended, not prepended: the caller's PATH wins, these only fill the gaps.
export PATH="$PATH:$HOME/.local/share/mise/shims:/opt/homebrew/bin"

die() { echo "worktree-remove: $*" >&2; exit 1; }

input=$(cat)
if command -v jq >/dev/null 2>&1; then
  path=$(printf '%s' "$input" | jq -r '.worktree_path // empty')
else
  path=$(printf '%s' "$input" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("worktree_path") or "")')
fi
[ -n "$path" ] || die "no worktree_path in the hook input"
[ -e "$path" ] || exit 0

branch=$(git -C "$path" branch --show-current 2>/dev/null)
common=$(git -C "$path" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) ||
  die "$path is not a git worktree"

git -C "$common" worktree remove --force "$path" >&2 || die "git worktree remove failed for $path"

# Only the hook's own throwaway worktree-* branches. A branch under a repo's own
# prefix is real work: worktree-sweep.sh retires it once its PR has merged.
case "$branch" in
  worktree-*) git -C "$common" branch -d "$branch" >&2 2>/dev/null ||
    echo "worktree-remove: kept $branch, it has unmerged commits" >&2 ;;
esac
exit 0

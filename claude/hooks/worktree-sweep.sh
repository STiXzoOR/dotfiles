#!/bin/bash
#
# Retire the worktrees of merged pull requests: the worktree, its local branch
# and its branch on origin.
#
#   worktree-sweep.sh [--dry-run] [--skip <path>] <repo>
#   worktree-sweep.sh [--dry-run] --only <worktree> [<repo>]
#   worktree-sweep.sh --session        (SessionStart hook: JSON with cwd on stdin)
#
# Opt-in per repo, in the repo's own (uncommitted) git config:
#   git config dotfiles.worktreeSweep true
# A repo without it is left alone and GitHub is never asked about it.
#
# A linked worktree goes only when every one of these holds:
#   - its branch starts with the repo's prefix (dotfiles.worktreeBranchPrefix,
#     default worktree-), so a branch someone else named is never touched;
#   - it is not locked, not detached, and has no uncommitted or untracked files;
#   - GitHub has a merged PR from that branch into the branch it started from
#     (recorded by worktree-create.sh as branch.<b>.dotfilesBase, else
#     dotfiles.worktreeBase, else origin's default branch);
#   - that PR's head is exactly the branch's current commit, so nothing was
#     committed after the merge.
# A squash merge leaves the branch looking unmerged to git, which is why the
# PR, not `git branch --merged`, is the evidence.
#
# --only retires just that worktree, under the same conditions, so the session
# that owns it can clean up as soon as its PR merges instead of leaving it for
# the next session. The repo defaults to the worktree's own, so it runs from
# inside the worktree. When a condition fails it keeps everything, says which
# one on stderr and exits 1.
#
# --session never prints to stdout (SessionStart stdout becomes model context),
# spares the worktree the session runs in, and sweeps in the background so the
# session does not wait on GitHub. WORKTREE_SWEEP_FOREGROUND=1 keeps it inline.

set -uo pipefail
# Appended, not prepended: the caller's PATH wins, these only fill the gaps.
export PATH="$PATH:$HOME/.local/share/mise/shims:/opt/homebrew/bin"

log_file="${XDG_STATE_HOME:-$HOME/.local/state}/worktree-sweep.log"

json_field() { # json_field <key> -- a top-level string from stdin JSON
  if command -v jq >/dev/null 2>&1; then
    jq -r --arg k "$1" '.[$k] // empty'
  else
    /usr/bin/python3 -c 'import json,sys; v=json.load(sys.stdin).get(sys.argv[1]); print(v if isinstance(v,str) else "")' "$1"
  fi
}

main_root() { # main_root <dir> -- the main checkout of the repo <dir> is in
  local common
  common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  git -C "$common/.." rev-parse --show-toplevel 2>/dev/null || dirname "$common"
}

opted_in() { [ "$(git -C "$1" config --bool --get dotfiles.worktreeSweep 2>/dev/null)" = true ]; }

# merged_pr <root> <branch> <base> <head> -- the number of a merged PR from
# <branch> into <base> whose head is <head>, or nothing.
merged_pr() {
  local json
  json=$(cd "$1" && gh pr list --head "$2" --state merged --json number,baseRefName,headRefOid,mergedAt --limit 20 2>/dev/null) || return 0
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$json" | jq -r --arg b "$3" --arg h "$4" \
      'map(select(.baseRefName == $b and .headRefOid == $h)) | first | .number // empty' 2>/dev/null
  else
    printf '%s' "$json" | /usr/bin/python3 -c '
import json,sys
for pr in json.load(sys.stdin):
    if pr.get("baseRefName")==sys.argv[1] and pr.get("headRefOid")==sys.argv[2]:
        print(pr["number"]); break' "$3" "$4" 2>/dev/null
  fi
}

base_of() { # base_of <root> <branch>
  local b
  b=$(git -C "$1" config --get "branch.$2.dotfilesBase" 2>/dev/null) ||
    b=$(git -C "$1" config --get dotfiles.worktreeBase 2>/dev/null) ||
    b=$(git -C "$1" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)
  printf '%s' "${b#origin/}"
}

retire() { # retire <root> <path> <branch> <base> <pr>
  local root=$1 path=$2 branch=$3 base=$4 pr=$5
  if [ "$dry_run" -eq 1 ]; then
    echo "would remove $path (branch $branch, PR #$pr merged into $base)"
    return 0
  fi
  git -C "$root" worktree remove "$path" >&2 || { echo "worktree-sweep: could not remove $path" >&2; return 1; }
  git -C "$root" branch -D "$branch" >&2 2>/dev/null || echo "worktree-sweep: could not delete local $branch" >&2
  if git -C "$root" ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1; then
    git -C "$root" push --quiet origin --delete "$branch" >&2 ||
      echo "worktree-sweep: could not delete origin/$branch" >&2
  fi
  echo "removed $path (branch $branch, PR #$pr merged into $base)"
}

sweep() { # sweep <root>
  local root=$1 prefix line path="" head="" branch="" locked=0 detached=0 first=1
  opted_in "$root" || { reason="the repo has not opted in (git config dotfiles.worktreeSweep true)"; return 0; }
  command -v gh >/dev/null 2>&1 || { reason="gh not found"; echo "worktree-sweep: gh not found, nothing swept" >&2; return 0; }
  prefix=$(git -C "$root" config --get dotfiles.worktreeBranchPrefix 2>/dev/null) || prefix=worktree-

  consider() {
    local base pr
    [ "$first" -eq 1 ] && { first=0; return 0; }   # the main checkout
    [ -n "$path" ] || return 0
    if [ -n "$only" ]; then
      [ "$(cd "$path" 2>/dev/null && pwd -P)" = "$only" ] || return 0
      found=1
    fi
    # Each reason is reported only in --only mode; the full sweep stays quiet.
    [ "$locked" -eq 0 ] || { reason="it is locked"; return 0; }
    [ "$detached" -eq 0 ] && [ -n "$branch" ] || { reason="it has no branch checked out"; return 0; }
    case "$branch" in "$prefix"*) ;; *) reason="branch $branch is outside the prefix $prefix"; return 0 ;; esac
    [ -n "$skip" ] && [ "$path" = "$skip" ] && return 0
    [ -d "$path" ] || { reason="it is missing"; return 0; }
    [ -z "$(git -C "$path" status --porcelain 2>/dev/null)" ] || { reason="it has uncommitted or untracked files"; return 0; }
    base=$(base_of "$root" "$branch")
    [ -n "$base" ] || { reason="the branch it started from is unknown"; return 0; }
    pr=$(merged_pr "$root" "$branch" "$base" "$head")
    [ -n "$pr" ] || { reason="no merged PR from $branch into $base at ${head:0:9}"; return 0; }
    retire "$root" "$path" "$branch" "$base" "$pr" && retired=1
  }

  while IFS= read -r line; do
    case "$line" in
      "worktree "*) path=${line#worktree }; head=""; branch=""; locked=0; detached=0 ;;
      "HEAD "*) head=${line#HEAD } ;;
      "branch refs/heads/"*) branch=${line#branch refs/heads/} ;;
      detached) detached=1 ;;
      locked*) locked=1 ;;
      "") consider; path="" ;;
    esac
  done < <(git -C "$root" worktree list --porcelain 2>/dev/null; echo)
  return 0
}

dry_run=0
skip=""
only=""
session=0
found=0
retired=0
reason=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=1 ;;
    --skip) shift; skip=${1:-} ;;
    --only) shift; only=${1:-} ;;
    --session) session=1 ;;
    -*) echo "worktree-sweep: unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
  shift
done

if [ "$session" -eq 1 ]; then
  cwd=$(json_field cwd 2>/dev/null)
  [ -n "$cwd" ] || exit 0
  root=$(main_root "$cwd") || exit 0
  opted_in "$root" || exit 0
  here=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)
  if [ "${WORKTREE_SWEEP_FOREGROUND:-}" = 1 ]; then
    skip=$here
    sweep "$root" >/dev/null 2>&1
  else
    mkdir -p "$(dirname "$log_file")"
    nohup bash "$0" --skip "$here" "$root" >>"$log_file" 2>&1 </dev/null &
  fi
  exit 0
fi

usage() { echo "usage: worktree-sweep.sh [--dry-run] [--skip <path>] <repo> | [--dry-run] --only <worktree> [<repo>]" >&2; exit 2; }
if [ -n "$only" ]; then
  only=$(cd "$only" 2>/dev/null && pwd -P) || { echo "worktree-sweep: no such worktree directory" >&2; exit 1; }
  [ $# -le 1 ] || usage
  set -- "${1:-$only}"
fi
[ $# -eq 1 ] || usage
root=$(main_root "$1") || { echo "worktree-sweep: $1 is not inside a git repository" >&2; exit 1; }
sweep "$root"
if [ -n "$only" ] && [ "$retired" -ne 1 ]; then
  [ "$found" -eq 1 ] || [ -n "$reason" ] || reason="it is not a linked worktree of $root"
  echo "worktree-sweep: kept $only: $reason" >&2
  exit 1
fi

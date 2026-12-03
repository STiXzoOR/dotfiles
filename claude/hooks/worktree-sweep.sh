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
#     committed after the merge;
#   - nobody is still working in it: no running process has its working
#     directory inside it (a terminal, a dev server, an agent's shell), no
#     Claude Code or Codex session worked in it during the quiet period, and
#     git saw no commit, checkout or reset in it during that period. The quiet
#     period is dotfiles.worktreeSweepQuietHours, 24 by default.
# A squash merge leaves the branch looking unmerged to git, which is why the
# PR, not `git branch --merged`, is the evidence.
#
# --only retires just that worktree, under the same conditions except the
# in-use ones (its own session is what is using it), so the session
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

# in_use <worktree> <quiet minutes> -- why someone may still be working in it, or nothing
in_use() {
  local wt=$1 mins=$2 real lsof_bin gitdir hits
  real=$(cd "$wt" 2>/dev/null && pwd -P) || return 0
  lsof_bin=/usr/sbin/lsof
  [ -x "$lsof_bin" ] || lsof_bin=$(command -v lsof 2>/dev/null)
  if [ -n "$lsof_bin" ] && "$lsof_bin" -a -d cwd -Fn 2>/dev/null |
    awk -v r="n$real" '$0 == r || index($0, r "/") == 1 { f = 1 } END { exit !f }'; then
    echo "a running process is working in it"
    return 0
  fi
  [ "$mins" -gt 0 ] || return 0
  gitdir=$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null)
  if [ -n "$gitdir" ] && [ -n "$(find "$gitdir/logs/HEAD" -mmin "-$mins" 2>/dev/null)" ]; then
    echo "git activity in it in the last $((mins / 60))h"
    return 0
  fi
  # Both tools write "cwd":"<dir>" into their session transcripts.
  hits=$(find "$HOME/.claude/projects" "$HOME/.codex/sessions" -name '*.jsonl' -mmin "-$mins" -print0 2>/dev/null |
    xargs -0 grep -lF -e "\"cwd\":\"$real\"" -e "\"cwd\":\"$real/" -e "\"cwd\":\"$wt\"" -e "\"cwd\":\"$wt/" 2>/dev/null)
  if [ -n "$hits" ]; then
    echo "a Claude Code or Codex session worked in it in the last $((mins / 60))h"
  fi
  return 0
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
  quiet=$(git -C "$root" config --get dotfiles.worktreeSweepQuietHours 2>/dev/null) || quiet=24
  case "$quiet" in "" | *[!0-9]*) quiet=24 ;; esac

  # keep <reason>: --only reports it at the end; --dry-run reports it now.
  keep() {
    reason=$1
    [ "$dry_run" -eq 1 ] && [ -z "$only" ] && echo "would keep $path: $1"
    return 0
  }

  consider() {
    local base pr why
    [ "$first" -eq 1 ] && { first=0; return 0; }   # the main checkout
    [ -n "$path" ] || return 0
    if [ -n "$only" ]; then
      [ "$(cd "$path" 2>/dev/null && pwd -P)" = "$only" ] || return 0
      found=1
    fi
    [ "$locked" -eq 0 ] || { keep "it is locked"; return 0; }
    [ "$detached" -eq 0 ] && [ -n "$branch" ] || { keep "it has no branch checked out"; return 0; }
    case "$branch" in "$prefix"*) ;; *) keep "branch $branch is outside the prefix $prefix"; return 0 ;; esac
    [ -n "$skip" ] && [ "$path" = "$skip" ] && return 0
    [ -d "$path" ] || { keep "it is missing"; return 0; }
    [ -z "$(git -C "$path" status --porcelain 2>/dev/null)" ] || { keep "it has uncommitted or untracked files"; return 0; }
    if [ -z "$only" ]; then
      why=$(in_use "$path" $((quiet * 60)))
      [ -z "$why" ] || { keep "in use: $why"; return 0; }
    fi
    base=$(base_of "$root" "$branch")
    [ -n "$base" ] || { keep "the branch it started from is unknown"; return 0; }
    pr=$(merged_pr "$root" "$branch" "$base" "$head")
    [ -n "$pr" ] || { keep "no merged PR from $branch into $base at ${head:0:9}"; return 0; }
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

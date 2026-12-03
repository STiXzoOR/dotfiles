#!/bin/bash
#
# WorktreeCreate hook: make Claude Code's worktrees with git twig.
#
# Claude Code calls this instead of its own `git worktree add` for EnterWorktree
# (which the superpowers using-git-worktrees skill uses), `claude --worktree`,
# subagents with isolation: worktree and background sessions. Twig makes an
# ordinary linked worktree, but on APFS the checkout is a copy-on-write clone,
# so a 30 GB repo costs seconds and almost no disk.
#
# Contract (code.claude.com/docs/en/hooks): JSON on stdin with `cwd` and
# `name`; the worktree's absolute path is the last line on stdout; any non-zero
# exit aborts the creation. Everything else goes to stderr.
#
# With this hook set, Claude Code no longer picks the branch, the base or the
# gitignored files to copy, so this script does what it would have done:
#   - branch worktree-<name> (or the repo's own prefix, see below), in
#     <repo>/.claude/worktrees/<name>, or in
#     <repo>/.worktrees/<name> when the repo already keeps a gitignored
#     .worktrees/ (the superpowers convention, used by some repos here);
#   - base: the repo's configured base branch, else the remote's default
#     branch, fetched first, unless worktree.baseRef is "head" in the settings;
#   - copy the gitignored files that .worktreeinclude names.
# If git twig is missing it uses stock `git worktree add`, so creating a
# worktree never breaks because of Twig.
#
# Runs under /bin/bash 3.2 with whatever PATH Claude Code was started with,
# which for the desktop app has neither Homebrew nor the mise shims.

set -uo pipefail
# Appended, not prepended: the caller's PATH wins, these only fill the gaps.
export PATH="$PATH:$HOME/.local/share/mise/shims:/opt/homebrew/bin"

die() { echo "worktree-create: $*" >&2; exit 1; }

input=$(cat)

# json_get <key> -- a top-level string from the hook input.
json_get() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$input" | jq -r --arg k "$1" '.[$k] // empty'
  else
    printf '%s' "$input" | /usr/bin/python3 -c 'import json,sys; v=json.load(sys.stdin).get(sys.argv[1]); print(v if isinstance(v,str) else "")' "$1"
  fi
}

name=$(json_get name)
cwd=$(json_get cwd)
[ -n "$cwd" ] || cwd=$PWD

# The name becomes a path component and a branch name: no slashes, no dots at
# the start, nothing a shell or git would read specially.
case "$name" in
  "" | .* | *[!A-Za-z0-9._-]*) die "refusing worktree name '$name'" ;;
esac

# The main checkout, even when Claude Code runs inside a linked worktree.
common=$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) ||
  die "$cwd is not inside a git repository"
root=$(git -C "$common/.." rev-parse --show-toplevel 2>/dev/null) || root=$(dirname "$common")

if [ -d "$root/.worktrees" ] && git -C "$root" check-ignore -q .worktrees/x 2>/dev/null; then
  path="$root/.worktrees/$name"
else
  path="$root/.claude/worktrees/$name"
fi
# Per-repo conventions live in the repo's own (uncommitted) git config, so
# nothing about a particular project has to be written down here:
#   dotfiles.worktreeBranchPrefix  branch prefix instead of worktree-  (e.g. feat/)
#   dotfiles.worktreeBase          branch on origin to start from     (e.g. dev)
prefix=$(git -C "$root" config --get dotfiles.worktreeBranchPrefix 2>/dev/null) || prefix=worktree-
branch="$prefix$name"
git -C "$root" check-ref-format --branch "$branch" >/dev/null 2>&1 || die "'$branch' is not a valid branch name"

# Resuming a named worktree: hand back the one that is already there.
if [ -e "$path/.git" ]; then
  echo "$path"
  exit 0
fi
[ -e "$path" ] && die "$path exists and is not a worktree"

base_ref() {
  local f v=""
  for f in "$root/.claude/settings.local.json" "$root/.claude/settings.json" "$HOME/.claude/settings.json"; do
    [ -f "$f" ] || continue
    if command -v jq >/dev/null 2>&1; then
      v=$(jq -r '.worktree.baseRef // empty' "$f" 2>/dev/null)
    fi
    [ -n "$v" ] && break
  done
  printf '%s' "${v:-fresh}"
}

# base: what to branch from; base_name: the branch a PR should merge back into,
# recorded on the new branch for worktree-sweep.sh.
base=HEAD
base_name=$(git -C "$root" branch --show-current 2>/dev/null)
configured=$(git -C "$root" config --get dotfiles.worktreeBase 2>/dev/null)
if [ -n "$configured" ]; then
  git -C "$root" fetch --quiet origin "$configured" >&2 2>/dev/null || true
  if git -C "$root" rev-parse -q --verify "refs/remotes/origin/$configured" >/dev/null; then
    base="origin/$configured"
  else
    base=$configured
  fi
  base_name=$configured
elif [ "$(base_ref)" != head ]; then
  remote_head=$(git -C "$root" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)
  if [ -n "$remote_head" ]; then
    # Best effort: offline or without credentials, branch from what is there.
    git -C "$root" fetch --quiet origin "${remote_head#origin/}" >&2 2>/dev/null || true
    base=$remote_head
    base_name=${remote_head#origin/}
  fi
fi

mkdir -p "$(dirname "$path")" || die "cannot create $(dirname "$path")"

# A branch that already exists (a story picked up again) is checked out as it
# is; only a new branch gets -b and a base.
if git -C "$root" rev-parse -q --verify "refs/heads/$branch" >/dev/null; then
  set -- "$path" "$branch"
else
  set -- -b "$branch" "$path" "$base"
  [ -n "$base_name" ] && git -C "$root" config "branch.$branch.dotfilesBase" "$base_name"
fi

created=0
if command -v git-twig >/dev/null 2>&1; then
  if git -C "$root" twig new "$@" >&2; then
    created=1
  else
    # A half-made checkout is not something to build on; leave it for a human.
    [ -e "$path" ] && die "git twig new failed and left $path behind"
    echo "worktree-create: git twig new failed, using git worktree add" >&2
  fi
fi
if [ "$created" -eq 0 ]; then
  git -C "$root" worktree add "$@" >&2 || die "git worktree add failed"
fi

# .worktreeinclude: untracked files its patterns match that are also gitignored.
# Per-file check-ignore rather than comm -z, which BSD comm lacks.
if [ -f "$root/.worktreeinclude" ]; then
  git -C "$root" ls-files --others --ignored --exclude-from="$root/.worktreeinclude" -z 2>/dev/null |
    while IFS= read -r -d '' f; do
      git -C "$root" check-ignore -q -- "$f" 2>/dev/null || continue
      mkdir -p "$path/$(dirname "$f")" || continue
      cp -cp "$root/$f" "$path/$f" 2>/dev/null || cp -p "$root/$f" "$path/$f" ||
        echo "worktree-create: could not copy $f" >&2
    done
fi

echo "$path"

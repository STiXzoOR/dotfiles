# Worktrees

Every worktree Claude Code creates goes through git twig: the `WorktreeCreate`
hook (`~/.claude/hooks/worktree-create.sh`) makes it a copy-on-write clone on
APFS. That covers `EnterWorktree`, `claude --worktree`, subagents with
`isolation: worktree` and background sessions.

- To get an isolated workspace, use `EnterWorktree`, as the superpowers
  `using-git-worktrees` skill says. Do not run `git twig new` or
  `git worktree add` yourself for that: the result is the same Twig checkout,
  but Claude Code cannot see it, switch into it or clean it up.
- Before choosing the worktree name, run
  `git config --get dotfiles.worktreeNameFormat`. If it prints a format, the
  name must follow it, and the format wins over any other naming habit. When a
  piece it needs is unknown (a ticket or story id, say), ask; do not invent it.
- The hook takes the branch prefix (`dotfiles.worktreeBranchPrefix`, default
  `worktree-`) and the base branch (`dotfiles.worktreeBase`, default the
  remote's default branch) from the repo's own git config. It uses
  `<repo>/.worktrees/` when the repo keeps a gitignored one, otherwise
  `<repo>/.claude/worktrees/`. A branch that already exists is checked out.
- In a repo with `dotfiles.worktreeSweep` set, a worktree whose PR has merged
  into its base is retired with its local and remote branch by
  `~/.claude/hooks/worktree-sweep.sh`, and only that script retires them.
  Never delete those worktrees or branches by hand (`git worktree remove`,
  `git branch -D`, `git push --delete`).
- Clean up your own worktree in the same session, as soon as its PR is merged
  (you merged it, or `gh pr view --json state` says `MERGED`). Do not leave it
  for the next session:
  1. If you entered it with `EnterWorktree`, leave it with `ExitWorktree`,
     action `keep`. Never use action `remove` here: it force-removes the
     worktree and leaves the branch behind.
  2. Run `bash ~/.claude/hooks/worktree-sweep.sh --only <worktree path>`. If
     the session started inside the worktree, run it from there and then `cd`
     to the main checkout.
  3. The script removes the worktree and both branches only when the worktree
     is clean and the merged PR's head is its current commit. Otherwise it
     keeps everything and says why: report that and stop, do not force it.
- Any other merged worktree is retired at a later session start in that repo,
  but never while someone may still be working in it: a process running in
  it, a Claude Code or Codex session that worked in it, or git activity in it
  within the quiet period (`dotfiles.worktreeSweepQuietHours`, default 24)
  keeps it. `worktree-sweep.sh --dry-run <repo>` shows why each one stays.
- Use the `git-twig` skill and `git twig` directly only for what the hook does
  not cover: a worktree outside a Claude Code session, `git twig list`,
  `adopt`, `move`, `lock`, `prune` or `repair`. Ask before removing, moving or
  pruning a worktree you did not create.
- Dependencies are not shared between worktrees. Install them in the new
  checkout (for example `pnpm install`); never symlink or copy `node_modules`
  or another writable dependency folder across worktrees.

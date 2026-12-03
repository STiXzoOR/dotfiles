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
  into its base is removed at the next session start, with its local and
  remote branch (`~/.claude/hooks/worktree-sweep.sh`). Never delete those
  branches or worktrees by hand to tidy up; that is the sweep's job.
- Use the `git-twig` skill and `git twig` directly only for what the hook does
  not cover: a worktree outside a Claude Code session, `git twig list`,
  `adopt`, `move`, `lock`, `prune` or `repair`. Ask before removing, moving or
  pruning a worktree you did not create.
- Dependencies are not shared between worktrees. Install them in the new
  checkout (for example `pnpm install`); never symlink or copy `node_modules`
  or another writable dependency folder across worktrees.

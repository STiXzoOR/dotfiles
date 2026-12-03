# Worktrees

Every worktree Claude Code creates goes through git twig: the `WorktreeCreate`
hook (`~/.claude/hooks/worktree-create.sh`) makes it a copy-on-write clone on
APFS. That covers `EnterWorktree`, `claude --worktree`, subagents with
`isolation: worktree` and background sessions.

- To get an isolated workspace, use `EnterWorktree`, as the superpowers
  `using-git-worktrees` skill says. Do not run `git twig new` or
  `git worktree add` yourself for that: the result is the same Twig checkout,
  but Claude Code cannot see it, switch into it or clean it up.
- The hook names the branch `worktree-<name>` and branches from the remote's
  default branch. It uses `<repo>/.worktrees/` when the repo already keeps a
  gitignored one, otherwise `<repo>/.claude/worktrees/`.
- Use the `git-twig` skill and `git twig` directly only for what the hook does
  not cover: a worktree outside a Claude Code session, `git twig list`,
  `adopt`, `move`, `lock`, `prune` or `repair`. Ask before removing, moving or
  pruning a worktree you did not create.
- Dependencies are not shared between worktrees. Install them in the new
  checkout (for example `pnpm install`); never symlink or copy `node_modules`
  or another writable dependency folder across worktrees.

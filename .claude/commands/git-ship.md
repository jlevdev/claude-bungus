---
allowed-tools: Bash(git status:*), Bash(git diff:*), Bash(git branch:*), Bash(git checkout:*), Bash(git add:*), Bash(git commit:*), Bash(git push:*), Bash(git log:*), Bash(git merge-base:*), Bash(git ls-files:*), Bash(gh pr create:*), Bash(gh pr view:*), Bash(gh issue view:*), Read, Skill, AskUserQuestion
description: Commit, push, and open a PR in one step, running code-review first if this branch hasn't had one
---

## Context
- Current branch: !`git branch --show-current`
- Git status: !`git status`
- Staged and unstaged changes: !`git diff HEAD 2>&1 || true`

## When to use
Use this instead of running `/git-branch`, `/git-commit` (agent-only, see below), and `/git-pr` separately when a ticket is done and ready to ship in one motion. For incremental commits during development, a plain `git commit` is enough; don't open a PR before the ticket is actually done.

## Steps

1. If the current branch is `main` (or the repository's default branch), create a feature branch first, following the `/git-branch` naming conventions. If the branch type/slug isn't obvious from context, ask.
2. **Resolve the ticket, if any.** Parse an issue number out of the branch name (`feat/<N>-<slug>` / `fix/<N>-<slug>`). A `chore/` branch with no number has no ticket; that's fine.
3. **Review.** If `implement` already ran `code-review` on this branch in this session and nothing has changed since, skip this step. Otherwise (work built by hand, via `implement-and-tutor`, or changed after review), call the Skill tool with `code-review`, using the merge-base with the default branch as the fixed point. Present its findings and ask the user which to fix before shipping; fix those, and carry the rest forward to the report in step 7.
4. Stage and commit following `git-commit`'s conventions (conventional commit format, ticket reference, its safety checks: never stage `.env`/secrets, flag unrelated changes). `git-commit` is agent-only (`user-invocable: false`), so this and `implement` are the only places that follow it; you never type it directly.
5. Push the branch: `git push -u origin <branch>`.
6. Open a PR with `/git-pr`, writing the body with the `pr` skill and ending it with `Closes #N` for the ticket from step 2, so merging the PR closes the issue.
7. Report the PR URL, plus any review findings the user chose not to fix in step 3.

## Safety
- Never push directly to `main`/`master`: always via a branch and PR. The `git-safety.sh` hook already blocks this at the tool-call level; if it fires, that's a signal to branch properly, not a bug to route around (e.g. by force-pushing or a refspec trick).
- Confirm with the user before force-pushing under any circumstance.
- If `scan-commit-diff.sh` blocks the commit step, resolve that before continuing; do not skip straight to push.
- Make sure the full test suite passes before pushing.

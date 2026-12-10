---
allowed-tools: Bash(git fetch:*), Bash(git branch:*), Bash(git worktree:*), Bash(git remote:*), Bash(git log:*), Bash(gh pr list:*), Read
description: Delete local branches and worktrees whose remote branch has been deleted
---

## Context
- Branches and their upstream tracking state: !`git branch -vv`
- Worktrees: !`git worktree list`
- Current branch: !`git branch --show-current`
- Default branch: !`git remote show origin 2>/dev/null | grep 'HEAD branch' | awk '{print $NF}'`

Tickets need no closing out here: a PR whose body says `Closes #N` closes the issue when it merges.

## Steps
1. Run `git fetch --prune` to update remote-tracking branches.
2. From the `git branch -vv` output (re-run it after the prune), identify every local branch marked `: gone]`.
3. For each gone branch, **before deleting anything**, check that it actually merged: a gone remote alone doesn't distinguish a merge from an abandoned branch. `gh pr list --state merged --head <branch> --json number,url`. No merged PR → hold it back for confirmation (see Safety).
4. For each gone branch not held back: if it's checked out in a worktree (see the list above), remove the worktree first: `git worktree remove <path>`.
5. Delete the branch: `git branch -D <name>`.
6. Report: branches removed, with their merged PR URLs, and any branches held back pending confirmation. If nothing was gone, say so explicitly: that's a good result, not a no-op to apologize for.

## Safety
- Never delete the current branch or the repository's default branch (`main`/`master`), even if it somehow shows as gone.
- If more than 5 branches would be deleted at once, list them and confirm with the user before deleting any. Also list, separately, any branch step 3 couldn't confirm as merged: deleting those needs the same explicit confirmation regardless of the 5-branch threshold, since "gone but unmerged" risks losing an abandoned branch's only copy.
- This only touches branches whose *remote* is already gone. It never deletes a remote branch or force-pushes anything.

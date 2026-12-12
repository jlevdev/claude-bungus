---
name: pr-create
description: Open a pull request for the current branch, with its body written by the pr skill, then report the link and merge danger. Use when the user wants a PR opened, or when pr-watch finds the branch has no PR.
---

Opens a PR for work that is already committed and pushed, reports it, and stops. Watching it for feedback is `pr-watch`'s job.

## 1. Check the branch is ready

Every check below must pass. If any fails, report each failing one with the command that would fix it, and stop: getting the branch ready is the user's call.

- **Not the default branch.** `gh repo view --json defaultBranchRef -q .defaultBranchRef.name` gives the base.
- **Committed.** `git status --porcelain --untracked-files=no` is empty. Name any untracked files in the report without failing on them.
- **Pushed and in sync.** The branch has an upstream (`git rev-parse --abbrev-ref @{u}`). After `git fetch`, `git rev-parse @{u}` equals `git rev-parse HEAD`: the body is written from local `HEAD`, so the PR must contain exactly that, no more (someone else's push) and no less.
- **Ahead of the base.** `git rev-list --count origin/<base>..HEAD` is at least 1.
- **No PR yet.** `gh pr list --head <branch> --state open --json url` is empty. If a PR exists, report its link and stop.

## 2. Gather

- Commits: `git log --oneline origin/<base>..HEAD`. Diff: `git diff origin/<base>...HEAD`.
- Ticket: a number in the branch name (`feat/<N>-<slug>`, `fix/<N>-<slug>`). Read it with `gh issue view <N>`.

## 3. Write

- **Title:** a conventional commit, `<type>(<scope>): <description>`, matching the style of `git log`.
- **Body:** call the Skill tool with `pr` and follow its template, every section filled. End with `Closes #<N>` when there is a ticket, so merging closes it.

Write the body to a file in the scratchpad.

## 4. Open

Bind the title through a quoted heredoc: it often borrows ticket wording, which is untrusted, and a `"`, `` ` `` or `$()` inline could change the command.

```bash
title=$(cat <<'EOF'
<title>
EOF
)
gh pr create --base <base> --head <branch> --title "$title" --body-file <file>
```

## 5. Report

Give the PR link, then the merge-danger warning, built from the body's Merge Danger section:

> ⚠️ **Merge danger:** <one-way | two-way> door · **Blast radius:** <word>
> <the ramifications, in a sentence or two>

Then stop. When `pr-watch` called this skill, hand back to it instead.

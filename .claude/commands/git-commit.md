---
allowed-tools: Bash(git status:*), Bash(git diff:*), Bash(git add:*), Bash(git commit:*), Bash(git log:*), Bash(git branch:*)
description: Stage and commit changes using a conventional commit message
user-invocable: false
---

> Agent-only: hidden from the `/` menu on purpose — `/git-ship` and `implement` follow these conventions internally when they commit. This avoids confusing it with `/git-ship`, which is the actual "ticket is done, ship it" command; typing a commit message by hand for a WIP change is still just `git commit`.

## Context
- Current git status: !`git status`
- Staged and unstaged changes: !`git diff HEAD 2>&1 || true`
- Current branch: !`git branch --show-current`
- Recent commits (match this repo's style and ticket-ref conventions): !`git log --oneline -10 2>&1 || true`

## Conventional commit format
`<type>(<scope>): <short description>`

**Types:** `feat`, `fix`, `refactor`, `test`, `docs`, `chore`, `perf`, `ci`
**Scope:** the area of the codebase affected (e.g., `auth`, `map`, `api`, `ui`)
**Description:** imperative mood, under 72 characters, no period at the end

Examples:
- `feat(auth): add JWT refresh token flow [#3]`
- `fix(map): correct off-by-one in zoom level calculation [#12]`
- `test(travel): add edge cases for zero-distance journeys`

## Steps
1. From the context above, identify what changed and the commit type.
2. If the user did not specify which files to stage, ask — or confirm "everything" if they say so.
3. Reference the ticket issue number in the message when applicable (append `[#N]`).
4. Add a commit body if the change needs more context beyond the subject line.
5. Stage the specified files and commit. Never use `--no-verify`.

## Safety checks
- Never stage `.env` files, secrets, credentials, or large binaries.
- If unrelated changes are mixed in, flag them and ask whether to split into multiple commits.
- Warn if the diff is unexpectedly large for the stated ticket scope.
- The `scan-commit-diff.sh` hook blocks the commit itself if the staged diff matches a known-dangerous pattern (hardcoded secrets, eval/exec on dynamic input, disabled TLS verification, etc.). It re-scans the same diff on every retry, so a reworded commit message never satisfies it — fix the flagged lines for a real issue, or, for a verified false positive, extend `_is_exempt_file()` in `scan-commit-diff.sh`. Treat that as a last resort, not a routine escape hatch: it exempts the *entire file* from *every* pattern, not just the one that fired, so it can hide a genuinely dangerous later addition to that same file. Only add one with the user's explicit sign-off on that specific file, and say so in the commit.
- If the hook only *warns* (the command went through with a "may commit unstaged changes" message), it couldn't tell whether the command commits unstaged files. If it does, check the flagged lines before moving on; if the match came from unrelated text, ignore it.

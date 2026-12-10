---
name: review-tests
description: This skill should be used when the user asks to validate, chaos-test, or mutation-test the tests for work currently in review (open PRs) — e.g. "chaos monkey the tests in review", "mutation-test the tests on this PR", "run review-tests" — or says "/review-tests".
argument-hint: "[PR number]"
allowed-tools: [Read, Edit, Bash, Write, Glob, Grep]
version: 2.1.0
---

# Chaos Monkey Mode

> **Goal:** verify that tests for work currently in review (an open PR) are robust enough to catch regressions.

## Hard boundaries — read before doing anything

**IN BOUNDS:**
- Source files changed by the PR under review

**OUT OF BOUNDS — never touch these:**
- OS files, system configs, package manager files
- CI/CD configuration (`.github/`, `.gitlab-ci.yml`, etc.)
- Environment files (`.env`, `.env.local`, etc.)
- Any code entirely unrelated to the features under review
- Node modules, build artifacts, lock files

**No changes are committed.** Every mutation must be reverted before this session ends. If anything goes wrong and a clean revert isn't possible, stop and report to the user immediately.

Before mutating anything, capture a baseline: `git stash create` (or `git diff` if there's nothing to stash) over the files about to be touched, without applying it — this records what was already there, including any uncommitted work-in-progress, distinct from what this session is about to change. Revert each mutation against that baseline, not just "undo the last edit," so an interrupted session doesn't leave pre-existing uncommitted changes tangled up with mutation leftovers.

## Process

### 1. Baseline
- Pick the PR: the number the user passed, else the open PR for the current branch (`gh pr view --json number`), else list open PRs (`gh pr list --json number,title,headRefName`) and ask. Read what it implemented from its body and the issues it closes (`gh pr view <N> --json body,closingIssuesReferences,files`, then `gh issue view` each), and note which files it touched. Run against that PR's branch checked out locally.
- Run the full test suite. If tests are already failing, **stop here** and report the failures — do not proceed with mutations until the baseline is green.

### 2. Mutate and observe
For each relevant code path, apply one mutation at a time:
- Flip a boolean or comparison operator (`===` → `!==`, `>` → `<`)
- Off-by-one on a loop bound, index, or count
- Remove a guard clause, null check, or early return
- Return a wrong value (empty array, `null`, `0`, wrong type)
- Skip a side effect (comment out a function call)
- Swap two similar values or arguments

After each mutation:
1. Run only the tests relevant to the mutated code.
2. Record the result.
3. **Revert the mutation immediately.**

### 3. Record findings
Write results to `test-reviews/test-review-YYYY-MM-DD.md`:

```markdown
# Test Review — YYYY-MM-DD

## Tickets in Scope
- #N: [title]
- #M: [title]

## Summary
X mutations applied. Y caught by tests (✅). Z not caught (❌).

## Coverage Gaps
| File | Approx. line | Mutation applied | Test that should have caught it | Result |
|------|-------------|-----------------|-------------------------------|--------|
| src/foo.ts | ~42 | flipped `===` to `!==` in credential check | login rejects invalid password | ❌ passed |

## Recommendations
- [ ] Add test: [describe the missing scenario precisely]
- [ ] Add test: ...

## Mutations That Were Caught ✅
(brief list — confirms what coverage is working)
```

### 4. Verify clean state
After all mutations, run the full test suite one final time to confirm everything is green and all mutations were reverted.

If no gaps are found, note that explicitly — it is a good result worth recording.

## Note for future projects
Once a stack is chosen, prefer wiring in a real mutation-testing engine (Stryker for JS/TS, mutmut/cosmic-ray for Python, PIT for JVM) over hand-mutating code, and have this skill interpret its report instead. A stack-specific runner script would live in a `scripts/` directory alongside this file.

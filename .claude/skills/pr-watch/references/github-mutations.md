# GitHub mutations for pr-watch

Command shapes for replying to and closing out feedback. `<skill-dir>` is this skill's base directory.

**Bind every reply body to a variable through a quoted heredoc**, then pass it as `-f body="$reply_body"`. Replies quote reviewer text, which is untrusted: inline, a `"`, `` ` `` or `$()` in it could change the command.

```bash
reply_body=$(cat <<'EOF'
<reply text>
EOF
)
```

## Reply in a review thread

```bash
gh api graphql -f query='
  mutation($threadId: ID!, $body: String!) {
    addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: $threadId, body: $body}) {
      comment { url }
    }
  }' -f threadId="<thread id>" -f body="$reply_body"
```

## Reply to a top-level comment

Use `addComment`, not `gh pr comment`: it returns the new comment's ID, which must be marked decided too, or the next fetch surfaces your own reply as new feedback.

```bash
gh api graphql -f query='
  mutation($subjectId: ID!, $body: String!) {
    addComment(input: {subjectId: $subjectId, body: $body}) {
      commentEdge { node { id } }
    }
  }' -f subjectId="$(gh pr view <pr-number> --json id --jq .id)" -f body="$reply_body"
```

Start the body with a quote of the comment it answers, since top-level comments don't thread.

## Resolve a review thread

```bash
gh api graphql -f query='
  mutation($threadId: ID!) {
    resolveReviewThread(input: {threadId: $threadId}) { thread { isResolved } }
  }' -f threadId="<thread id>"
```

## Local bookkeeping

After closing out an item, record it so later fetches skip it. Top-level comments have no GitHub-side resolve; this mark is their whole close-out (mark your reply's ID as well).

```bash
<skill-dir>/scripts/find-open-issues.sh <pr-number> <owner> <repo> <state-file> mark thread <thread id>
<skill-dir>/scripts/find-open-issues.sh <pr-number> <owner> <repo> <state-file> mark comment <comment id>
<skill-dir>/scripts/find-open-issues.sh <pr-number> <owner> <repo> <state-file> mark blocking <key>
```

#!/bin/bash
# Scans the staged diff for known-dangerous code patterns before allowing a
# `git commit` to proceed. Registered as a PreToolUse hook on the Bash
# matcher, unconditionally -- scoping to actual `git commit` commands is done
# below, internally, rather than via the dispatcher's "if" field. The "if"
# field ("Bash(git commit:*)") looked like the right tool for this, but its
# permission-rule matcher false-positives on any Bash command containing
# brace-expansion syntax (e.g. the init skill's own `mkdir -p a/{b,c}`),
# regardless of the actual pattern -- confirmed via minimal repro outside
# this repo, not specific to this hook or to plugin-sourced hooks. See
# HANDOFF.md for the repro. Self-scoping here removes the dependency on that
# matcher entirely. Pattern list lives in lib/dangerous-code-patterns.txt.
#
# This is the deterministic first layer only -- pattern matching, not a
# multi-file data-flow trace (that requires actual reasoning, not grep, so
# it can't live in a hook the way this can). When this hook blocks, the
# message asks Claude to reason about the flagged lines itself -- call
# sites, trust boundaries, whether the match is exploitable -- before
# retrying the commit. That keeps the judgment call with the model, where it
# belongs, while still guaranteeing the check actually happens rather than
# depending on the model to remember to look.
#
# Note this hook only ever inspects the diff, never the commit message --
# there is no "explain the false positive and retry" path, because nothing
# about retrying changes what gets scanned. A genuine false positive is
# handled via the exemption list below, not by wording the commit
# differently.
#
# Best-effort, not a scanner: only lines *added* by this diff are checked (a
# line being removed or untouched context isn't this commit's problem), and
# a multi-line statement can slip past a single-line regex.
#
# Fail closed, not open: an environment failure here (can't resolve the
# project dir, pattern file missing, git itself errors) must not look
# identical to "nothing to scan" -- that's the same bug git-safety.sh's
# bare-push fix exists to prevent (see its comment on "Fail closed, not
# open"), and this hook had it in three places until this fix.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATTERNS_FILE="$SCRIPT_DIR/lib/dangerous-code-patterns.txt"

INPUT=$(cat)
COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty')

# Self-scope: only a real `git commit` invocation is this hook's concern.
# Read above for why this can't be left to the dispatcher's "if" field alone.
# Anchored to command-start position (start of string, or right after a
# command separator/subshell opener) rather than a bare substring match --
# an earlier version of this check matched "git commit" anywhere in the
# command, including inside quoted text like `printf '%s\n' 'git commit'`,
# which prints that string rather than running it. Found via CodeRabbit's
# review of PR #10.
if ! echo "$COMMAND" | grep -qE '(^|[;&|]+|\$\(|`)[[:space:]]*git[[:space:]]+commit\b'; then
  exit 0
fi

# Scan the repo the commit will actually run in, not just the session's
# project dir. $CLAUDE_PROJECT_DIR is fixed at session start, so a session
# started in a parent folder (or one that added the repo with /add-dir)
# used to have every commit blocked: `git diff` ran outside any repo. The
# hook input's `cwd` is the shell's real working directory; a leading
# `cd <dir> &&` moves it once more before the commit runs.
#
# Only that one leading shape is followed. Any other cd/pushd/popd before
# the commit (a second cd, `cd a; cd b`, a subshell) could make this scan
# one repo while the commit lands in another, so it fails closed instead.
BASE_DIR=$(echo "$INPUT" | jq -r '.cwd // empty')
BASE_DIR="${BASE_DIR:-$CLAUDE_PROJECT_DIR}"
PRE_COMMIT=$(echo "$INPUT" | jq -r '.tool_input.command // "" | (capture("^(?<pre>[\\s\\S]*?)\\bgit\\s+commit\\b") // {pre: ""}) | .pre')
LEADING_CD=$(printf '%s' "$PRE_COMMIT" | jq -Rrs '(capture("^\\s*cd\\s+(\"(?<a>[^\"]*)\"|'"'"'(?<b>[^'"'"']*)'"'"'|(?<c>[^\\s;&|\"'"'"']+))\\s*&&\\s*$") // {}) | .a // .b // .c // empty')
_block_unfollowable_cd() {
  echo "Blocked: can't verify this commit is safe -- the 'cd $LEADING_CD' before the commit $1, so the shell could land somewhere other than the directory this hook would scan. Run the cd as its own command first, then commit." >&2
  exit 2
}
if [[ -n "$LEADING_CD" ]]; then
  # The hook reads the target as literal text; the shell expands it. Any
  # character the shell would reinterpret (variables, command substitution,
  # escapes, globs, history, ~user, redirections) could make the two
  # disagree -- e.g. a clean repo containing a directory literally named
  # '$X' while $X points at a dirty one. An allowlist, not a denylist: only
  # characters with no meaning to the shell are followed; anything else
  # fails closed. A leading ~ or ~/ is the one expansion handled below.
  # Spaces can only arrive from a quoted target (the unquoted capture
  # excludes whitespace), where they're literal.
  CD_REST="$LEADING_CD"
  case "$CD_REST" in
    "~" | "~/"*) CD_REST="${CD_REST#\~}" ;;
  esac
  if [[ ! "$CD_REST" =~ ^[A-Za-z0-9._/+@:,=\ -]*$ ]]; then
    _block_unfollowable_cd "contains characters the shell may reinterpret"
  fi
  case "$LEADING_CD" in
    "~") LEADING_CD="$HOME" ;;
    "~/"*) LEADING_CD="$HOME/${LEADING_CD#\~/}" ;;
    /* | ./* | ../* | . | ..) ;;
    # A bare relative name (`cd repo`) is resolved through $CDPATH, which
    # lives in the session's shell, not in this hook's environment.
    *) _block_unfollowable_cd "is a bare relative path, which \$CDPATH can redirect (use ./$LEADING_CD or an absolute path)" ;;
  esac
  [[ "$LEADING_CD" == /* ]] || LEADING_CD="$BASE_DIR/$LEADING_CD"
  BASE_DIR="$LEADING_CD"
elif printf '%s' "$PRE_COMMIT" | grep -qE '(^|[^[:alnum:]_-])(cd|pushd|popd)([[:space:]]|$)'; then
  echo "Blocked: can't verify this commit is safe -- the command changes directory before committing in a way this hook can't follow (only a single leading 'cd <dir> &&' is supported). Run the cd as its own command first, then commit." >&2
  exit 2
fi

if ! cd "$BASE_DIR" 2>/dev/null; then
  echo "Blocked: can't verify this commit is safe -- couldn't enter the commit's directory ('$BASE_DIR'). Refusing to allow an unscanned commit; resolve the error and retry." >&2
  exit 2
fi
# Diff paths are repo-root-relative; the per-file `git diff -- "$file"`
# below needs to run from the root to resolve them, not from a subdir.
if ! REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || ! cd "$REPO_ROOT" 2>/dev/null; then
  echo "Blocked: can't verify this commit is safe -- '$BASE_DIR' isn't inside a git repository this hook can scan. Refusing to allow an unscanned commit; resolve the error and retry." >&2
  exit 2
fi

if [[ ! -f "$PATTERNS_FILE" ]]; then
  echo "Blocked: can't verify this commit is safe -- the dangerous-code pattern file is missing (expected at '$PATTERNS_FILE'). Refusing to allow an unscanned commit; restore the file and retry." >&2
  exit 2
fi

# Files whose entire purpose is to contain these patterns as text, not as
# live code: the pattern-definition list itself, and this hook's own
# bypass-test fixtures, which deliberately stage strings like
# 'eval(user_input)' to prove the scanner catches them. Without this
# exemption, any commit touching either file would be permanently blocked,
# with no way to satisfy the hook -- it re-scans the diff every retry
# regardless of the commit message.
_is_exempt_file() {
  case "$1" in
    .claude/hooks/lib/dangerous-code-patterns.txt) return 0 ;;
    # Narrowly scoped to the one fixture that legitimately needs to
    # contain literal dangerous-looking strings -- not the whole tests/
    # directory, so a real dangerous pattern added to any other file
    # under tests/ still gets scanned. Narrowed from a directory-wide
    # exemption after independent agreement from silent-failure-hunter
    # and CodeRabbit's review of PR #3, 2026-08-13.
    .claude/hooks/tests/bypass-test.sh) return 0 ;;
    *) return 1 ;;
  esac
}

# `git commit -a`/`--all` auto-stages modifications to already-tracked
# files as part of the commit itself -- at PreToolUse time, before `git
# commit` has actually run, those changes are sitting unstaged, not in
# `git diff --cached`. Scan against HEAD (staged + unstaged) instead
# whenever -a is present, so what's about to actually be committed is what
# gets checked, not just what happens to already be staged.
DIFF_REF="--cached"
if echo "$COMMAND" | grep -qE -- '(^|[[:space:]])-a[a-zA-Z]*([[:space:]]|$)|--all\b'; then
  DIFF_REF="HEAD"
fi

# `git commit <pathspec>` (e.g. `git commit f.py`) has the same effect as
# -a but scoped to that path: it includes the path's unstaged tracked
# content even though it was never staged. Reliably telling a pathspec
# apart from other commit arguments needs a real parser, not a regex --
# this is a best-effort heuristic, not that parser: strip a simple -m/
# --message value (a plain "..."/'...'/$(...) argument) and known no-
# value flags, and if anything is left over, treat it as a possible
# pathspec and broaden to HEAD, same as -a. Errs toward over-scanning
# (safe) on anything it can't confidently strip, rather than trying
# harder to prove a pathspec is absent.
#
# A heredoc message (`-m "$(cat <<'EOF' ... EOF)"`, this project's own
# git-commit convention) needs different handling: the body can contain
# almost anything, including text that would trip the stripping regex
# above, so that regex is skipped for it -- but a first version of this
# fix skipped pathspec detection *entirely* for a heredoc message,
# missing a trailing pathspec appended after it (`... EOF)" dangerous.py`
# would leave DIFF_REF at --cached, scanning nothing while committing
# dangerous.py's unstaged content). Real gap found via the pr-review
# skill (CodeRabbit's review of PR #3), 2026-08-14. Instead of parsing
# the heredoc body, check only the command's last line: this project's
# heredoc convention always ends the command on a line that's just `)"`
# closing the substitution; anything left over after stripping that
# closer off the last line is a likely trailing pathspec.
if [[ "$DIFF_REF" == "--cached" ]]; then
  if echo "$COMMAND" | grep -qE -- '(-m|--message)[[:space:]]*.*<<'; then
    LAST_LINE=$(echo "$COMMAND" | tail -n 1)
    TRAILING=$(echo "$LAST_LINE" | sed -E "s/^[[:space:]]*\\)[\"']?//")
    if echo "$TRAILING" | grep -qE '[^[:space:]]'; then
      DIFF_REF="HEAD"
    fi
  else
    # A message read from a file (-F <file>, --file=<file>) is a flag value,
    # not a pathspec. `-F - <<'EOF'` feeds the message on stdin: drop each
    # heredoc operator and its body (up to the closing delimiter line), and
    # keep every other line. Only the body is dropped, not what follows it:
    # a later command in the same call (`... EOF` then `git commit f.py -F -
    # <<'EOF'`) still leaves its pathspec behind. Keeping only the first
    # commit line missed exactly that, found via CodeRabbit's review of
    # PR #17, 2026-12-10. A pathspec on the operator's own line (`git
    # commit -F - <<'EOF' f.py`) is still caught too.
    PATHSPEC_TEXT="$COMMAND"
    if echo "$COMMAND" | grep -qE -- '(-F|--file)([[:space:]]|=).*<<'; then
      PATHSPEC_TEXT=$(printf '%s\n' "$COMMAND" | awk -v sq="'" '
        BEGIN { op = "<<-?[ \t]*[\"" sq "]?[A-Za-z0-9_]+[\"" sq "]?" }
        delim != "" {
          line = $0; gsub(/^[ \t]+|[ \t]+$/, "", line)
          if (line == delim) delim = ""
          next
        }
        match($0, op) {
          delim = substr($0, RSTART, RLENGTH)
          gsub("^<<-?[ \t]*|[\"" sq "]", "", delim)
          $0 = substr($0, 1, RSTART - 1) substr($0, RSTART + RLENGTH)
        }
        { print }
      ')
    fi
    STRIPPED=$(echo "$PATHSPEC_TEXT" | sed -E '
      s/^.*\bgit[[:space:]]+commit\b//;
      s/(-m|--message|-F|--file)[[:space:]]+"[^"]*"//g;
      s/(-m|--message|-F|--file)[[:space:]]+'"'"'[^'"'"']*'"'"'//g;
      s/(-m|--message)[[:space:]]+\$\([^)]*\)//g;
      s/(-m|--message|-F|--file)[[:space:]]+[^[:space:]"'"'"'$]+//g;
      s/--file=[^[:space:]]+//g;
      s/(^|[[:space:]])--?(a|all|amend|no-edit|no-verify|verbose|v|quiet|q|signoff|s|edit|e)\b//g;
    ')
    if echo "$STRIPPED" | grep -qE '[^[:space:]]'; then
      DIFF_REF="HEAD"
    fi
  fi
fi

# A repo with no commits has no HEAD, so `git diff HEAD` fails and every
# -a/pathspec commit would be blocked, including a new repo's first commit.
# Diff against the empty tree instead: it lists everything in the working
# tree that git tracks, which is what that first commit will contain.
if [[ "$DIFF_REF" == "HEAD" ]] && ! git rev-parse --verify -q HEAD >/dev/null; then
  DIFF_REF=$(git hash-object -t tree /dev/null)
fi

# The fallback diff (HEAD or the empty tree) compares against the working
# tree, not the index. When the fallback fires on something that isn't
# really -a or a pathspec (an unrecognised flag like --allow-empty), git
# commits the index, which can differ: a staged dangerous line overwritten in
# the working tree would go unscanned. So the staged diff is always
# scanned, and the fallback is scanned as well, never instead. Found via
# CodeRabbit's review of PR #17, 2026-12-10.
DIFF_REFS=("--cached")
[[ "$DIFF_REF" != "--cached" ]] && DIFF_REFS+=("$DIFF_REF")

CHANGED_FILES=""
for ref in "${DIFF_REFS[@]}"; do
  REF_FILES=$(git diff "$ref" --name-only 2>&1)
  GIT_RC=$?
  if [[ "$GIT_RC" -ne 0 ]]; then
    echo "Blocked: can't verify this commit is safe -- 'git diff $ref --name-only' failed (git said: $REF_FILES). Refusing to allow an unscanned commit; resolve the git error and retry." >&2
    exit 2
  fi
  CHANGED_FILES+="$REF_FILES"$'\n'
done
CHANGED_FILES=$(printf '%s' "$CHANGED_FILES" | sed '/^$/d' | sort -u)
[[ -z "$CHANGED_FILES" ]] && exit 0

FINDINGS=""
while IFS= read -r file; do
  [[ -z "$file" ]] && continue
  _is_exempt_file "$file" && continue

  # Lines this file's diff adds, stripped of the leading '+'. The [^+]
  # excludes '+++ b/path' file-header lines, which also start with '+'.
  ADDED_LINES=$(for ref in "${DIFF_REFS[@]}"; do git diff "$ref" -- "$file" 2>/dev/null; done \
    | grep -E '^\+[^+]' | sed 's/^+//')
  [[ -z "$ADDED_LINES" ]] && continue

  while IFS= read -r line; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    pattern="${line%%:::*}"
    reason="${line#*:::}"
    pattern="$(echo "$pattern" | sed 's/[[:space:]]*$//')"
    reason="$(echo "$reason" | sed 's/^[[:space:]]*//')"
    [[ -z "$pattern" ]] && continue

    MATCHES=$(echo "$ADDED_LINES" | grep -nE -- "$pattern")
    if [[ -n "$MATCHES" ]]; then
      FINDINGS+=$'\n'"  - $file: pattern '$pattern' ($reason):"$'\n'
      FINDINGS+="$(echo "$MATCHES" | sed 's/^/      /')"$'\n'
    fi
  done < "$PATTERNS_FILE"
done <<< "$CHANGED_FILES"

[[ -z "$FINDINGS" ]] && exit 0

{
  echo "Blocked: the staged diff for this commit matches known-dangerous code patterns:"
  echo "$FINDINGS"
  echo "Before retrying the commit: read the flagged lines in context, trace where the data comes from and where it goes, and decide whether this is genuinely exploitable (injection, IDOR, auth bypass, SSRF, hardcoded secret, etc.). Fix real issues, then retry. If this is a genuine false positive in a file that isn't already exempt, add it to _is_exempt_file() in scan-commit-diff.sh -- rewording the commit message will not change the outcome, since this hook only inspects the diff."
} >&2
exit 2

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
#
# Global options before `commit` count too: `git -C <dir> commit` used to
# skip this hook entirely (found by the day-to-day workflow test,
# 2026-12-12). -C is followed like a leading cd, below; any other global
# option on a commit fails closed.
CMD_START='(^|[;&|(`]|\$\()[[:space:]]*'
if ! echo "$COMMAND" | grep -qE "${CMD_START}git([[:space:]]+-[Cc][[:space:]]+[^[:space:];&|]+)*[[:space:]]+commit\b"; then
  if echo "$COMMAND" | grep -qE "${CMD_START}git[[:space:]]+-[^;&|]*[[:space:]]commit([[:space:];&|)]|$)"; then
    echo "Blocked: can't verify this commit is safe -- it passes git global options this hook can't follow. Use a plain 'git commit' or 'git -C <dir> commit' with an unquoted path, or cd into the repo first." >&2
    exit 2
  fi
  exit 0
fi

# Scan the repo the commit will actually run in, not just the session's
# project dir. $CLAUDE_PROJECT_DIR is fixed at session start, so a session
# started in a parent folder (or one that added the repo with /add-dir)
# used to have every commit blocked: `git diff` ran outside any repo. The
# hook input's `cwd` is the shell's real working directory; a leading
# `cd <dir> &&` or `cd <dir>;` moves it once more before the commit runs,
# possibly with other commands between (`cd repo; git add -A && git commit`).
# With `;` a failed cd would leave the shell where it was, but the hook's own
# cd into the same target below fails closed in that case too.
#
# Only that one leading cd is followed. Any further cd/pushd/popd before
# the commit (a second cd, `cd a; cd b`, a subshell) could make this scan
# one repo while the commit lands in another, so it fails closed instead.
#
# PRE_COMMIT is everything up to the LAST `git commit` that starts a
# command (start of the string or a line, or after ; & | ( ` $( ). Cutting
# at the first one let quoted text (`printf 'git commit'; git add -A && git
# commit`, `echo 'git commit'; cd /dirty && git commit`) end it early,
# hiding the real add or cd (Greptile review of PR #19, 2026-12-11).
# Requiring command-start keeps message prose ("... then git commit works")
# from being mistaken for the commit.
BASE_DIR=$(echo "$INPUT" | jq -r '.cwd // empty')
BASE_DIR="${BASE_DIR:-$CLAUDE_PROJECT_DIR}"
# A commit that starts a command; COMMIT_ANY is the same without the
# capture, for the "no later commit" lookahead. \A, not ^: in jq's regex
# engine ^ matches at every line start.
COMMIT_RE='(?:\A|(?<=[;&|(`\n]))\s*git(?<opts>(?:\s+-[Cc]\s+[^\s;&|]+)*)\s+commit\b'
COMMIT_ANY='(?:\A|(?<=[;&|(`\n]))\s*git(?:\s+-[Cc]\s+[^\s;&|]+)*\s+commit\b'
PRE_COMMIT=$(echo "$INPUT" | jq -r --arg re "\A(?<pre>[\s\S]*?)$COMMIT_RE(?![\s\S]*$COMMIT_ANY)" '.tool_input.command // "" | (capture($re) // {pre: ""}) | .pre')
COMMIT_OPTS=$(echo "$INPUT" | jq -r --arg re "$COMMIT_RE(?![\s\S]*$COMMIT_ANY)" '.tool_input.command // "" | (capture($re) // {opts: ""}) | .opts')
LEADING_CD=$(printf '%s' "$PRE_COMMIT" | jq -Rrs '(capture("^\\s*cd\\s+(\"(?<a>[^\"]*)\"|'"'"'(?<b>[^'"'"']*)'"'"'|(?<c>[^\\s;&|\"'"'"']+))\\s*(&&|;)") // {}) | .a // .b // .c // empty')
# What runs between that cd and the commit; checked below for further cds.
AFTER_CD=$(printf '%s' "$PRE_COMMIT" | jq -Rrs '(capture("^\\s*cd\\s+(\"[^\"]*\"|'"'"'[^'"'"']*'"'"'|[^\\s;&|\"'"'"']+)\\s*(&&|;)(?<rest>[\\s\\S]*)$") // {rest: ""}) | .rest')
_block_unfollowable_cd() {
  echo "Blocked: can't verify this commit is safe -- the 'cd $LEADING_CD' before the commit $1, so the shell could land somewhere other than the directory this hook would scan. Run the cd as its own command first, then commit." >&2
  exit 2
}
_moves_dir() { printf '%s' "$1" | grep -qE '(^|[^[:alnum:]_-])(cd|pushd|popd)([[:space:]]|$)'; }
_block_untracked_cd() {
  echo "Blocked: can't verify this commit is safe -- the command changes directory before committing in a way this hook can't follow (only one leading 'cd <dir> &&' or 'cd <dir>;' is supported). Run the cd as its own command first, then commit." >&2
  exit 2
}
if [[ -n "$LEADING_CD" ]]; then
  _moves_dir "$AFTER_CD" && _block_untracked_cd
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
elif _moves_dir "$PRE_COMMIT"; then
  _block_untracked_cd
fi

# `git -C <dir> commit` runs in <dir>, resolved from wherever the cd left
# the shell. Same literal-only rule as the cd target; -c is allowed only for
# user.name/user.email, since others (core.worktree, ...) can move the tree.
COMMIT_C_DIR=""
read -ra _copts <<< "$COMMIT_OPTS"
_i=0
while [[ $_i -lt ${#_copts[@]} ]]; do
  _flag="${_copts[$_i]}"; _val="${_copts[$((_i + 1))]:-}"; _i=$((_i + 2))
  if [[ "$_flag" == "-c" ]]; then
    [[ "$_val" =~ ^user\.(name|email)=[^\'\"\$\`]*$ ]] && continue
    echo "Blocked: can't verify this commit is safe -- 'git -c $_val commit' can change which tree is committed. Drop the -c, or set it with 'git config' as its own command first." >&2
    exit 2
  fi
  case "$_val" in "~") _val="$HOME" ;; "~/"*) _val="$HOME/${_val#\~/}" ;; esac
  if [[ ! "$_val" =~ ^[A-Za-z0-9._/+@:,=-]+$ ]]; then
    echo "Blocked: can't verify this commit is safe -- the 'git -C $_val' path contains characters the shell may reinterpret. Use a plain absolute path, or cd into the repo first." >&2
    exit 2
  fi
  [[ "$_val" == /* ]] && BASE_DIR="$_val" || BASE_DIR="$BASE_DIR/$_val"
  COMMIT_C_DIR="${COMMIT_C_DIR:+$COMMIT_C_DIR }$_val"
done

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
WIDENED_BY=""
if echo "$COMMAND" | grep -qE -- '(^|[[:space:]])-a[a-zA-Z]*([[:space:]]|$)|--all\b'; then
  DIFF_REF="HEAD"; WIDENED_BY="all"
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
      DIFF_REF="HEAD"; WIDENED_BY="guess"
    fi
  else
    # A message read from a file (-F <file>, --file=<file>) is a flag value,
    # not a pathspec. `-F - <<'EOF'` heredoc bodies are deliberately NOT
    # stripped: telling a body apart from a later real command needs a shell
    # parser. Two attempts at it (keep only the first commit line; skip lines
    # up to the closing delimiter) each let a later `git commit f.py` in the
    # same call go unscanned -- an indented or quoted fake delimiter was
    # enough (CodeRabbit and Greptile reviews of PR #17, 2026-12-10). The
    # body lines count as leftovers instead, so the scan widens, which is
    # safe.
    STRIPPED=$(echo "$COMMAND" | sed -E '
      s/^.*\bgit[[:space:]]+commit\b//;
      s/(-m|--message|-F|--file)[[:space:]]+"[^"]*"//g;
      s/(-m|--message|-F|--file)[[:space:]]+'"'"'[^'"'"']*'"'"'//g;
      s/(-m|--message)[[:space:]]+\$\([^)]*\)//g;
      s/(-m|--message|-F|--file)[[:space:]]+[^[:space:]"'"'"'$]+//g;
      s/--file=[^[:space:]]+//g;
      s/(^|[[:space:]])--?(a|all|amend|no-edit|no-verify|verbose|v|quiet|q|signoff|s|edit|e)\b//g;
    ')
    if echo "$STRIPPED" | grep -qE '[^[:space:]]'; then
      DIFF_REF="HEAD"; WIDENED_BY="guess"
    fi
  fi
fi

# Runs `git <args> -z` and prints the names one per line, unquoted. Git's
# default output quotes non-ASCII names ("caf\303\251.py"), which the scan
# then failed to open, skipping the file (Greptile review of PR #19). The
# NUL-separated output is read directly, and any name with a control
# character (newline, 0x1e, ...) fails closed: one per line can't carry it,
# and an earlier version that swapped NUL for 0x1e let a name containing
# 0x1e split in two and go unscanned (Greptile re-review of PR #19).
# Runs in a command substitution, so it returns non-zero and the caller
# blocks via _names_failed.
_git_names() {
  local tmp name
  tmp=$(mktemp) || return 1
  # -z goes right after the subcommand: after a `--` it would be read as a
  # pathspec and the output would silently stop being NUL-separated.
  if ! git -c core.quotePath=false "$1" -z "${@:2}" > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; return 1
  fi
  while IFS= read -r -d '' name; do
    if [[ "$name" =~ [[:cntrl:]] ]]; then rm -f "$tmp"; return 1; fi
    printf '%s\n' "$name"
  done < "$tmp"
  # Anything left without a closing NUL means the output wasn't what this
  # reader expects; fail closed rather than drop it.
  if [[ -n "$name" ]]; then rm -f "$tmp"; return 1; fi
  rm -f "$tmp"
}
_names_failed() {
  echo "Blocked: can't verify this commit is safe -- git couldn't list the files this commit may include, or a file name contains a control character (newline, tab, ...), which this hook can't scan. Resolve that, then commit." >&2
  exit 2
}

# Staging in the same command (`git add -A && git commit -m x`) runs after
# this hook, so at scan time the content it will stage is still unstaged or
# untracked, and a --cached scan sees none of it. This let an unstaged
# dangerous line through in the shape agents use most. Found while
# adding the workflow regression tests, 2026-12-11.
#
# An allowlist, not a denylist. Every command before the commit that
# mentions git falls into one of four groups:
#   - read-only, with no $ or backtick (status, diff, log, show, fetch,
#     rev-parse, remote, ls-files, branch listing), config (changes settings,
#     not content), or creating a branch at HEAD (`checkout -b <name>`,
#     `switch -c <name>`): ignored;
#   - the plain shape `git add <paths>`, read for its paths: findings in
#     those paths block, findings elsewhere warn;
#   - staging content that is already on disk (add/stage in any other
#     shape, rm, mv, update-index, an earlier commit): treated as staging
#     everything, so findings anywhere in the working tree or in untracked
#     files block;
#   - anything else (apply, stash, merge, pull, checkout <ref> -- file,
#     restore, reset, cherry-pick, git -C, git$IFS, xargs, a subshell):
#     blocked outright. These can bring in content that isn't on disk yet,
#     which no scan made now can see.
# Switched from recognising only add/stage after Greptile's review of PR
# #19 found update-index, apply --cached and git$IFS add went unscanned,
# 2026-12-12.
STAGE_MODE=""
STAGE_FORCE=""
STAGE_PATHS=()
ADD_PREFIX=$(git -C "$BASE_DIR" rev-parse --show-prefix 2>/dev/null)
_read_only_git() {
  [[ "$1" == *'$'* || "$1" == *'`'* ]] && return 1
  [[ "$1" =~ ^git[[:space:]]+(status|diff|log|show|fetch|rev-parse|remote|ls-files|config)([[:space:]]|$) ]] && return 0
  [[ "$1" =~ ^git[[:space:]]+branch([[:space:]]+(--list|-a|-r|-v|-vv|--show-current|--all|--remotes))*$ ]] && return 0
  [[ "$1" =~ ^git[[:space:]]+(checkout[[:space:]]+-b|switch[[:space:]]+-c)[[:space:]]+[A-Za-z0-9._/-]+$ ]] && return 0
  return 1
}
_stages_from_disk() {
  [[ "$1" =~ ^git[[:space:]]+(add|stage|rm|mv|update-index|commit)([[:space:]]|$) ]]
}
_block_unscannable() {
  echo "Blocked: can't verify this commit is safe -- '$1' runs before the commit in the same command and can bring in content this hook can't scan yet. Run it as its own command first, then commit." >&2
  exit 2
}
while IFS= read -r seg; do
  seg=$(printf '%s' "$seg" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
  # The leading cd was already followed above. `git` counts only as a
  # command (`git <word>`, `git$...`), not as a path part (/home/git/x) or a
  # word in quoted text ('ready for git'). Greptile review of PR #19.
  [[ -n "$LEADING_CD" && "$seg" =~ ^cd[[:space:]] ]] && continue
  printf '%s' "$seg" | grep -qE '(^|[^[:alnum:]_./-])git([[:space:]]+[-[:alpha:]]|\$)' || continue
  # `git -C <dir> add ...` with the commit's own -C dir is the same as a
  # plain add from that dir. A different -C stays unrecognised and blocks.
  if [[ -n "$COMMIT_C_DIR" && "$seg" == "git -C $COMMIT_C_DIR "* ]]; then
    seg="git ${seg#"git -C $COMMIT_C_DIR "}"
  fi
  _read_only_git "$seg" && continue
  # -f/--force stages ignored files too, and update-index never consults
  # .gitignore (Greptile review of PR #19).
  if printf '%s' "$seg" | grep -qE '(add|stage)[^;&|]*(^|[[:space:]])(--force|-[a-zA-Z]*f[a-zA-Z]*)([[:space:]]|$)|update-index'; then
    STAGE_FORCE=1
  fi
  _stages_from_disk "$seg" || _block_unscannable "$seg"
  if [[ ! "$seg" =~ ^git[[:space:]]+(add|stage)([[:space:]]|$) ]]; then
    STAGE_MODE="broad"; continue
  fi
  read -ra toks <<< "${seg#git}"
  any_path=""
  for t in "${toks[@]:1}"; do
    case "$t" in
      --|-v|--verbose|-N|--intent-to-add|-f|--force) continue ;;
      -*) STAGE_MODE="broad"; continue ;;
    esac
    if [[ ! "$t" =~ ^[A-Za-z0-9_+@,=-][A-Za-z0-9._/+@,=-]*$ || "$t" == *..* ]]; then
      t2="${t#./}"
      if [[ "$t" == ./* && "$t2" =~ ^[A-Za-z0-9_+@,=-][A-Za-z0-9._/+@,=-]*$ && "$t2" != *..* ]]; then
        t="$t2"
      else
        STAGE_MODE="broad"; continue
      fi
    fi
    t="${t%/}"
    STAGE_PATHS+=("$ADD_PREFIX$t"); any_path=1
  done
  [[ -z "$any_path" ]] && STAGE_MODE="broad"
  [[ -z "$STAGE_MODE" ]] && STAGE_MODE="paths"
done < <(printf '%s\n' "$PRE_COMMIT" | sed -E 's/(&&|\|\||[;|])/\n/g')

UNTRACKED=""
if [[ -n "$STAGE_MODE" ]]; then
  [[ "$DIFF_REF" == "--cached" ]] && DIFF_REF="HEAD"
  WIDENED_BY="${WIDENED_BY:-add}"
  UNTRACKED=$(_git_names ls-files --others --exclude-standard) || _names_failed
  if [[ -n "$STAGE_FORCE" ]]; then
    # A forced add can stage ignored files. Scoped to the add's paths when
    # it named them; a broad forced add lists every ignored file, so it
    # fails closed past a size that would make the scan crawl.
    if [[ "$STAGE_MODE" == "paths" ]]; then
      IGNORED=$(_git_names ls-files --others --ignored --exclude-standard -- "${STAGE_PATHS[@]}") || _names_failed
    else
      IGNORED=$(_git_names ls-files --others --ignored --exclude-standard) || _names_failed
    fi
    if [[ $(printf '%s' "$IGNORED" | grep -c '') -gt 5000 ]]; then
      echo "Blocked: can't verify this commit is safe -- a forced git add in the same command could stage more than 5000 ignored files, too many to scan. Run the add as its own command, check what it staged, then commit." >&2
      exit 2
    fi
    [[ -n "$IGNORED" ]] && UNTRACKED+=$'\n'"$IGNORED"
  fi
fi

# True when the pre-commit add will stage $1.
_staged_by_add() {
  [[ "$STAGE_MODE" == "broad" ]] && return 0
  [[ "$STAGE_MODE" == "paths" ]] || return 1
  local sp
  for sp in "${STAGE_PATHS[@]}"; do
    [[ "$1" == "$sp" || "$1" == "$sp"/* ]] && return 0
  done
  return 1
}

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
  REF_FILES=$(_git_names diff "$ref" --name-only)
  GIT_RC=$?
  if [[ "$GIT_RC" -ne 0 ]]; then
    echo "Blocked: can't verify this commit is safe -- 'git diff $ref --name-only' failed ($(git diff "$ref" --name-only 2>&1 >/dev/null | head -c 300)), or a changed file's name contains a control character. Refusing to allow an unscanned commit; resolve that and retry." >&2
    exit 2
  fi
  CHANGED_FILES+="$REF_FILES"$'\n'
done
# Untracked files only get into the commit through a pre-commit add.
if [[ -n "$UNTRACKED" ]]; then
  while IFS= read -r uf; do
    _staged_by_add "$uf" && CHANGED_FILES+="$uf"$'\n'
  done <<< "$UNTRACKED"
fi
CHANGED_FILES=$(printf '%s' "$CHANGED_FILES" | sed '/^$/d' | sort -u)
[[ -z "$CHANGED_FILES" ]] && exit 0

# Prints one finding block per pattern that matches $1 (lines of added
# text) for file $2. Empty output means nothing matched.
_match_patterns() {
  local added="$1" file="$2" line pattern reason matches
  while IFS= read -r line; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    pattern="${line%%:::*}"
    reason="${line#*:::}"
    pattern="$(echo "$pattern" | sed 's/[[:space:]]*$//')"
    reason="$(echo "$reason" | sed 's/^[[:space:]]*//')"
    [[ -z "$pattern" ]] && continue
    matches=$(echo "$added" | grep -nE -- "$pattern")
    if [[ -n "$matches" ]]; then
      printf '\n  - %s: pattern %s (%s):\n' "$file" "'$pattern'" "$reason"
      echo "$matches" | sed 's/^/      /'
    fi
  done < "$PATTERNS_FILE"
}

# Lines a diff adds, stripped of the leading '+'. The [^+] excludes
# '+++ b/path' file-header lines, which also start with '+'.
_added_lines() {
  git diff "$1" -- "$2" 2>/dev/null | grep -E '^\+[^+]' | sed 's/^+//'
}

# Staged findings always block: that content is in the commit. Findings
# only in the wider diff block when -a/--all says the working tree is
# being committed, or a pre-commit git add will stage that file. When the scan widened only because leftover text
# *might* be a pathspec (WIDENED_BY=guess), they warn instead: the guess
# fires on far more than real pathspecs -- any line starting `git commit`
# inside a heredoc or script, any -F heredoc message -- and blocking on it
# stopped ordinary work over unrelated unstaged edits. The agent still
# sees the warning. Changed at the user's request on PR #17, 2026-12-10.
FINDINGS=""
WARNINGS=""
while IFS= read -r file; do
  [[ -z "$file" ]] && continue
  _is_exempt_file "$file" && continue

  STAGED_ADDED=$(_added_lines --cached "$file")
  [[ -n "$STAGED_ADDED" ]] && FINDINGS+=$(_match_patterns "$STAGED_ADDED" "$file")

  [[ "$DIFF_REF" == "--cached" ]] && continue
  WIDE_ADDED=$(_added_lines "$DIFF_REF" "$file")
  # An untracked file has no diff; all of its text is new. Binary is skipped.
  if [[ -z "$WIDE_ADDED" && -n "$UNTRACKED" ]] && grep -qxF -- "$file" <<< "$UNTRACKED" && grep -Iq . -- "$file" 2>/dev/null; then
    WIDE_ADDED=$(cat -- "$file")
  fi
  # Lines already scanned as staged aren't reported twice.
  if [[ -n "$STAGED_ADDED" && -n "$WIDE_ADDED" ]]; then
    WIDE_ADDED=$(echo "$WIDE_ADDED" | grep -vxF -- "$STAGED_ADDED")
  fi
  [[ -z "$WIDE_ADDED" ]] && continue
  if [[ "$WIDENED_BY" == "all" ]] || _staged_by_add "$file"; then
    FINDINGS+=$(_match_patterns "$WIDE_ADDED" "$file")
  else
    WARNINGS+=$(_match_patterns "$WIDE_ADDED" "$file")
  fi
done <<< "$CHANGED_FILES"

if [[ -n "$FINDINGS" ]]; then
  {
    echo "Blocked: the diff for this commit matches known-dangerous code patterns:"
    echo "$FINDINGS"
    echo
    echo "Before retrying the commit: read the flagged lines in context, trace where the data comes from and where it goes, and decide whether this is genuinely exploitable (injection, IDOR, auth bypass, SSRF, hardcoded secret, etc.). Fix real issues, then retry. If this is a genuine false positive in a file that isn't already exempt, add it to _is_exempt_file() in scan-commit-diff.sh -- rewording the commit message will not change the outcome, since this hook only inspects the diff."
  } >&2
  exit 2
fi

if [[ -n "$WARNINGS" ]]; then
  MSG="scan-commit-diff.sh: this command may commit unstaged changes (it couldn't rule out a pathspec, or a git add before the commit may stage them), and those unstaged changes match known-dangerous code patterns:
$WARNINGS

Allowed, not blocked. If this command does commit these files, check the flagged lines are safe; if the match came from unrelated text (a heredoc or script that mentions git commit), ignore this."
  jq -n --arg ctx "$MSG" '{hookSpecificOutput: {hookEventName: "PreToolUse", additionalContext: $ctx}, systemMessage: $ctx}'
fi
exit 0

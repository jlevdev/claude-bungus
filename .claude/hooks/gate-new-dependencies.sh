#!/bin/bash
# Asks the user before a Bash command adds a new package to the project
# (npm install <pkg>, pip install <pkg>, cargo add, go get, ...). Registered
# as a PreToolUse hook on the Bash matcher.
#
# Installing what the project already declares (npm install, npm ci,
# pip install -r requirements.txt, uv sync, cargo build) passes without a
# prompt. Answers "ask", never "deny": the user decides, after the agent has
# shown the package-vetting results.
#
# Best-effort: it reads the command text, segment by segment. Under the
# threat model in CLAUDE.md it is there for the ordinary case (an agent, or
# a poisoned page it read, deciding to pull in a package), not for commands
# built to slip past it.

INPUT=$(cat)
COMMAND=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty')
[[ -z "$COMMAND" ]] && exit 0

# Fast path: no package tool named at all.
printf '%s' "$COMMAND" | grep -qwE 'npm|pnpm|yarn|bun|pip|pip3|pipx|uv|poetry|pdm|pipenv|conda|mamba|micromamba|cargo|go|gem|bundle|dotnet|composer|deno' || exit 0

# Prints the positional arguments in "$@", skipping flags and the values of
# the flags named in $SKIP_VALUE_OF (space-separated).
_positionals() {
  local skip_next=0 tok
  for tok in "$@"; do
    if [[ $skip_next -eq 1 ]]; then skip_next=0; continue; fi
    case "$tok" in
      -*=*) ;;
      -*) [[ " $SKIP_VALUE_OF " == *" $tok "* ]] && skip_next=1 ;;
      *) printf '%s\n' "$tok" ;;
    esac
  done
}

# True if any positional in "$@" names a package rather than a local path.
_names_package() {
  local p
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    [[ "$p" == .* || "$p" == /* || "$p" == ~* ]] && continue
    return 0
  done < <(_positionals "$@")
  return 1
}

_ask() {
  local reason="New dependency: \`$1\`. Approve only if Claude has shown you the vetting results for each package (exact name, publisher, downloads, last release, known advisories). Installing what the project already declares (npm install, npm ci, pip install -r ..., uv sync) doesn't ask."
  jq -nc --arg r "$reason" '{hookSpecificOutput:{hookEventName:"PreToolUse", permissionDecision:"ask", permissionDecisionReason:$r}}'
  exit 0
}

while IFS= read -r segment; do
  read -ra t <<< "$segment"
  # Drop leading VAR=value assignments and wrappers.
  while [[ ${#t[@]} -gt 0 ]]; do
    case "${t[0]}" in
      *=*|sudo|env|command|time|exec|nohup) t=("${t[@]:1}") ;;
      *) break ;;
    esac
  done
  [[ ${#t[@]} -eq 0 ]] && continue
  prog=${t[0]##*/}
  # python -m pip ... and uv pip ... behave like pip.
  if [[ "$prog" =~ ^python[0-9.]*$ && "${t[1]}" == "-m" && "${t[2]}" =~ ^pip[0-9]*$ ]]; then
    prog=pip; t=("${t[@]:2}")
  elif [[ "$prog" == "uv" && "${t[1]}" == "pip" ]]; then
    prog=pip; t=("${t[@]:1}")
  fi
  sub=${t[1]:-}; rest=("${t[@]:2}")
  SKIP_VALUE_OF=""
  case "$prog" in
    npm)
      [[ "$sub" =~ ^(install|i|in|ins|inst|insta|instal|isnt|isnta|isntal|isntall|add)$ ]] || continue
      SKIP_VALUE_OF="--prefix --registry --cache --userconfig"
      _names_package "${rest[@]}" && _ask "$segment" ;;
    pnpm|bun)
      [[ "$sub" =~ ^(add|a|install|i)$ ]] || continue
      SKIP_VALUE_OF="--dir -C --filter -F"
      _names_package "${rest[@]}" && _ask "$segment" ;;
    yarn)
      [[ "$sub" == "global" ]] && { sub=${t[2]:-}; rest=("${t[@]:3}"); }
      [[ "$sub" == "add" ]] || continue
      _names_package "${rest[@]}" && _ask "$segment" ;;
    pip|pip3)
      [[ "$sub" == "install" ]] || continue
      SKIP_VALUE_OF="-r --requirement -c --constraint -e --editable -t --target --prefix --root -i --index-url --extra-index-url -f --find-links --python"
      _names_package "${rest[@]}" && _ask "$segment" ;;
    pipx|conda|mamba|micromamba|gem)
      [[ "$sub" == "install" ]] || continue
      SKIP_VALUE_OF="-n --name -p --prefix -c --channel"
      _names_package "${rest[@]}" && _ask "$segment" ;;
    uv)
      if [[ "$sub" == "add" ]]; then
        SKIP_VALUE_OF="--group --optional --package --index"
        _names_package "${rest[@]}" && _ask "$segment"
      elif [[ "$sub" == "tool" && "${t[2]:-}" == "install" ]]; then
        _names_package "${t[@]:3}" && _ask "$segment"
      fi ;;
    poetry|pdm)
      [[ "$sub" == "add" ]] || continue
      SKIP_VALUE_OF="-G --group"
      _names_package "${rest[@]}" && _ask "$segment" ;;
    pipenv)
      [[ "$sub" == "install" ]] || continue
      SKIP_VALUE_OF="-r --requirements --categories"
      _names_package "${rest[@]}" && _ask "$segment" ;;
    cargo)
      [[ "$sub" =~ ^(add|install)$ ]] || continue
      SKIP_VALUE_OF="--path -p --package --features -F --rename --target --root --git --branch --tag --rev"
      _names_package "${rest[@]}" && _ask "$segment" ;;
    go)
      [[ "$sub" =~ ^(get|install)$ ]] || continue
      _names_package "${rest[@]}" && _ask "$segment" ;;
    bundle|composer|deno)
      [[ "$sub" =~ ^(add|require|install)$ ]] || continue
      [[ "$prog" == "bundle" && "$sub" != "add" ]] && continue
      [[ "$prog" == "deno" && "$sub" == "install" ]] && SKIP_VALUE_OF="--root -n --name"
      _names_package "${rest[@]}" && _ask "$segment" ;;
    dotnet)
      [[ "$sub" == "add" && " ${rest[*]} " == *" package "* ]] && _ask "$segment" ;;
  esac
done < <(printf '%s\n' "$COMMAND" | sed -E 's/(&&|\|\||[;|&])/\n/g')

exit 0

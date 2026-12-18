# claude-bungus

The source of the **`bg`** Claude Code plugin: Matt Pocock's engineering skills (from [mattpocock/skills](https://github.com/mattpocock/skills), MIT) plus our own security hooks and PR skills. Downstream projects install it and get every skill as `/bg:<name>`.

## Layout

- `.claude/skills/`: all skills. Most are Pocock's, copied unchanged and listed with their upstream commit in `skills-lock.json`. Ours: `pr-create` (opens a PR, body via his `pr` skill) and `pr-watch` (opens one if needed, then walks reviewer feedback and failing checks until green). Modified: `implement` (adds a Playwright check before committing), `research` (adds prompt-injection and package-vetting protections) and `setup-project` (renamed from his `setup-matt-pocock-skills`; adds Section D, code standards: checks, architecture boundaries and a seed `CODING_STANDARDS.md`).
- `.claude/hooks/`: security hooks; see `.claude/hooks/lib/README.md`. Tests in `.claude/hooks/tests/`, run by `.github/workflows/hook-tests.yml`.
- `research/`: dated research notes behind past decisions.

Start with `/ask-matt` for which skill fits; it maps the main flow (`grill-with-docs` → `to-spec` → `to-tickets` → `implement` → `code-review` → `pr`).

## Working in this repo

- **Commits:** conventional commits, `<type>(<scope>): <description>`. **Branches:** `feat/<id>-<slug>`, `fix/<id>-<slug>`, `chore/<slug>`.
- **Updating Pocock's skills:** don't run `npx skills update` on a skill we've modified; it overwrites our changes. When you modify one of his, remove its entry from `skills-lock.json` and add a comment crediting the original.
- **Hooks are registered twice:** `.claude/settings.json` (this repo, `$CLAUDE_PROJECT_DIR`) and `.claude/hooks/hooks.json` (the plugin, `${CLAUDE_PLUGIN_ROOT}`). Change both together. The one exception is `tests/check-workflow-after-hook-edit.sh`, which guards hook development and is registered only in `settings.json`.
- **Changing a hook:** two suites guard it. `tests/bypass-test.sh` covers what must stay blocked; `tests/workflow-test.sh` covers the everyday work that must keep passing: branching, adding, deleting, committing, pushing, PRs, resolving merge and rebase conflicts, stash, cherry-pick, revert, tags and worktrees. The workflow test reruns automatically after any hook edit and in CI. A hook that blocks everyday work is a bug. If the block is deliberate, move the step to the test's "known friction" section and add the workaround below.
- **Research** follows the `research` skill: primary sources, cited. A deterministic hook (`scan-fetched-content-for-injection.sh`) flags prompt injection in fetched content.

## Working alongside the security hooks

The hooks read command text, not what the shell will do with it, so a few command shapes are blocked even when they are harmless. Use these shapes instead:

- **Commit messages that mention `rm -rf`, or other text a hook flags:** write the message to a file and commit with `git commit -F <file>`.
- **Search patterns are command text too.** `grep 'rm -rf'`, `grep '.git/'` or an `rm` in a pattern trips the same checks. Use the Grep tool, or put the pattern in a file (`grep -f <file>`).
- **`git pull`, `git stash`, `git merge`, `git apply`, `git checkout <ref> -- <file>` and other index-changing commands:** run them as their own command, then commit in a separate one. They can bring in content the commit scan can't see in advance. `git add`, `git rm`, `git mv`, `git config`, `git status` and `git checkout -b` can share a command with the commit.
- **Changing directory:** use one leading `cd <dir> &&` (or `;`) with an absolute or `./` path, or `git -C <dir>` with a plain path. A second `cd`, a quoted or variable path, or other global options such as `--git-dir` fail closed.
- **Files under `.git/`:** these are protected. pr-watch's state files are the exception, and only by absolute path (`$(git rev-parse --absolute-git-dir)/pr-watch/pr-<N>.json`).
- **Deleting:** `rm <file>`, `rm -f <file>`, `rm -r <dir>` and `git rm -r <dir>` all work. Only `rm -rf` is blocked; drop the `-f`.
- **New dependencies ask first:** `npm install <pkg>`, `pip install <pkg>`, `cargo add`, `go get` and the like prompt the user. Run the `research` skill's package-vetting checklist and show the results before the command. Installing what the project already declares (`npm install`, `npm ci`, `pip install -r ...`, `uv sync`) doesn't ask.
- **Human-only:** pushing to main, force-pushing, `git push --all`, deleting main, and deleting a repo or release. Open a PR, or ask the user.

## Publishing the plugin

`.claude-plugin/plugin.json` is the manifest; `.claude-plugin/marketplace.json` lists it with `source: "."`. If you add agents, list each file in an `agents` array in `plugin.json`: that field rejects a directory, so an unlisted agent won't ship.

To publish: change `.claude/` → bump `version` in `plugin.json` → commit and push. Nothing downstream changes until a project pulls the update.

Downstream, once:

```shell
claude plugin marketplace add jlevdev/claude-bungus
claude plugin install bg --scope project
/bg:setup-project
```

Later updates: `claude plugin update bg@claude-bungus`. A project's own `.claude/` copy of a skill, command or agent overrides the plugin's.

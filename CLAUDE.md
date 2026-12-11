# claude-bungus

The source of the **`bg`** Claude Code plugin: Matt Pocock's engineering skills (from [mattpocock/skills](https://github.com/mattpocock/skills), MIT) plus our own security hooks and PR skills. Downstream projects install it and get every skill as `/bg:<name>`.

## Layout

- `.claude/skills/`: all skills. Most are Pocock's, copied unchanged and listed with their upstream commit in `skills-lock.json`. Ours: `pr-create` (opens a PR, body via his `pr` skill) and `pr-watch` (opens one if needed, then walks reviewer feedback and failing checks until green). Modified: `implement` (adds a Playwright check before committing) and `research` (adds prompt-injection and package-vetting protections).
- `.claude/hooks/`: security hooks; see `.claude/hooks/lib/README.md`. Tests in `.claude/hooks/tests/`, run by `.github/workflows/hook-tests.yml`.
- `research/`: dated research notes behind past decisions.

Start with `/ask-matt` for which skill fits; it maps the main flow (`grill-with-docs` → `to-spec` → `to-tickets` → `implement` → `code-review` → `pr`).

## Working in this repo

- **Commits:** conventional commits, `<type>(<scope>): <description>`. **Branches:** `feat/<id>-<slug>`, `fix/<id>-<slug>`, `chore/<slug>`.
- **Updating Pocock's skills:** don't run `npx skills update` on a skill we've modified; it overwrites our changes. When you modify one of his, remove its entry from `skills-lock.json` and add a comment crediting the original.
- **Hooks are registered twice:** `.claude/settings.json` (this repo, `$CLAUDE_PROJECT_DIR`) and `.claude/hooks/hooks.json` (the plugin, `${CLAUDE_PLUGIN_ROOT}`). Change both together.
- **Research** follows the `research` skill: primary sources, cited. A deterministic hook (`scan-fetched-content-for-injection.sh`) flags prompt injection in fetched content.

## Publishing the plugin

`.claude-plugin/plugin.json` is the manifest; `.claude-plugin/marketplace.json` lists it with `source: "."`. If you add agents, list each file in an `agents` array in `plugin.json`: that field rejects a directory, so an unlisted agent won't ship.

To publish: change `.claude/` → bump `version` in `plugin.json` → commit and push. Nothing downstream changes until a project pulls the update.

Downstream, once:

```shell
claude plugin marketplace add jlevdev/claude-bungus
claude plugin install bg --scope project
/bg:setup-matt-pocock-skills
```

Later updates: `claude plugin update bg@claude-bungus`. A project's own `.claude/` copy of a skill, command or agent overrides the plugin's.

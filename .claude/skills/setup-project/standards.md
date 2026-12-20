# Section D: Code standards

Added by claude-bungus. Sets up the two places standards live, split the way `retro` splits them:

- **Mechanical rules** (formatting, a banned API, an import shape, where a file goes) are **checks**: the project's formatter, linter, type checker, tests and, where the code has real boundaries, an import-boundary check. Checks hold every time; prose doesn't.
- **Judgement calls** (consistency across files, which layer owns a decision, naming that tools can't see) go in `CODING_STANDARDS.md`, which `code-review` reads. The implementing agent doesn't load it.

## Explore

- **The stack:** languages, package manager and lockfile, frameworks. An empty repo has none yet: ask what it will be, or leave this section for later.
- **Existing checks and their commands:** formatter, linter, type checker, test runner. Look in the package manager's scripts (`package.json`, `pyproject.toml`, `Makefile`, `justfile`, `Cargo.toml`) and the tools' config files.
- **Guardrail:** does a pre-commit hook or a CI job (`.github/workflows/`, `.gitlab-ci.yml`) run those commands?
- **Written standards:** `CODING_STANDARDS.md`, `CONTRIBUTING.md`, ADRs, a style section in `README.md`.
- **Shape:** the top-level modules or layers and which imports which, so you can propose the boundaries rather than ask cold.

## Ask

One question at a time, recommended answer first, as in the other sections.

1. **Checks.** Show the commands you found. For each missing kind (formatter, linter, type checker, tests), recommend the ecosystem's usual tool in one line and ask whether to add it. Recommend the tool's default rules: ask about a style choice only if the user raises one. Each tool you add is a new dependency, so vet it with the `research` skill's `references/package-vetting.md` checklist and show the results before installing; the dependency hook will ask the user to confirm the install.
2. **Architecture.** Propose the boundaries you found ("`ui` may import `domain`; `domain` imports neither `ui` nor `db`") and ask the user to correct them. Then sort each rule:
   - a rule about which module may import which → offer an import-boundary check in the linter or CI, vetted the same way
   - anything else → a line in `CODING_STANDARDS.md`
   On an empty or tiny repo, it's fine to skip this; `retro` adds rules as the code grows.
3. **Guardrail.** If nothing runs the checks automatically, offer a CI job that runs them on every push and pull request.

## Write

- **`CODING_STANDARDS.md`:** only the judgement calls the user confirmed, one line each, phrased as what not to do ("Don't put database access in route handlers") rather than as general advice ("write clean code"). Start it with a line saying mechanical rules belong in the checks and that `retro` adds to it. No confirmed rules: don't create it.
- **Check config and CI:** the tools and jobs the user agreed to, with the tools' default rules plus any boundary rules.
- **A `### Checks` sub-block** in the `## Agent skills` block, listing each command: format, lint, typecheck, test, and the single-file or single-test form where the tool has one. `implement` runs these.

## Verify

Run each command in `### Checks` once. Done when every command has run and either passes or its failures are reported to the user with a count. In an existing codebase, report pre-existing lint or type errors; don't fix them during setup.

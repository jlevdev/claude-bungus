---
name: implement
description: "Implement a piece of work based on a spec or set of tickets."
disable-model-invocation: true
---

<!-- Modified from Matt Pocock's implement skill (mattpocock/skills, MIT, commit de544d8): adds the Playwright check before committing. -->

Implement the work described by the user in the spec or tickets.

If the user passes a ticket reference, fetch it (and its spec, if any) from the issue tracker and state its title before starting. If the reference is ambiguous, ask.

Call the Skill tool with "tdd" where possible, at pre-agreed seams.

Run typechecking regularly, single test files regularly, and the full test suite once at the end.

If the work changes UI and the project has Playwright set up, run the Playwright specs that cover the changed pages or components (the whole e2e suite if specs aren't organised that way) and get them green before committing. If no spec covers the change, say so when you report back.

Once done, commit your work to the current branch.

Then call the Skill tool with "code-review" to review the work. Commit any fixes on top.

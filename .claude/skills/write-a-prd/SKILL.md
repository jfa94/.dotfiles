---
name: write-a-prd
description: >-
  Create a PRD through user interview, codebase exploration, and module
  design, then save it as a local file in the project (default) or publish it
  as a GitHub or Linear issue. Use when user wants to write a PRD, create a
  product requirements document, or plan a new feature.
  Usage: /write-a-prd [--to local|github|linear]
argument-hint: "[--to local|github|linear]"
---

This skill will be invoked when the user wants to create a PRD.

The PRD will be turned into a spec by `/prd-to-spec` and implemented by a coding agent in a fresh session that has none
of this conversation — every gap in the PRD becomes a decision that agent makes on its own.

**Destination.** Read it from the skill arguments (`$ARGUMENTS`) or the user's request: `--to local`, `--to github` or `--to linear`,
or the same in words ("publish it to GitHub"). Nothing given → `local`. Any other value → ask the user which
destination they meant; do not guess.

**If this conversation already contains a grilling session** — the `grill-me` skill ran, or the plan's decisions were
already worked through with the user — skip steps 1 and 3 and write the PRD from that discussion. Otherwise run
steps 1–3 as written. When skipping, if a `<compaction-continuity>` block is present, that discussion was compacted to
a lossy summary: Read the transcript it points to and trust it over the summary.

1. Ask the user for a long, detailed description of the problem they want to solve and any potential ideas for
   solutions.

2. Explore the repo to verify their assertions and understand the current state of the codebase, if you have not
   already explored it in this conversation.

3. Invoke the `grill-me` skill to interview the user about the plan. Because the implementing agent works in a fresh
   session and cannot ask the user anything, grill until every decision an agent would otherwise make autonomously is
   closed — especially edge cases and error behavior, non-goals, data contracts, thresholds/limits, and auth rules.

4. Sketch out the major modules you will need to build or modify to complete the implementation. Actively look for
   opportunities to extract deep modules that can be tested in isolation.

A deep module (as opposed to a shallow module) is one which encapsulates a lot of functionality in a simple,
testable interface which rarely changes.

Module interfaces are durable decisions recorded under Implementation Decisions — NOT a work breakdown.
`/prd-to-spec` decomposes work into vertical slices (end-to-end through all layers) and rejects layer-by-layer plans.

Check with the user that these modules match their expectations. Check with the user which modules they want
tests written for.

5. Once you have a complete understanding of the problem and solution, use the template below to write the PRD,
   following the language rules below. If drafting exposes a decision the discussion did not settle (a threshold, an
   error behavior, a permission rule), ask the user and wait for the answer before saving; never fill it with a guess.

6. Before saving or publishing, verify:

- Every requirement is normative ("must"), atomic (one behavior), and observable
- Every requirement has 1–3 acceptance criteria
- No banned vague phrases in requirements or criteria
- Out of Scope names adjacent features an agent might otherwise build
- Vocabulary is consistent throughout

7. Save or publish the PRD to the destination. The title is the feature name (e.g., `User Onboarding Flow`); the body
   is the filled template. If saving or publishing fails, show the error and stop — never fall back to another
   destination.

- **`local`** — save to `specs/features/<slug>/prd.md` under the repository root (the current directory if there is no
  repository). `<slug>` is the title in lowercase kebab-case (`user-onboarding-flow`). The file starts with the
  level-1 heading `# [PRD] <title>`, followed by the body. If a `prd.md` already exists at that path, tell the user
  and ask whether to replace it or use another slug — never overwrite it unasked. Do not commit the file. Report the
  path and the next command: `/prd-to-spec specs/features/<slug>/prd.md`.
- **`github`** — save the body to a file in the OS temporary directory, then create the issue from that file (a long
  Markdown body passed inline breaks on shell quoting). The issue title MUST be prefixed with `[PRD]`:

  ```bash
  gh issue create --title "[PRD] <title>" --body-file <draft-path>
  ```

  Report the issue URL and the next command: `/prd-to-spec <issue-number>`. If `gh` fails, report the draft path
  along with the error so the PRD is not lost.
- **`linear`** — needs the Linear MCP; if it is not connected, report that and stop. List the workspace's teams: with
  one team use it, with more than one always ask which team (never guess). Save the body to a draft file in the OS
  temporary directory, then create the issue in that team with the title `[PRD] <title>` and the body as its
  description. Report the issue identifier (for example `COM-123`) and URL, and the next commands:
  `/prd-to-spec --to linear COM-123` (slices as Linear sub-issues), `/prd-to-spec COM-123` (spec files) or
  `/factory:run --linear COM-123`. If creation fails, report the draft path along with the
  error so the PRD is not lost.

<language-rules>

Apply to Requirements and their acceptance criteria:

- Never use these phrases — none can be asserted by a test: "works well", "works correctly",
  "works properly", "as expected", "user-friendly", "easy to use", "intuitive", "fast enough", "performant",
  "good performance", "robust", "reliable", "handle errors gracefully", "looks good", "high quality", "etc.",
  "and so on".
- Operationalize every quality into a threshold or observable behavior: "rejects passwords under 8 characters",
  not "validates passwords properly".
- Use consistent vocabulary throughout the PRD, taking terms from `docs/glossary.md` when it exists. `/prd-to-spec`
  maps every requirement to tasks, so "sign-in" in one section and "login" in another read as two different things.

</language-rules>

<prd-template>

## Problem Statement

The problem that the user is facing, from the user's perspective.

## Solution

The solution to the problem, from the user's perspective.

## User Stories

A concise, numbered list of user stories giving actor and benefit context. The canonical, exhaustive list of behavior
is `## Requirements` below — do not duplicate it here.

1. As an <actor>, I want a <feature>, so that <benefit>

<user-story-example>
1. As a mobile bank customer, I want to see balance on my accounts, so that I can make better informed
decisions about my spending
</user-story-example>

## Requirements

The canonical list of what the system must do. `/prd-to-spec` traces this list bidirectionally: every item
must end up covered by the implementation, and all implementation work must ladder back to an item here.

A numbered list where each item:

- Is a normative statement: "The system must ..."
- Is atomic — exactly one observable behavior per item
- States a concrete behavior, not a quality

Nest each requirement's acceptance criteria under it (1–3 bullets): concrete assertions an automated test can check —
exact status codes, routes, messages, thresholds. Given-When-Then is welcome but not required. Litmus test: could two
agents disagree about whether a criterion passed? If yes, rewrite it. These criteria become the spec's task
acceptance criteria and tests, so each must be independently checkable.

<requirement-example>
1. The system must reject sign-up passwords shorter than 8 characters.
   - POST /signup with a 7-character password returns 400 with error code `password_too_short`
   - POST /signup with an 8-character password returns no password error
</requirement-example>

## Edge Cases & Error Handling

Agents treat unspecified edge cases as "no special handling needed" — enumerate them. Bullets in the form
`situation → expected behavior`, covering invalid input, empty states, boundaries, concurrency, and permission
failures.

- <situation> → <expected behavior>

## Implementation Decisions

A list of implementation decisions that were made. This can include:

- The modules that will be built/modified
- The interfaces of those modules that will be modified
- Technical clarifications from the developer
- Architectural decisions
- Schema changes
- API contracts
- Specific interactions

Do NOT include specific file paths or code snippets. They may end up being outdated very quickly.

## Testing Decisions

A list of testing decisions that were made. Include:

- A description of what makes a good test (only test external behavior, not implementation details)
- Which modules will be tested
- Prior art for the tests (i.e. similar types of tests in the codebase)

## Out of Scope

The things that are out of scope for this PRD. Be exhaustive about tempting adjacent features — anything not excluded
here is fair game for an autonomous agent.

Write this section as prose sentences, NOT bullets, and avoid the words "must", "shall", and "should" here —
`/prd-to-spec` and its reviewer extract bullets and normative sentences as requirements to implement, which would
invert the meaning of this section. Example: "This PRD excludes transaction history and balance push notifications."

## Further Notes

Any further notes about the feature.

</prd-template>

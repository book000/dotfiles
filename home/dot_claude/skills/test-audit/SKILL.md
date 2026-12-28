---
name: test-audit
description: Use only when the user explicitly asks to review, audit, prune, consolidate, or strengthen a project's test suite as a whole or under a path, in any language (e.g. "audit the tests", "clean up the test code", "delete and merge useless tests"). Analyzes all code and tests in an isolated worktree, aggressively deletes and merges low-value tests, repairs weak ones, adds missing ones, has a separate sub-agent verify the result, and offers a PR at the end. Not for writing tests for a single feature or reviewing a diff.
argument-hint: "[path]"
---

# test-audit: review a project's whole test suite

Goal: a suite in which every test catches a realistic regression. Delete and merge aggressively, repair weak tests, add missing ones. There is no deletion quota and no test-count or coverage-percentage target.

Read `${CLAUDE_SKILL_DIR}/references/criteria.md` before Phase 2, and give its path to every sub-agent that judges or writes tests.

Scope: `$ARGUMENTS` is an optional path; without it, the whole project. A path narrows which tests are judged and which code gets new tests, but keeper tests outside it are still read.

If a task tool is available, create one task per phase.

## Hard rules

- All edits happen in the worktree from Phase 0, never in the user's checkout.
- No production code changes, except removing test-only seams or dead helpers that a deletion orphaned (separate commit; changing public API needs approval).
- Without user approval: no new dependencies, and no changes to coverage thresholds, CI config, or hooks. Never update snapshots just to make them pass.
- Never delete or weaken a failing test to get green. Unskip and run a skipped test before judging it.
- Production machines and anything with external side effects (real accounts, sent messages, billing, shared data) need user approval. Check this before running any suite, including the baseline.

## Phase 0: Setup

1. Read the project instructions (`AGENTS.md`, `CLAUDE.md`, contributing docs) and how tests, lint, and type check are run.
2. Pick the PR target remote (`upstream` if it exists, else `origin`), find its default branch, and fetch it.
3. Create the branch `test/test-audit-YYYYMMDD` and a worktree from that fetched branch: `git worktree add -b <branch> .worktrees/<name> <remote>/<default>`, then move into it (with `EnterWorktree` if available). If that is unavailable or rejected, stay where you are and use absolute paths and `git -C <worktree>`. Keep git commands simple and separate, with literal arguments.
4. If `git check-ignore -q .worktrees` fails, add `.worktrees/` to `info/exclude` under `git rev-parse --git-common-dir`, not to the tracked `.gitignore`. Test runners in the main checkout may still discover tests under `.worktrees/`, so remove the worktree once the branch is pushed or no longer needed.

## Phase 1: Inventory and baseline

1. In the new worktree, install the project's already-declared dependencies with a lockfile-respecting command (the no-new-dependencies rule does not forbid this). Copy nothing secret from the main checkout.
2. List every source file and test file with `git ls-files`. This list is the accounting base for the whole run.
3. Run the whole suite with the repository's own commands, twice. Record pass/fail/skip, run time, flaky tests, and pre-existing failures. Run skipped tests too, in the worktree, and do not commit an un-skip before the test is judged.
4. Record per-file coverage only if the project already supports it; otherwise report it as "not measured".

If the suite cannot run, try to fix only the environment setup. If it still cannot, report and ask the user (non-interactive runs: stop). Never delete or merge without a runnable baseline.

If the project has no tests, the baseline is empty: skip delete and merge, and add tests. If it also has no test framework, adding one needs approval.

## Phase 2: Analysis

Analyze all code and all tests, split by module. For larger projects, use read-only sub-agents in parallel (at most 4 at once), each owning a module's sources and tests.

Keep a ledger in the scratchpad (a git-ignored path only if there is no scratchpad):

- Every source and test file is marked audited or unaudited. List unaudited ones; never treat them as deletable.
- Every test gets one verdict: `keep` / `delete` / `merge` / `repair` / `move`, with the regression it catches (or why none). Deletions and merges name the keeper test, if any.
- Every important untested behavior gets an `add` entry.

## Phase 3: Apply

Order: delete and merge, then repair, then add.

- A test that cannot name a realistic regression it catches is deleted, not kept "just in case". A test guarding a real contract with a weak assertion is repaired, not deleted.
- Before deleting or merging, read the keeper test itself. Similar names or overlapping coverage do not prove equivalence.
- Write new tests from the spec, docs, issues, or intended behavior, not from current output. Expected values are independent literals.
- Prioritize error paths, boundaries, malformed input, auth and security, data loss, concurrency, and regressions found in git history.
- Prefer real implementations or fakes; mock only external or slow boundaries. Test at the highest boundary that is still fast and deterministic. Extend an existing table or parameterized test before adding a near-duplicate.
- If a new test reveals a product bug, do not fix the product code and do not rewrite the expectation to match. Keep the test with the framework's expected-failure marker and a reason (in a comment if the marker takes no reason; use a skip that prints the reason only if the framework has no marker), and report it.

Commit on the branch when done, and after each later round of fixes (Conventional Commits, in the repository's declared language). If none is declared, follow the user's global language rules: ask when interactive; otherwise leave changes uncommitted and report the language as undetermined.

## Phase 4: Independent verification

Start a FRESH sub-agent (not a fork). Give it only the ledger, the diff, the repository, and the path to `criteria.md`. Run it in the foreground (wait for it). Ask it to refute the work:

- For each deletion and merge: what realistic bug is now undetected? Does the keeper really assert what the ledger claims?
- For each new or repaired test: is it tautological, verifying its own mock, or flaky?
- What gaps and deletion candidates were missed?

A finding is blocking if it is a deletion or merge that lets a realistic bug go undetected, a test that cannot fail or has a wrong expectation, or a flaky test. Fix blocking findings, then re-verify with another fresh sub-agent; stop after 3 rounds and report anything unresolved. Fix non-blocking findings when cheap, otherwise report them. Redo Phase 5 for every test changed after it ran.

## Phase 5: Prove the tests work

For every keeper that a deletion or merge relies on, and every new or repaired test: record `git diff`, break the production code, confirm the intended test fails for the intended reason, undo only the mutation (never `git checkout` / `git restore` on the file), and confirm `git diff` matches the recorded output. For an expected-failure test, confirm it fails because of the reported bug.

Use a mutation testing tool only if the project already has one, on the changed scope only; mutation score is not a KPI. Sub-agents that mutate code work in a private copy in a temporary directory (running no git write commands there), never concurrently in the same worktree.

## Phase 6: Run and loop

1. Run the full suite, lint, and type check. Repeat runs or use random order where supported to expose flakiness.
2. Compare with the baseline. Explain every per-file coverage drop: restore the lost contract or justify it.
3. Test in a real environment when mocks stand in for behavior that matters, or behavior depends on the OS, Docker, network, hardware, UI, or external services. Actually run it (container, VM such as through the `proxmox` skill, browser, real device). Report whatever could not be verified as unverified.

Loop back to Phases 3-5 until all completion criteria hold, for at most 3 iterations of Phases 3-6:

- Verification has no open blocking finding, and nothing changed after the last verification round (list any such change as unverified in the report; this criterion then counts as unmet).
- The suite is green except documented pre-existing failures and expected-failure bugs.
- Every mutation check was caught.
- No coverage drop is unexplained.
- Every file is accounted for (audited, or listed as unaudited).

After the third iteration, or as soon as a criterion cannot be met, stop looping and report the unmet criteria. The 3-round cap in Phase 4 counts across all iterations.

## Phase 7: Report and handoff

Make sure everything is committed (unless the commit language is undetermined), then report in the user's language:

- Test count and test lines before and after; coverage before and after.
- Deletions and merges grouped by reason; added tests; notable keeps.
- Suspected product bugs.
- Unmet criteria and unaudited or unverified items.
- Worktree path and branch.

Optionally suggest (do not apply) short test-writing rules for the project's `AGENTS.md` / `CLAUDE.md`.

The skill's scope ends here. Ask with AskUserQuestion whether to create a PR (options: create PR / keep branch only). Only if chosen, follow the normal PR flow in `~/.claude/docs/workflow.md`: pre-PR review, push via SSH, reviewer from `~/bin/gh-pr-reviewer.sh`, then `/pr-health-monitor`. Never merge. In non-interactive runs, stop after the report.

---
name: code-clarity
description: Use when writing, reviewing, or simplifying code where design clarity matters - a diff that adds a new field, state, error type, branch, type, interface, or config option; a design decision about who owns a behavior; code that is hard to read or has grown tangled; a cleanup or refactoring pass; or tests that mirror implementation instead of outcomes.
---

# Code Clarity

`$code-clarity [files or diff]`. If omitted, target the current working diff. The goal is fewer concepts, not more rules: every field, state, error type, branch, type, seam, and config option must earn its place. Examples in the references use TypeScript, Python, and Bash.

## Method

1. Establish the contract: what callers observe (inputs, outputs, side effects) and which failures they must react to differently.
2. Inventory every proposed concept (field, state, error type, branch, type, seam, config). For each ask (yes means drop it or keep it out): can it be derived from existing authoritative facts, does no caller behave differently because of it, can it stay private, can it be folded into an existing path or type, would deleting it leave no real supported scenario ambiguous or unsafe? If any answer is yes, do not add it as a new public concept; derive, privatize, fold, or delete instead. Only a concept with all "no" answers proceeds to the Decision gates, which remain the authority.
3. Collapse failures by recovery behavior (retry, fall back, report, abort). Keep diagnostic detail as data, not control flow.
4. Pick the smallest honest representation: derive instead of store, a closed set of cases instead of loose flags, a plain function instead of a class.
5. Give each behavior one path and one owner; callers ask the owner instead of re-implementing its rules.
6. Test behavior classes through the public entry point and assert outcomes, not call order or private helpers.
7. After correctness, run a deletion pass over the whole diff.

## Decision gates

Add the thing only when ALL conditions hold.

- State: it cannot be computed from existing facts, it has one named owner, and stale copies are impossible or detected.
- Error type: callers recover differently from it than from every existing type, the difference is visible in the contract, and a test can force that recovery.
- Branch: it produces a different observable outcome, the guarded situation can really occur, and a test can reach it.
- Abstraction: at least two real implementations or callers exist today, it hides a decision callers should not make, and its name states what it does.
- Seam: the dependency changes behavior in a way tests must control (time, network, filesystem, randomness) and no simpler substitute exists.

## Review verdicts

Label each questionable concept with one verdict: Delete (nothing observable changes without it), Derive (computable from existing facts), Fold (duplicates another concept or recovery path), Keep (passes the gates), Prove (unsure; write the scenario that would break without it, and if none exists treat it as Delete).

## References

Read the relevant file under `~/.agents/skills/code-clarity/` before working on the topic.

| Task | Read |
|---|---|
| Naming, splitting or merging functions, parameters, return shapes | `references/naming-and-functions.md` |
| Nesting, early exits, whether to introduce an abstraction | `references/control-flow-and-abstraction.md` |
| What to store, modeling states, grouping and handling failures | `references/state-and-errors.md` |
| Testability, choosing seams, outcome-focused tests | `references/seams-and-testing.md` |
| Splitting files, placing constants, configuration values | `references/files-and-constants.md` |
| Fitting into an unfamiliar codebase, matching local patterns | `references/repository-conventions.md` |

## Provenance

Adapted and condensed from a public, permissively licensed (MIT) code-readability agent skill, rewritten for this environment.

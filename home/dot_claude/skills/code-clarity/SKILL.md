---
name: code-clarity
description: Use when writing, reviewing, or simplifying code where design clarity matters - a diff that adds a new field, state, error type, branch, type, interface, or config option; a design decision about who owns a behavior; code that is hard to read or has grown tangled; a cleanup or refactoring pass; or tests that mirror implementation instead of outcomes. Aims for one owner per behavior, minimal derivable state, failures grouped by recovery behavior, small APIs, flat control flow, and tests that protect observable results.
---

# Code Clarity

The goal is fewer concepts, not more rules. Every field, state, error type, branch, type, seam, and config option is something a future reader must understand and keep consistent. Add one only when it earns its place.

Examples in the references use TypeScript, Python, and Bash. The principles are language-neutral.

## Working method

1. **Establish the contract.** Write down what callers observe: inputs, outputs, side effects, and which failures they must react to differently. If the contract is unclear, resolve that first; clean code for the wrong contract is waste.
2. **Inventory every proposed concept.** List each new field, state, error type, branch, type, seam, and config option. For each, ask:
   - Can it be derived from existing authoritative facts? (yes = derive it)
   - Does no caller behave differently because of it? (yes = drop it)
   - Can it stay private? (yes = keep it private)
   - Can it be folded into an existing path or type? (yes = fold it)
   - Would deleting it leave no real supported scenario ambiguous or unsafe? (yes = delete it)

   If any answer is yes, do not add it as a new public concept; derive, privatize, fold, or delete instead. Only a concept with five "no" answers proceeds to the Decision gates, which remain the authority for adding it.
3. **Collapse failures by recovery behavior.** Group failures by what the caller does next (retry, fall back, report, abort), not by where they came from. Keep diagnostic detail as data, not as control flow.
4. **Pick the smallest honest representation.** Prefer a value derived on demand over a stored copy, a plain function over a class, a closed set of cases over a free-form string, and a single data shape over parallel ones.
5. **One path, one owner.** Each behavior lives in exactly one place. Callers ask the owner; they do not re-implement its rules.
6. **Test behavior classes, not internals.** Cover each distinct outcome once through the public entry point. Do not assert call order or private helpers.
7. **Run a deletion pass after correctness.** Once the change works and tests pass, reread the whole diff and remove what is no longer pulling its weight (see the verdict table).

## Decision gates

Add the thing only when ALL listed conditions hold.

- **Add state** when: the value cannot be computed from existing facts at the point of use, AND it has a single named owner that updates it, AND stale or inconsistent copies are impossible or detected.
- **Add an error type** when: callers recover differently from it than from every existing type, AND the difference is visible in the contract, AND a test can force that distinct recovery.
- **Add a branch** when: it produces a different observable outcome, AND the situation it guards can really occur, AND a test can reach it.
- **Add an abstraction** (interface, base class, wrapper, option) when: at least two real, different implementations or callers exist today, AND the abstraction hides a decision the callers should not make, AND it has a name that states what it does.
- **Add a seam** (injection point, interface for tests) when: the dependency changes behavior in a way tests must control (time, network, filesystem, randomness), AND no simpler substitute exists.

## Review verdicts

Label each questionable concept in a diff with exactly one verdict.

| Verdict | Meaning | Typical action |
|---|---|---|
| Delete | Nothing observable changes without it | Remove it |
| Derive | The value is computable from existing facts | Replace the stored copy with a computation |
| Fold | It duplicates another concept or recovery path | Merge into the existing one |
| Keep | It passes the gates above | Leave it, optionally name the reason |
| Prove | Unsure whether it is needed | Write the scenario or test that would break without it; if none exists, treat as Delete |

## Which reference to read

| Task | Read |
|---|---|
| Naming things, splitting or merging functions, parameters, return shapes | `references/naming-and-functions.md` |
| Nesting, early exits, deciding whether to introduce an abstraction | `references/control-flow-and-abstraction.md` |
| Deciding what to store, modeling states, grouping and handling failures | `references/state-and-errors.md` |
| Making code testable, choosing seams, writing outcome-focused tests | `references/seams-and-testing.md` |
| Splitting files, placing constants, configuration values | `references/files-and-constants.md` |
| Fitting into an unfamiliar codebase, matching local patterns | `references/repository-conventions.md` |

## Provenance

Adapted and condensed from a public, permissively licensed (MIT) code-readability agent skill, rewritten for this environment.

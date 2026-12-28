# Test judgment criteria

## Three questions per test

1. **If this test is deleted, what realistic bug goes unnoticed?** Weigh that against its run time, flakiness, and maintenance cost.
2. If the implementation were subtly wrong, would this test still pass?
3. Does it survive a behavior-preserving refactor?

## Delete candidates

- Mirrors or transcribes the implementation.
- Computes the expected value with the code under test or its helpers.
- Has no assertion or cannot fail: `expect(true)`, self-comparison, "not null" or "does not throw" where that cannot happen.
- Verifies its own mock: the mock implements or returns the very behavior being asserted.
- Asserts internal call counts or arguments of private helpers.
- Re-checks what the type system, language, library, or framework already guarantees.
- Pins constants, config literals, or message wording that no consumer depends on.
- Greps source text where a behavioral check exists.
- Change detector or brittle snapshot that only ratifies current output.
- Duplicate, or subsumed by a stronger test.
- Over-split cases that belong in one table (merge them).
- Exists only to keep a test-only export, seam, or dead code alive.
- Development scaffolding, or a test of a removed feature.

## Repair candidates

- Guards a real contract with a weak or wrong assertion.
- The name promises more than the test asserts.
- Depends on date, time, ordering, or randomness. Assuming an order for unordered collections is a common flakiness cause in LLM-written tests.
- Over-mocks where a real implementation or fake works.
- Assertion roulette or magic numbers, only when they hurt diagnosis (never a delete reason by itself).

## Keep, even if slow or static

- Independent contracts for a public API, protocol, storage format, migration, security control, data protection, or release step.
- Observable call ordering, and delegation or argument forwarding when that is the contract.
- Regression tests for a failure that could credibly recur.

Using a mock, being skipped, being slow, or never having failed is not by itself a reason to delete.

## Structure smells

- Production code bent to satisfy useless tests (needless complexity, seams, injection points). Deleting the test lets the code be simplified.
- Copy-pasted setup, or the same instance construction repeated across tests.
- Casts such as `as any` used instead of building a real object.

## Hazards for the agent running the audit

- Writing tests that agree with the code instead of with the intended behavior.
- Happy-path bias.
- Editing tests or special-casing production code to get green.
- Coverage theater: executing lines without checking results.
- Over-generating tests. Every net addition needs a regression it catches.

## Disputed view

Some practitioners delete nearly all unit tests in favor of end-to-end tests. Do not do that by default: move coverage to a higher boundary only when the higher test demonstrably catches the same bug.

## Evidence basis

Research results come from specific setups; treat them as warning signs, not as general rates.

- [catnose99 on X](https://x.com/catnose99/status/2098238001403113924): a delete list and the "what realistic bug is missed" criterion.
- [arXiv 2602.00409](https://arxiv.org/abs/2602.00409): coding agents added mocks in 36% of test-changing commits, against 26% for other commits.
- [arXiv 2410.10628](https://arxiv.org/html/2410.10628v2): test smells in LLM-generated tests.
- [arXiv 2610.11835](https://arxiv.org/html/2610.11835): LLM-written regression tests often pin faulty behavior.
- [arXiv 2607.10277](https://arxiv.org/html/2607.10277v1): requirement-derived oracles (small pilot).
- [ACM 10.1145/3786583.3786919](https://dl.acm.org/doi/10.1145/3786583.3786919): flakiness of LLM-generated tests, including unordered collections.
- [arXiv 2501.12862](https://arxiv.org/abs/2501.12862): Meta ACH, mutation-guided test generation.
- [openclaw test-audit skill](https://github.com/openclaw/openclaw/blob/main/.agents/skills/test-audit/SKILL.md): evidence required per deletion.
- [session-orchestrator test-audit skill](https://github.com/Kanevry/session-orchestrator/blob/main/skills/test-audit/SKILL.md): ledger, mutation proof, preservation review.
- [lox's gist](https://gist.github.com/lox/9ef443646a4f5a70eadcb09e9b872445): keep conditions, and reading the keeper.
- [superpowers: writing good tests](https://github.com/obra/superpowers/blob/main/skills/test-driven-development/writing-good-tests.md): independent expected values, no change detectors.
- [RayFernando1337 on X](https://x.com/RayFernando1337/status/2102927565778522610): the E2E-first view.
- [henrytdowling on X](https://x.com/henrytdowling/status/2095200330166227286): refactoring code bent around useless tests.
- [test-hygiene skill](https://github.com/AlemTuzlak/skills/tree/main/skills/test-hygiene): casts and duplicated setup.

# Repository Conventions

Local consistency beats personal taste. Match what the codebase already does, then improve within that frame.

## Look before you write

Before adding a helper, type, or pattern, search for an existing one.

```bash
grep -rn "retry" --include='*.ts' src | head
rg -n "def parse_.*config" -t py
```

Reusing an existing helper is almost always smaller and safer than a new one. If you find a near-match, extend it only if the change keeps its callers correct.

## Follow the nearest pattern

Find a sibling file that does a similar job and mirror its structure, naming, error handling, and test layout. Do not introduce a second way to do the same thing (a new logging style, a new HTTP client, a different error shape) without a reason strong enough to migrate everything.

Avoid:

```ts
// the codebase uses fetch wrappers in src/http.ts
import axios from "axios";   // a second HTTP stack
```

Prefer calling the existing wrapper, even if it is slightly less convenient.

## Read the rules that apply

Check the nearest instruction files (contributor docs, agent instruction files, lint and formatter configs, CI definitions) for naming, language, commit, and test conventions. They override general advice in this skill.

## Respect the language and style of the area

- Follow the formatter and linter settings; do not hand-format against them.
- Match existing comment and docstring language and density.
- Keep error message wording and level consistent with neighbors.

## Keep changes scoped

A change should do one thing. Do not mix a behavior change with an unrelated rename or reformat; reviewers cannot separate them. If tidying is warranted, do it in its own commit.

```bash
git diff --stat   # does every touched file belong to this change?
```

## Do not fight the architecture

If the codebase layers code as entry point, service, storage, put new logic in the layer that owns it. Do not reach across layers for convenience. If the existing structure is wrong for the task, raise it explicitly rather than quietly working around it.

## Dependencies

Prefer the standard library or an already-installed dependency. Adding a new dependency for a few lines of code adds supply-chain and upgrade burden. If one is justified, pin it the way the repository pins others.

## Verify with the project's own commands

Run the repository's documented test, lint, and build commands rather than ad hoc ones, and confirm the result before calling the change done.

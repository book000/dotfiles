# Files and Constants

Organize by the reason things change together, and keep each fact in one place.

## Split files by responsibility, not by size

A long file with one clear job is fine. Split when a file mixes unrelated reasons to change (parsing, storage, presentation) or when readers must scroll past unrelated code to reach what they want.

Avoid:

```
utils.ts        # date helpers, string helpers, HTTP retry, color parsing
```

Prefer files named for what they own:

```
retry.ts
date-range.ts
```

A growing `utils` or `common` file is a sign that owners have not been found.

## Keep related things adjacent

Put a function next to the single place that uses it. Move it to shared code only when a second real caller appears. Order a file so the public entry point comes first and helpers follow in the order they are used.

## Name every meaningful literal once

Avoid:

```ts
if (retries > 3) fail();
setTimeout(poll, 5000);
// ...elsewhere
if (attempt >= 3) abort();
```

Prefer:

```ts
const MAX_RETRIES = 3;
const POLL_INTERVAL_MS = 5_000;
```

Include the unit in the name. Do not extract a constant for a value used once whose meaning is obvious (`i + 1`, `0`, `""`).

## Constants live near their owner

Put a constant in the module that owns the concept, not in a global `constants` file. A single shared constants file becomes a dumping ground and hides ownership.

## Configuration is a last resort

Every option is a concept someone must understand and test. Add a config value only when different deployments genuinely need different values today. Otherwise use a constant.

```python
# avoid: an env var nobody sets
TIMEOUT = float(os.environ.get("FETCH_TIMEOUT", "10"))
# prefer, until a deployment really needs to differ
FETCH_TIMEOUT_S = 10.0
```

When config is needed, read it once at the edge, validate it, and pass typed values inward. Do not scatter `process.env` or `os.environ` reads through the code.

## Bash

```bash
# avoid: magic values repeated
sleep 5; curl --max-time 5 "$url"
# prefer
readonly POLL_INTERVAL_S=5
sleep "$POLL_INTERVAL_S"
```

Define readonly constants at the top of the script. Take paths and hosts from named variables or arguments rather than embedding them in commands.

## Dead code

Delete unused files, exports, parameters, and constants. Version control remembers them; the reader should not have to.

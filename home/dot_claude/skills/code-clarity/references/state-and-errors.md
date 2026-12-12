# State and Errors

Less stored state means fewer ways to be wrong. Fewer error types means fewer recovery paths to test.

## Derive instead of store

Avoid a second field that must be kept in sync:

```ts
class Cart {
  items: Item[] = [];
  count = 0;            // must equal items.length
  isEmpty = true;       // must equal count === 0
}
```

Prefer:

```ts
class Cart {
  items: Item[] = [];
  get count() { return this.items.length; }
  get isEmpty() { return this.items.length === 0; }
}
```

Store a derived value only when computing it is measurably expensive, and then give it one owner that invalidates it.

## One source of truth for each fact

```python
# avoid: two flags that can disagree
self.is_loading = True
self.has_error = True
# prefer: one closed state
state: Literal["idle", "loading", "ready", "failed"]
```

Model states as a closed set so impossible combinations cannot be represented.

## Group failures by recovery behavior

Ask what the caller does next. Failures that lead to the same action share one path.

Avoid:

```python
class DnsError(Exception): ...
class TimeoutError_(Exception): ...
class ConnectionResetError_(Exception): ...
# every caller: except (DnsError, TimeoutError_, ConnectionResetError_): retry()
```

Prefer:

```python
class Transient(Exception):
    """Safe to retry."""
class Permanent(Exception):
    """Retrying will not help; report it."""
```

The original cause travels as `__cause__` or a message field for logs. It does not become a branch.

## Diagnostics are data, not control flow

```ts
// avoid
if (err.message.includes("ECONNRESET")) retry();
// prefer
class RetryableError extends Error { constructor(readonly cause: unknown) { super("retryable"); } }
```

Decide the category once, where the failure is first understood, and let callers switch on the category.

## Do not swallow, do not over-catch

Avoid blanket catches that hide bugs:

```python
try:
    run()
except Exception:
    pass
```

Catch the specific failures you can recover from. Let the rest propagate to a boundary that logs and reports. Translate errors at layer boundaries, not at every call.

## Validate at the boundary

Check untrusted input (user data, network, files) once where it enters. Inside the trusted core, rely on types and invariants instead of re-checking everywhere.

## Bash

```bash
# avoid: silent failure
cp "$src" "$dst"
# prefer: fail loudly, one handler
cp -- "$src" "$dst" || { echo "copy failed: $src" >&2; exit 1; }
```

Use a trap for cleanup rather than repeating cleanup after every failure point.

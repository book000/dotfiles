# Control Flow and Abstraction

Keep the main path flat and visible. Add structure only when two or more real cases need it.

## Exit early, keep the happy path unindented

Avoid:

```ts
function ship(order: Order) {
  if (order.paid) {
    if (order.items.length > 0) {
      if (!order.shipped) {
        doShip(order);
      }
    }
  }
}
```

Prefer:

```ts
function ship(order: Order) {
  if (!order.paid) return;
  if (order.items.length === 0) return;
  if (order.shipped) return;
  doShip(order);
}
```

Only keep an early exit that corresponds to a situation that can actually happen. A guard for an impossible state is a branch to delete.

## Merge branches that give the same answer

```python
# avoid
if status == "done":
    return "closed"
elif status == "cancelled":
    return "closed"
else:
    return "open"
# prefer
return "closed" if status in {"done", "cancelled"} else "open"
```

## Table or mapping over a long chain

```ts
// avoid: switch with ten cases that each return a constant
// prefer
const LABELS: Record<Level, string> = { low: "Low", mid: "Medium", high: "High" };
const label = LABELS[level];
```

A mapping is data; it can be read, tested, and extended without touching logic.

## Do not abstract on the first repeat

Two similar blocks are not yet a reason to merge them: merging near-identical code waits until the copies demonstrably change together (often by the third copy), but introducing a shared interface or option is allowed as soon as a second real use exists and the abstraction-gate conditions in SKILL.md are met. Premature sharing couples things that merely look alike.

Avoid:

```ts
interface Notifier { send(msg: string): void }
class SlackNotifier implements Notifier { ... }   // the only implementation
```

Prefer calling the one concrete function until a second real implementation exists.

## A wrapper must add something

Delete wrappers that only forward:

```python
def get_user(uid):           # avoid: adds nothing
    return repo.get_user(uid)
```

A wrapper earns its place if it hides a decision (retry policy, caching, error translation) that callers should not repeat.

## Inline single-use helpers, extract named ideas

Extract a block when naming it makes the caller easier to read, not merely to shorten a function. A 30-line function with a clear sequence is better than six tiny functions that must be read in a jumping order.

## Bash

```bash
# avoid: nested ifs
if [ -f "$f" ]; then
  if [ -r "$f" ]; then process "$f"; fi
fi
# prefer
[[ -r "$f" ]] || { echo "unreadable: $f" >&2; return 1; }
process "$f"
```

Use `set -euo pipefail` at the top of scripts, and `case` for multi-way string matching.

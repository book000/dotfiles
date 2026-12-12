# Seams and Testing

A seam is a place where behavior can be swapped. Put one only where behavior genuinely varies, and test outcomes through it.

## Place seams at real sources of variation

Common legitimate seams: the clock, randomness, the network, the filesystem, a subprocess. Everything else should be a plain call.

Avoid an interface for every class:

```ts
interface UserService {}          // one implementation, mocked in every test
interface UserRepository {}
```

Prefer injecting only what tests must control:

```ts
function isExpired(token: Token, now: Date = new Date()): boolean {
  return token.expiresAt <= now;
}
```

```python
def is_expired(token, now=None):
    now = now or datetime.now(timezone.utc)
    return token.expires_at <= now
```

A default argument is often a smaller seam than a dependency container.

## Assert outcomes, not call sequences

Avoid:

```ts
expect(repo.save).toHaveBeenCalledWith(user);
expect(mailer.send).toHaveBeenCalledTimes(1);
expect(order).toEqual(["validate", "save", "send"]);
```

This breaks on any harmless reordering and proves nothing about results.

Prefer checking what a caller can observe:

```ts
const saved = await register(input, deps);
expect(await deps.store.find(saved.id)).toMatchObject({ email: input.email });
expect(deps.outbox.messages).toEqual([expect.objectContaining({ to: input.email })]);
```

Use a small in-memory fake that behaves like the real thing, rather than a mock that records calls.

## One test per behavior class

Cover each distinct outcome once: success, each kind of recovery (retry, fallback, abort), and each boundary case. Do not write ten near-identical tests for one class. If two tests would pass and fail together, merge them.

```python
@pytest.mark.parametrize("raised,expected", [
    (TimeoutError(), "retried"),
    (PermissionError(), "reported"),
])
def test_fetch_recovery(raised, expected): ...
```

## Failures are tested by recovery, not by type name

Test that a transient failure is retried and a permanent one is reported. Do not add a test per underlying exception class that leads to the same recovery.

## Test through the public entry point

If a behavior can only be tested by reaching into private helpers, the helper may be a hidden concept that deserves its own owner, or the test is checking implementation detail.

## Bash

```bash
# stub an external command by putting a fake first on PATH
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
printf '#!/bin/sh\necho stubbed\n' > "$tmp/curl"; chmod +x "$tmp/curl"
PATH="$tmp:$PATH" run_script
```

Assert on exit status and output, and clean up everything the test created.

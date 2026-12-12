# Naming and Functions

A name is a tiny contract. A function is a named step the reader can trust without opening it.

## Name by role, not by type or history

Avoid:

```ts
const data = await fetchData();
const list2 = data.filter(x => x.flag);
```

Prefer:

```ts
const devices = await fetchDevices();
const onlineDevices = devices.filter(d => d.isOnline);
```

Avoid `tmp`, `data`, `info`, `manager`, `helper`, `util` unless the scope is three lines. A bare `Manager` or `Helper` usually means the owner of the behavior has not been found yet.

## Booleans read as questions

```python
# avoid
def check(user, flag): ...
# prefer
def is_eligible_for_refund(user, *, include_trial: bool) -> bool: ...
```

Use `is_`, `has_`, `can_`, `should_`. Never name a boolean after its negative (`not_ready`); double negatives break reading.

## Functions do one nameable thing

If you need "and" in the name, there are two functions, or one function with the wrong boundary. If you cannot name it without a vague verb (`handle`, `process`, `do`), the responsibility is not clear yet.

Avoid:

```ts
function processUser(user: User) { /* validate, save, email, log */ }
```

Prefer:

```ts
function registerUser(input: NewUser): User {
  const user = validateNewUser(input);
  const saved = saveUser(user);
  sendWelcomeEmail(saved);
  return saved;
}
```

The top-level function reads like an outline; each step is independently understandable.

## Keep parameter lists short and honest

Avoid flag parameters that switch the whole behavior:

```python
def export(rows, as_csv=False, as_json=False, pretty=False): ...
```

Prefer separate functions, or a single closed choice:

```python
def export_csv(rows): ...
def export_json(rows, *, pretty=False): ...
```

More than about three positional parameters usually means a missing value object. Introduce one only if the parameters always travel together.

## Return one honest shape

Avoid returning different kinds of things depending on the situation (`false` on failure, an object on success, `null` when empty).

```ts
// avoid
function find(id: string): Item | false | null
// prefer
function find(id: string): Item | undefined
```

## Bash

```bash
# avoid
f() { [ "$1" = y ] && do_it; }
# prefer
backup_if_enabled() {
  local enabled="$1"
  [[ "$enabled" == "yes" ]] || return 0
  run_backup
}
```

Name functions with a verb, quote every expansion, and declare variables `local`.

## Comments

Do not restate the code. Write a comment only for the reason something is surprising (a workaround, an external constraint, a non-obvious invariant). If a comment explains what a block does, extract it into a function with that name instead.

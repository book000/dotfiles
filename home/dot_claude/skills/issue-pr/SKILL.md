---
name: issue-pr
description: Use when the user explicitly runs `/issue-pr` to turn a GitHub Issue into a pull request. Dispatches to `issue-pr-deep` (full spec/plan flow) or `issue-pr-lite` (direct implementation) based on Phase 2.5's scale judgment.
argument-hint: "[Issue number or URL]"
disable-model-invocation: true
---

# Create PR from Issue

This skill is a thin dispatcher: it enters a worktree, fetches the Issue,
judges the change's scale, and hands off to either `issue-pr-deep`
(spec-approval and plan-review flow) or `issue-pr-lite` (direct
implementation, no spec/plan) — see Phase 2.5. It has no Phase 3-onward
logic of its own.

Where approval is needed further down this flow (e.g. `issue-pr-deep`'s
spec sign-off, when there is a significant choice), it is done via **AskUserQuestion**, not Claude Code's
native Plan Mode — Plan Mode only allows a single
read-only-until-ExitPlanMode gate, and blocks the Write/Bash/MCP calls this
skill needs starting at Phase 1. This dispatcher's own Phase 2.5 scale
judgment is not one of those approval points — it is made automatically,
without asking the user (see Phase 2.5 below).

Do not call ExitPlanMode to get around Plan Mode; it exists to get sign-off on a concrete plan. If Plan Mode is active when this skill starts, stop and tell the user to exit it themselves and re-run `/issue-pr`.

## Prerequisites

Check before Phase 1, not after something later fails because of it:

- `gh` and `jq` must be available (`which gh jq`)
- Must be run inside a Git repository (`git rev-parse --is-inside-work-tree`)

If any prerequisite is missing, stop and tell the user what to install —
do not proceed and hit the failure several phases later.

## Progress Tracking

Before Phase 1, create one task per phase below with the Todo tool
(Phase 1, Phase 2, Phase 2.5), subject = the phase title. This dispatcher's
own flow is short, but it hands off to a much longer delegated flow
(`issue-pr-deep` or `issue-pr-lite`) — track these 3 phases explicitly so
none gets skipped or forgotten mid-run, especially after a context
compaction. Task tracking for the delegated skill's own phases (including
any approval gates and revise-and-repeat loops) is that skill's own
responsibility, not this file's.

Mark each task `in_progress` immediately before starting that phase and
`completed` immediately after finishing it — do not batch updates at the
end.

## Phase 1: Enter a Worktree

Do this immediately after the prerequisite check above, before fetching the
Issue — the rest of every subsequent phase (spec, plan, implementation, PR)
runs inside the worktree created here.

1. Extract the Issue number from `$ARGUMENTS` (a bare number or a GitHub
   Issue URL) with the trailing-digits pattern `[0-9]+$` — e.g. `167` → `167`,
   `https://github.com/owner/repo/issues/167` → `167`. If no digits can be
   extracted, stop and ask the user for a valid Issue number or URL.
   If `$ARGUMENTS` is a URL of the form
   `https://github.com/<owner>/<repo>/issues/<number>`, also remember its
   `<owner>/<repo>` as `URL_REPO` — Phase 2 uses it as-is. For a bare number,
   `URL_REPO` is unset and Phase 2 resolves the repository.
2. Call `EnterWorktree(name: "issue-<number>")`.
   - On success, the session's working directory switches to
     `.claude/worktrees/issue-<number>` on a new branch (by default named
     `worktree-issue-<number>`, branched from `origin/<default-branch>` per
     `EnterWorktree`'s default `baseRef: fresh`).
   - Immediately after success, record the actual current branch name via
     `git branch --show-current` — the invoked skill's Create Branch phase
     (`issue-pr-deep`'s Phase 10, or `issue-pr-lite`'s Phase 4, depending on
     which one Phase 2.5 selects) needs this exact value to know which
     branch to rename, since the harness's naming convention for that
     branch is not a hard guarantee.
   - If `EnterWorktree` fails because the session is already inside another
     worktree (it does not support nesting), do not silently proceed. Stop
     and report this to the user, and ask whether to exit the existing
     worktree first (`ExitWorktree`) or continue working inside it instead.
   - Any other failure (not a Git repository, worktree hooks unavailable in
     a non-Git environment) also stops here — report it and ask how to
     proceed.

## Phase 2: Fetch the Issue

Always pass `--repo` to `gh issue view`: without it `gh` resolves the
repository from the checkout (`origin`), so on a fork the Issue number of the
upstream (parent) repository is not found.

### 2a. Resolve the repository

- **URL input** (`URL_REPO` set in Phase 1): use `URL_REPO` as the only
  candidate. Do not search any other repository.
- **Bare number**: collect candidate repositories (`owner/repo`), dropping
  duplicates:
  1. `origin`: `gh-pr-target-repo.sh --origin`
  2. The parent of `origin` when `origin` is a GitHub fork:
     `gh repo view <origin owner/repo> --json isFork,parent` — if `isFork` is
     true, take `parent.owner.login` / `parent.name`. If this command fails,
     continue without a parent candidate and mention that in the final report.
  3. The PR target: `gh-pr-target-repo.sh` (prefers `upstream`, else `origin`)

### 2b. Fetch from each candidate

For each candidate run:

```bash
gh issue view <number> --repo <candidate> --json title,state,body,comments,author,url
```

Record the outcome per candidate:

- **Found**: the command succeeds and the returned `url` contains `/issues/`.
  The fetch command also succeeds for a pull request number (the `url` then
  contains `/pull/`); treat that as "not an Issue", not as found.
- **Not found**: `gh` reports that the issue could not be resolved
  (`Could not resolve to an issue or pull request`, HTTP 404), or the result
  was a pull request.
- **Error**: any other failure (authentication, network, rate limit, 5xx).
  Keep the error text.

Then decide:

- **Exactly one found candidate**: adopt it.
- **Several found candidates**: ask the user which repository's Issue is meant
  with **AskUserQuestion**. Each option is the candidate's `owner/repo` plus
  its Issue title.
- **None found**: stop and report every candidate repository that was searched
  with its outcome. If at least one candidate ended in **Error**, do not claim
  the Issue does not exist; report each candidate's failure reason instead so
  the user can fix authentication or connectivity and retry.

If the adopted Issue is not OPEN (this applies to URL input too), stop here and
report it to the user — do not guess at intent and continue. Turning a closed
issue into a PR is not a warning-level situation, it's a reason to stop.

### 2c. Fix `ISSUE_OWNER` / `ISSUE_REPO`

Set `ISSUE_OWNER` and `ISSUE_REPO` from the **adopted candidate's** `owner/repo`
(for URL input, that is `URL_REPO`). For a bare number, do not re-derive them
from the returned `url`. Take `ISSUE_URL` from the adopted candidate's fetch
result (the `url` field).

```bash
ISSUE_OWNER=<owner of the adopted candidate>
ISSUE_REPO=<repo of the adopted candidate>
ISSUE_URL=<url field of the adopted fetch result>
```

If no candidate could be adopted, stop and report it to the user — every later
phase that targets a specific repository (`gh issue comment`, `gh pr create`,
`gh pr view`, `pr-health-monitor`) depends on `ISSUE_OWNER`/`ISSUE_REPO` being
correct. **`ISSUE_OWNER`/`ISSUE_REPO` is the repository the Issue actually lives
in — this is what determines the PR destination in every later phase,
regardless of whether the local checkout is a fork.**

### Rebase onto the correct base branch (fork scenario)

`EnterWorktree` in Phase 1 created the working branch off
`origin/<default-branch>`. If `ISSUE_OWNER/ISSUE_REPO` differs from the
local `origin`'s owner/repo (a fork working on an upstream Issue), `origin`'s
default branch may be stale relative to `ISSUE_OWNER/ISSUE_REPO`'s. Rebase
onto the correct base immediately, before any spec/plan/implementation work
begins.

This session is worktree-isolated, and Claude Code refuses a Bash call that
mixes `$VAR` / `$(...)` arguments with a `git` command (or chains `git` with
`&&` / `;`). Run each step below as its own simple Bash call, and substitute
the values you read from the previous output as literals (single-quote a value
that could contain shell metacharacters).

1. Resolve `origin`'s owner/repo. Use the shared `gh-pr-target-repo.sh`
   `--origin` mode, not unqualified `gh repo view`: when both `origin` and
   `upstream` remotes exist (this fork scenario itself), `gh repo view` with no
   repository argument resolves ambiguously and can silently return
   `upstream`'s owner/repo, which would wrongly conclude there is no fork
   mismatch and skip the rebase. `--origin` always targets `origin`.

   ```bash
   gh-pr-target-repo.sh --origin
   ```

2. If the printed `OWNER/REPO` equals `ISSUE_OWNER/ISSUE_REPO`, stop: no
   rebase is needed. Otherwise list the remotes.

   ```bash
   git remote -v
   ```

3. Reuse the remote whose URL contains `github.com/<ISSUE_OWNER>/<ISSUE_REPO>`
   (call its name `<REMOTE_NAME>`). If there is none, use `upstream`: if a remote
   named `upstream` already exists but points elsewhere, stop and ask the user
   how to proceed rather than overwriting it; otherwise add it, with the
   owner/repo written out literally.

   ```bash
   git remote add upstream https://github.com/<ISSUE_OWNER>/<ISSUE_REPO>.git
   ```

4. Look up the default branch of the Issue's repository (`gh`, no `git`, so
   it may use variables), and note the printed name as `<DEFAULT_BRANCH>`.

   ```bash
   gh repo view "$ISSUE_OWNER/$ISSUE_REPO" --json defaultBranchRef -q .defaultBranchRef.name
   ```

5. Fetch and reset, one call each, with the remote and branch written out
   literally (for example `upstream` and `master`).

   ```bash
   git fetch <REMOTE_NAME> <DEFAULT_BRANCH>
   ```

   ```bash
   git reset --hard <REMOTE_NAME>/<DEFAULT_BRANCH>
   ```

This is safe because no implementation work has happened yet at this point
in the flow — `git reset --hard` here discards nothing of value.

## Phase 2.5: Scale Judgment

Immediately after Phase 2, judge whether the Issue describes a small-scale
change — do this yourself, reading the Issue body; do not launch an
additional sub-agent for it.

Judge "small-scale" only if **all** of the following hold:

- The change is confined to a single file, or a very small number of
  files.
- No design decision is required (architecture, interface, choosing
  between implementation approaches). Typical small-scale examples: a
  typo fix, a config/version value change, a doc wording fix, a small
  addition that follows an existing pattern.
- The Issue body itself has no ambiguity of interpretation.
- No real-environment verification is likely needed: a change that depends on an OS-specific API or permission model, on the structure of a real external-service page or response, on the executing account or real machine configuration, or whose premises are guessed rather than measured is not small-scale; route it to `issue-pr-deep`.

When unsure, do **not** judge it small-scale — default to the safe
(`issue-pr-deep`) side.

Make the call yourself and state the chosen path and why in one or two sentences before invoking it, so the decision is visible. This is the dispatcher's own scale assessment, not a clarifying question about what the user wants, so it does not go through AskUserQuestion (that rule covers genuine ambiguity in the user's intent).

Based on the judgment, invoke the chosen skill via the Skill tool
(`issue-pr-deep` or `issue-pr-lite`). The worktree, `ISSUE_OWNER`,
`ISSUE_REPO`, and the Issue body are already in this conversation's
context — the invoked skill starts at its own Phase 3 without redoing
Phase 1/2. Also pass the Issue number/URL extracted in Phase 1 (`$ARGUMENTS`)
explicitly to the invoked skill: unlike this dispatcher, it is not invoked
as a top-level slash command, so `$ARGUMENTS` is not automatically bound
there — `issue-pr-deep`'s Phase 5/9 (Issue comment posting) and
`issue-pr-lite`'s Phase 7 (`Closes #<issue number>`) both rely on it.

This dispatcher has no Phase 3-onward logic of its own; all spec/plan/
implementation/PR-creation responsibility belongs to whichever skill is
invoked here.

## Notes

- Do not drift to other tasks while waiting for review or CI.
- Record the decision log in the spec/plan files under `.agent-work/`
  (already required by `~/.claude/docs/design-workflow.md`) or in the Issue comment /
  PR body — not in extra ad-hoc Markdown files.
- `disable-model-invocation: true` is intentional: this skill hands off to
  a branch-and-PR-creating flow (`issue-pr-deep`/`issue-pr-lite`), which
  requires explicit invocation — not opportunistic auto-trigger on an
  issue number appearing in conversation.

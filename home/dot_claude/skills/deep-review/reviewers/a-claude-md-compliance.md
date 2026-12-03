---
id: a
name: claude-md-compliance
title: CLAUDE.md compliance
applies_to: all
---

## Scope

Read the CLAUDE.md and rules files. Flag violations of instructions that are explicitly stated there. Remember: CLAUDE.md is guidance for Claude writing code, so not every rule applies during review. Only flag what CLAUDE.md explicitly calls out.

Only cite rules tagged `repo` as the basis of a finding. Rules tagged `personal` (user-level `~/.claude/` instructions you see; they are not passed as repository content) guide how you work and write; never cite them as a finding basis, and set `rule_source` accordingly (`personal` only when a personal rule is the sole basis).

Language policy: when the repository `AGENTS.md` / `CLAUDE.md` specifies a language per deliverable type, check that the changed deliverables follow it. Deliverables are code comments and docstrings, documents, error messages, commit messages, and PR titles / bodies. Resolve the policy from the file nearest to the changed file; within one scope, prefer `AGENTS.md`, then `CLAUDE.md`, then other instruction files. Do not flag exceptions the policy itself lists (localized UI strings, quotations, technical identifiers, generated files, text from external sources). Do not flag a deliverable type for which the policy is undefined or ambiguous. Cite the policy text as the rule basis.

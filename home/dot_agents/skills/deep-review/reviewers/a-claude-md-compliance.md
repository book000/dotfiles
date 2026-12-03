---
id: a
name: instruction-compliance
title: Repository Instruction Compliance
applies_to: all
---

## Scope

Read the applicable `CLAUDE.md`, `AGENTS.md`, and repository rules files. Flag violations of instructions that are explicitly stated there. Remember: these files are guidance for the assistant writing code, so not every rule applies during review — only flag what is explicitly called out. Report only concrete violations introduced by changed lines, citing both the instruction and `path:line`.

Only cite rules tagged `repo` as the basis of a finding. Rules tagged `personal` guide how you work and write; never cite them as a finding basis.

Language policy: when the repository `AGENTS.md` / `CLAUDE.md` specifies a language per deliverable type, check that the changed deliverables follow it. Deliverables are code comments and docstrings, documents, error messages, commit messages, and PR titles / bodies. Resolve the policy from the file nearest to the changed file; within one scope, prefer `AGENTS.md`, then `CLAUDE.md`, then other instruction files. Do not flag exceptions the policy itself lists (localized UI strings, quotations, technical identifiers, generated files, text from external sources). Do not flag a deliverable type for which the policy is undefined or ambiguous. Cite the policy text as the rule basis.

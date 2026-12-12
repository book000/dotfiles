#!/bin/bash
# code-clarity スキルの構成と、各所からの参照を検証する。

set -euo pipefail

echo "Testing code-clarity skill layout and references..."

FAILED=0
cd "$(dirname "$0")/../.."

ok() { echo "✅ $1"; }
ng() { echo "❌ $1"; FAILED=1; }

CLAUDE_DIR=home/dot_claude/skills/code-clarity
AGENTS_DIR=home/dot_agents/skills/code-clarity

for dir in "$CLAUDE_DIR" "$AGENTS_DIR"; do
  skill="$dir/SKILL.md"
  if [[ ! -f "$skill" ]]; then
    ng "$skill is missing"
    continue
  fi
  if grep -qx 'name: code-clarity' "$skill" && grep -q '^description: ' "$skill"; then
    ok "$skill has name and description"
  else
    ng "$skill lacks 'name: code-clarity' or 'description:' in its frontmatter"
  fi

  referenced=$({ grep -o 'references/[A-Za-z0-9._-]*\.md' "$skill" || true; } | sed 's|^references/||' | sort -u)
  present=$({ find "$dir/references" -maxdepth 1 -name '*.md' -printf '%f\n' 2>/dev/null || true; } | sort -u)
  if [[ -n "$referenced" && "$referenced" == "$present" ]]; then
    ok "$skill references exactly the files in $dir/references"
  else
    ng "$skill references [${referenced//$'\n'/ }] but $dir/references holds [${present//$'\n'/ }]"
  fi
done

# references は両ツリーで一致する (SKILL.md は Codex 向けに差があってよい)
if diff -r "$CLAUDE_DIR/references" "$AGENTS_DIR/references" > /dev/null; then
  ok "references/ is identical in the .claude and .agents trees"
else
  ng "references/ differs between $CLAUDE_DIR and $AGENTS_DIR"
fi

for f in \
  home/dot_claude/rules/coding-common.md \
  home/dot_claude/skills/issue-pr-deep/SKILL.md \
  home/dot_claude/skills/issue-pr-lite/SKILL.md \
  home/dot_agents/skills/issue-pr-deep/SKILL.md \
  home/dot_agents/skills/issue-pr-lite/SKILL.md; do
  if grep -q 'code-clarity' "$f"; then
    ok "$f references code-clarity"
  else
    ng "$f does not reference code-clarity"
  fi
done

if [[ $FAILED -ne 0 ]]; then
  echo "code-clarity skill tests failed"
  exit 1
fi
echo "All code-clarity skill tests passed"

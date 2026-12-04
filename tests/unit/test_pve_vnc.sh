#!/bin/bash
# pve-vnc.py の type 警告のユニットテスト
# pve-vnc.py は import できないため、接続前に終了する不正なアクション名を末尾に付けて実行し、標準エラーだけを検証する

set -euo pipefail

SCRIPT="home/dot_claude/skills/proxmox/scripts/pve-vnc.py"
FAILED=0

if [ ! -f "$SCRIPT" ]; then
  echo "❌ Script not found: $SCRIPT"
  exit 1
fi

WARN="pve-vnc: warning: type text contains symbols that may be mistyped on non-US guest keyboard layouts (use --no-warn to silence)"
BAD="pve-vnc: unknown action: 'bogus'"

# run_case NAME EXPECTED_STDERR ARGS...
run_case() {
  local name="$1" expected="$2"
  shift 2
  local actual rc=0
  actual=$(python3 -I "$SCRIPT" node 100 out.png "$@" 2>&1 >/dev/null) || rc=$?
  if [ "$rc" -ne 1 ]; then
    echo "❌ $name: expected exit 1, got $rc"
    FAILED=1
  elif [ "$actual" != "$expected" ]; then
    echo "❌ $name: unexpected stderr"
    printf 'expected:\n%s\nactual:\n%s\n' "$expected" "$actual"
    FAILED=1
  else
    echo "✅ $name"
  fi
}

run_case "plain text: no warning" "$BAD" type "echo hello" bogus
run_case "symbol: warning then continue" "$WARN"$'\n'"$BAD" type 'a*b' bogus
run_case "backslash: warning" "$WARN"$'\n'"$BAD" type 'a\b' bogus
run_case "--no-warn first: no warning" "$BAD" --no-warn type 'a*b' bogus
run_case "--no-warn not first: treated as unknown action" "pve-vnc: unknown action: '--no-warn'" key enter --no-warn type 'a*b' bogus
run_case "key with symbol-like name: no warning" "$BAD" key 'shift-_' bogus

exit $FAILED

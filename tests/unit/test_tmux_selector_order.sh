#!/bin/bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SELECTOR_SCRIPT="$ROOT_DIR/home/dot_bash_profile.d/executable_10-tmux-selector.sh"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT

mkdir -p "$TEST_DIR/bin" "$TEST_DIR/home"

cat > "$TEST_DIR/bin/tmux" <<'EOF'
#!/bin/bash

case "$1" in
  list-sessions)
    cat "$TMUX_TEST_SESSIONS"
    ;;
  list-panes)
    printf '%s\n' '%1 1'
    ;;
  show-environment)
    printf '%s\n' 'TMUX_PROJECT_DIR=/tmp'
    ;;
  display-message)
    case "${@: -1}" in
      '#{pane_current_command}') printf '%s\n' 'bash' ;;
      '#{pane_current_path}') printf '%s\n' '/tmp' ;;
    esac
    ;;
  attach-session)
    printf '%s\n' "$3" > "$TMUX_TEST_ATTACHED"
    ;;
esac
EOF

cat > "$TEST_DIR/bin/fzf" <<'EOF'
#!/bin/bash

cat > "$TMUX_FZF_CAPTURE"
awk -F '\t' '$2 == "SESSION" { print; exit }' "$TMUX_FZF_CAPTURE"
EOF

cat > "$TEST_DIR/bin/tput" <<'EOF'
#!/bin/bash

printf '%s\n' 80
EOF

chmod +x "$TEST_DIR/bin/tmux" "$TEST_DIR/bin/fzf" "$TEST_DIR/bin/tput"

unset SSH_CONNECTION || true
export PATH="$TEST_DIR/bin:$PATH"
export HOME="$TEST_DIR/home"
export TMUX_SELECTOR_DISABLE_AUTO=1
export TMUX_MIN_WIDTH=999
export TMUX_SESSION_DELAY=0
export TMUX_TEST_SESSIONS="$TEST_DIR/sessions"
export TMUX_FZF_CAPTURE="$TEST_DIR/fzf-input"
export TMUX_TEST_ATTACHED="$TEST_DIR/attached"

# shellcheck disable=SC1090,SC1091
source "$SELECTOR_SCRIPT"

fail() {
  echo "❌ $1 failed"
  shift
  printf '%s\n' "$@"
  exit 1
}

run_case() {
  local case_name="$1"
  local session_list="$2"
  local expected="$3"
  local expected_attach="$4"
  local actual attached

  printf '%s\n' "$session_list" > "$TMUX_TEST_SESSIONS"
  rm -f "$TMUX_FZF_CAPTURE" "$TMUX_TEST_ATTACHED"
  tmux_session_selector >/dev/null 2>&1

  actual="$(awk -F '\t' '$2 == "SESSION" { print $3 }' "$TMUX_FZF_CAPTURE")"
  attached="$(cat "$TMUX_TEST_ATTACHED")"
  [[ "$(head -n1 "$TMUX_FZF_CAPTURE" | cut -f2)" == NEW ]] ||
    fail "$case_name: new session option is listed first" "$(cat "$TMUX_FZF_CAPTURE")"
  ! grep -qx '' "$TMUX_FZF_CAPTURE" ||
    fail "$case_name: no blank entry" "$(cat "$TMUX_FZF_CAPTURE")"
  if [[ "$actual" == "$expected" && "$attached" == "$expected_attach:" ]]; then
    echo "✅ $case_name passed"
  else
    echo "❌ $case_name failed"
    echo "Expected session order:"
    printf '%s\n' "$expected"
    echo "Actual session order:"
    printf '%s\n' "$actual"
    echo "Expected attach target: $expected_attach:"
    echo "Actual attach target: $attached"
    return 1
  fi
}

run_case \
  'numeric session order' \
  $'10|0|1|0\n2|0|1|0\n1|0|1|0' \
  $'1\n2\n10' \
  '1'

run_case \
  'nonnumeric slots and order' \
  $'10|0|1|0\ncustom-a|0|1|0\n2|0|1|0\ncustom-b|0|1|0\n1|0|1|0' \
  $'1\ncustom-a\n2\ncustom-b\n10' \
  '1'

run_case \
  'numeric ties retain input order' \
  $'2|0|1|0\n02|0|1|0\n1|0|1|0' \
  $'1\n2\n02' \
  '1'

run_case \
  'nonnumeric names retain order' \
  $'agentctl-z|0|1|0\ncustom-a|0|1|0' \
  $'agentctl-z\ncustom-a' \
  'agentctl-z'

# --- 代替画面の切り替えを fzf より前に出す（クライアントの注入を発動させない）---

printf '%s\n' 'only|0|1|0' >"$TMUX_TEST_SESSIONS"

# 標準出力が端末でないときは出さない
tmux_session_selector >"$TEST_DIR/non-tty-out" 2>&1
[[ ! -s "$TEST_DIR/non-tty-out" ]] ||
  fail 'no screen switch when stdout is not a terminal' "$(od -An -c <"$TEST_DIR/non-tty-out")"
echo "✅ no screen switch when stdout is not a terminal passed"

if command -v python3 >/dev/null 2>&1; then
  mkdir -p "$TEST_DIR/pty-bin"
  cp "$TEST_DIR/bin/tmux" "$TEST_DIR/bin/tput" "$TEST_DIR/pty-bin/"
  cat >"$TEST_DIR/pty-bin/fzf" <<'FZF'
#!/bin/bash

printf 'FZF-STARTED' >&2
cat > /dev/null
exit 1
FZF
  chmod +x "$TEST_DIR/pty-bin/fzf" "$TEST_DIR/pty-bin/tmux" "$TEST_DIR/pty-bin/tput"
  export SELECTOR_SCRIPT PTY_BIN="$TEST_DIR/pty-bin"

  # 擬似端末でセレクターを動かし、出力に含まれる代替画面の切り替えと fzf 起動の順序を調べる
  run_in_pty() {
    TERM="$1" python3 -I - <<'PY'
import os, pty, subprocess

child_script = r'''
export PATH="$PTY_BIN:$PATH"
source "$SELECTOR_SCRIPT"
tmux_session_selector
'''
switch = b"\x1b[?1049h\x1b[?1049l"
master, slave = pty.openpty()
proc = subprocess.Popen(["bash", "-c", child_script], stdin=slave, stdout=slave, stderr=slave, start_new_session=True)
os.close(slave)
data = b""
try:
    while True:
        chunk = os.read(master, 4096)
        if not chunk:
            break
        data += chunk
except OSError:
    pass
proc.wait(timeout=10)
fzf_at = data.find(b"FZF-STARTED")
print("switch_count=%d switch_before_fzf=%s" % (data.count(b"\x1b[?1049"), 0 <= data.find(switch) < fzf_at))
PY
  }

  result="$(run_in_pty xterm-256color)"
  [[ "$result" == "switch_count=2 switch_before_fzf=True" ]] ||
    fail 'screen switch is emitted before fzf starts' "$result"
  echo "✅ screen switch is emitted before fzf starts passed"

  result="$(run_in_pty dumb)"
  [[ "$result" == "switch_count=0 switch_before_fzf=False" ]] ||
    fail 'no screen switch when TERM is dumb' "$result"
  echo "✅ no screen switch when TERM is dumb passed"
else
  echo "⏭️ screen switch tests skipped (python3 not found)"
fi

# 入力ガードの残骸（関数・環境変数・初期クエリの受け渡し）が残っていない
remnants='_tmux_gu''ard|TMUX_INPUT_GU''ARD|TMUX_SELECTOR_INI''TIAL|--que''ry='
if grep -En -- "$remnants" "$SELECTOR_SCRIPT" "${BASH_SOURCE[0]}"; then
  fail 'input guard remnants are gone' 'remnants found above'
fi
echo "✅ input guard remnants are gone passed"

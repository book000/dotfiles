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

printf '%s\n' "$@" > "$TMUX_FZF_ARGS"
cat > "$TMUX_FZF_CAPTURE"
IFS= read -r selected < "$TMUX_FZF_CAPTURE"
printf '%s\n' "$selected"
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
export TMUX_FZF_ARGS="$TEST_DIR/fzf-args"
export TMUX_TEST_ATTACHED="$TEST_DIR/attached"

# shellcheck disable=SC1090,SC1091
source "$SELECTOR_SCRIPT"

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

# --- 入力ガード（クライアントの自動入力が fzf に渡らないこと）---

fail() {
  echo "❌ $1 failed"
  shift
  printf '%s\n' "$@"
  exit 1
}

# 1,932 バイト相当の注入パターン: ` {` + CR で始まり、行末はすべて CR
make_injection() {
  local body='# Termius shell integration'
  printf ' {\r'
  while (( ${#body} < 1900 )); do
    body+=$'\r''__termius_hook() { printf "\033]133;A\007"; }'
  done
  printf '%s\r' "$body"
}

export TMUX_INPUT_GUARD_QUIET=0.2

# 注入のみ → 初期クエリは空で、未読バイトも残らない
export TMUX_INPUT_GUARD_MAX=3
rest="unset"
{ _tmux_guard_client_input >/dev/null; rest="$(cat)"; } < <(make_injection)
[[ -z "$TMUX_SELECTOR_INITIAL_QUERY" && -z "$rest" ]] \
  || fail 'injection is discarded' "query=[$TMUX_SELECTOR_INITIAL_QUERY]" "rest=[$rest]"
echo "✅ injection is discarded passed"

# 静止時間を過ぎてからの入力は捨てない
{ _tmux_guard_client_input >/dev/null; rest="$(cat)"; } < <(make_injection; sleep 0.6; printf q)
[[ -z "$TMUX_SELECTOR_INITIAL_QUERY" && "$rest" == "q" ]] \
  || fail 'input after the quiet period is kept' "query=[$TMUX_SELECTOR_INITIAL_QUERY]" "rest=[$rest]"
echo "✅ input after the quiet period is kept passed"

# 先行入力は捨てず、先頭 1 バイトを初期クエリへ、残りは未読のまま fzf へ渡す
{ _tmux_guard_client_input >/dev/null; rest="$(cat)"; } < <(printf ab; sleep 0.5)
[[ "$TMUX_SELECTOR_INITIAL_QUERY" == "a" && "$rest" == "b" ]] \
  || fail 'typeahead is kept' "query=[$TMUX_SELECTOR_INITIAL_QUERY]" "rest=[$rest]"
printf '%s\n' 'only|0|1|0' > "$TMUX_TEST_SESSIONS"
tmux_session_selector >/dev/null 2>&1
grep -Fxq -- '--query=a' "$TMUX_FZF_ARGS" \
  || fail 'typeahead is passed to fzf' "$(cat "$TMUX_FZF_ARGS")"
[[ -z "$TMUX_SELECTOR_INITIAL_QUERY" ]] \
  || fail 'initial query is cleared after use' "query=[$TMUX_SELECTOR_INITIAL_QUERY]"
echo "✅ typeahead is kept passed"

# 何も届かなくても待機窓の上限で戻る
export TMUX_INPUT_GUARD_MAX=0.3
start_us=${EPOCHREALTIME/[.,]/}
{ _tmux_guard_client_input >/dev/null; } < <(sleep 1.5)
elapsed_ms=$(( (${EPOCHREALTIME/[.,]/} - start_us) / 1000 ))
(( elapsed_ms >= 250 && elapsed_ms < 1000 )) \
  || fail 'guard returns at the window limit' "elapsed_ms=$elapsed_ms"
echo "✅ guard returns at the window limit passed"

# TMUX_INPUT_GUARD_MAX=0 では 1 バイトも読まない
export TMUX_INPUT_GUARD_MAX=0
status=0
{ _tmux_guard_client_input >"$TEST_DIR/guard-out" || status=$?; rest="$(cat)"; } < <(printf ab)
[[ "$status" == 1 && "$rest" == "ab" && ! -s "$TEST_DIR/guard-out" ]] \
  || fail 'guard is disabled by 0' "status=$status" "rest=[$rest]"
echo "✅ guard is disabled by 0 passed"

# 数値でない設定値では何も読まない
export TMUX_INPUT_GUARD_MAX=abc
status=0
{ _tmux_guard_client_input >/dev/null || status=$?; rest="$(cat)"; } < <(printf ab)
[[ "$status" == 1 && "$rest" == "ab" ]] \
  || fail 'guard is disabled by an invalid value' "status=$status" "rest=[$rest]"
echo "✅ guard is disabled by an invalid value passed"

# --- 端末問い合わせによる注入の誘発（注入の起点はサーバの最初の出力）---

CPR2=$'\e[1;1R\e[1;1R'

# ガードは待機窓の前に ESC[6n をちょうど 1 回出す
export TMUX_INPUT_GUARD_MAX=0.3
{ _tmux_guard_client_input >"$TEST_DIR/guard-out"; } < <(sleep 1)
[[ "$(od -An -c < "$TEST_DIR/guard-out" | tr -s ' ')" == " 033 [ 6 n" ]] \
  || fail 'guard emits one cursor position query' "$(od -An -c < "$TEST_DIR/guard-out")"
echo "✅ guard emits one cursor position query passed"

# 実機の記録と同じ並び（端末応答 2 回 + 注入）でも注入は破棄される
export TMUX_INPUT_GUARD_MAX=3
{ _tmux_guard_client_input >/dev/null; rest="$(cat)"; } < <(printf '%s' "$CPR2"; make_injection)
[[ -z "$TMUX_SELECTOR_INITIAL_QUERY" && -z "$rest" ]] \
  || fail 'injection after terminal responses is discarded' "query=[$TMUX_SELECTOR_INITIAL_QUERY]" "rest=[$rest]"
echo "✅ injection after terminal responses is discarded passed"

# 窓の内側で遅れて届く注入も破棄される
{ _tmux_guard_client_input >/dev/null; rest="$(cat)"; } < <(printf '%s' "$CPR2"; sleep 0.8; make_injection)
[[ -z "$TMUX_SELECTOR_INITIAL_QUERY" && -z "$rest" ]] \
  || fail 'delayed injection is discarded' "query=[$TMUX_SELECTOR_INITIAL_QUERY]" "rest=[$rest]"
echo "✅ delayed injection is discarded passed"

# 端末応答の後の先行入力は捨てない
{ _tmux_guard_client_input >/dev/null; rest="$(cat)"; } < <(printf '%sab' "$CPR2"; sleep 0.5)
[[ "$TMUX_SELECTOR_INITIAL_QUERY" == "a" && "$rest" == "b" ]] \
  || fail 'typeahead after terminal responses is kept' "query=[$TMUX_SELECTOR_INITIAL_QUERY]" "rest=[$rest]"
echo "✅ typeahead after terminal responses is kept passed"

# 矢印キー（ESC [ A）は端末応答ではなく、残骸をクエリに入れない
{ _tmux_guard_client_input >/dev/null; rest="$(cat)"; } < <(printf '\e[Ab'; sleep 0.5)
[[ -z "$TMUX_SELECTOR_INITIAL_QUERY" && "$rest" == "b" ]] \
  || fail 'arrow key is not a terminal response' "query=[$TMUX_SELECTOR_INITIAL_QUERY]" "rest=[$rest]"
echo "✅ arrow key is not a terminal response passed"

# デバイス属性応答の後の注入も破棄される
{ _tmux_guard_client_input >/dev/null; rest="$(cat)"; } < <(printf '\e[?1;2c'; make_injection)
[[ -z "$TMUX_SELECTOR_INITIAL_QUERY" && -z "$rest" ]] \
  || fail 'injection after a device attributes response is discarded' "query=[$TMUX_SELECTOR_INITIAL_QUERY]" "rest=[$rest]"
echo "✅ injection after a device attributes response is discarded passed"

# 擬似端末で、注入の破棄と tty 設定（icanon / echo）の復元を確認する
if command -v python3 >/dev/null 2>&1; then
  PTY_RESULT="$TEST_DIR/pty-result"
  export SELECTOR_SCRIPT PTY_RESULT
  python3 -I - <<'PY'
import os, pty, subprocess, sys, threading, time

injection = b" {\r# Termius shell integration\r" + b"x" * 1900 + b"\r"
child_script = r'''
export TMUX_SELECTOR_DISABLE_AUTO=1 TMUX_INPUT_GUARD_MAX=3 TMUX_INPUT_GUARD_QUIET=0.3
source "$SELECTOR_SCRIPT"
before="$(stty -a)"
_tmux_guard_client_input
after="$(stty -a)"
if [[ "$before" == "$after" ]]; then same=same; else same=changed; fi
printf 'query=[%s] tty=%s\n' "$TMUX_SELECTOR_INITIAL_QUERY" "$same" > "$PTY_RESULT"
'''
master, slave = pty.openpty()
proc = subprocess.Popen(["bash", "-c", child_script], stdin=slave, stdout=slave, stderr=slave, start_new_session=True)
os.close(slave)

def drain():
    try:
        while os.read(master, 4096):
            pass
    except OSError:
        pass

threading.Thread(target=drain, daemon=True).start()
time.sleep(0.5)
os.write(master, injection)
sys.exit(0 if proc.wait(timeout=10) == 0 else 1)
PY
  [[ "$(cat "$PTY_RESULT")" == "query=[] tty=same" ]] \
    || fail 'pty injection is discarded and tty is restored' "$(cat "$PTY_RESULT")"
  echo "✅ pty injection is discarded and tty is restored passed"

  rm -f "$PTY_RESULT"
  python3 -I - <<'PY'
import fcntl, os, pty, subprocess, sys, termios, threading, time

child_script = r'''
export TMUX_SELECTOR_DISABLE_AUTO=1 TMUX_INPUT_GUARD_MAX=2 TMUX_INPUT_GUARD_QUIET=0.3
source "$SELECTOR_SCRIPT"
before="$(stty -a)"
_tmux_guard_client_input
after="$(stty -a)"
if [[ "$before" == "$after" ]]; then same=same; else same=changed; fi
printf 'tty=%s\n' "$same" > "$PTY_RESULT"
'''
master, slave = pty.openpty()
proc = subprocess.Popen(
    ["bash", "-c", child_script], stdin=slave, stdout=slave, stderr=slave,
    start_new_session=True, preexec_fn=lambda: fcntl.ioctl(0, termios.TIOCSCTTY, 0))
os.close(slave)

def drain():
    try:
        while os.read(master, 4096):
            pass
    except OSError:
        pass

threading.Thread(target=drain, daemon=True).start()
time.sleep(0.5)
os.write(master, b"\x03")
proc.wait(timeout=10)
PY
  [[ "$(cat "$PTY_RESULT" 2>/dev/null)" == "tty=same" ]] \
    || fail 'ctrl-c in the guard window restores the tty' "$(cat "$PTY_RESULT" 2>/dev/null)"
  echo "✅ ctrl-c in the guard window restores the tty passed"
else
  echo "⏭️ pty injection test skipped (python3 not found)"
fi

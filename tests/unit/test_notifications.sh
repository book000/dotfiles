#!/bin/bash
# Discord 通知スクリプトのユニットテスト

set -euo pipefail

echo "Testing Discord notification scripts..."

FAILED=0

echo "Testing Codex completion hook returns valid Stop-hook JSON..."
TEST_HOME=$(mktemp -d)
COMPLETION_OUTPUT=$(HOME="$TEST_HOME" bash home/dot_codex/scripts/completion-notify/executable_notify-completion.sh <<'EOF'
{"session_id":"test-session","cwd":"/tmp/test","last_assistant_message":"done"}
EOF
)
if [[ "$COMPLETION_OUTPUT" != "{}" ]]; then
  echo "❌ Codex completion hook did not return an empty JSON object (got: $COMPLETION_OUTPUT)"
  FAILED=1
else
  echo "✅ Codex completion hook returned valid Stop-hook JSON"
fi
if grep -Fq 'tool_input' home/dot_codex/scripts/completion-notify/executable_notify-permission-request.sh; then
  echo "❌ Codex permission notification must not include tool input"
  FAILED=1
else
  echo "✅ Codex permission notification excludes tool input"
fi
rm -rf "$TEST_HOME"

echo "Testing Claude Code built-in usage-limit auto-continue is enabled..."
if jq -e '.autoContinueAtUsageLimit == true' home/dot_claude/private_settings.json >/dev/null; then
  echo "✅ Claude Code built-in usage-limit auto-continue is enabled"
else
  echo "❌ autoContinueAtUsageLimit must be true in Claude settings"
  FAILED=1
fi

echo "Testing Claude Code Claude-drafted feedback drafts are disabled..."
if jq -e '.feedbackDrafts == "off"' home/dot_claude/private_settings.json >/dev/null; then
  echo "✅ Claude Code Claude-drafted feedback drafts are disabled"
else
  echo "❌ feedbackDrafts must be \"off\" in Claude settings"
  FAILED=1
fi

echo "Testing legacy Claude limit-unlocked implementation is removed..."
if [ -e home/dot_claude/scripts/limit-unlocked ]; then
  echo "❌ Legacy Claude limit-unlocked implementation still exists"
  FAILED=1
else
  echo "✅ Legacy Claude limit-unlocked implementation is removed"
fi

echo "Testing Codex check-notify.sh is safely sourceable (no side effects)..."
TEST_HOME=$(mktemp -d)
if ! (
  HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    if declare -p STATE_FILE >/dev/null 2>&1; then
      echo "STATE_FILE should not be set when sourced" >&2
      exit 1
    fi
    if ! declare -F resolve_rollout_path >/dev/null 2>&1; then
      echo "resolve_rollout_path should be defined after sourcing" >&2
      exit 1
    fi
  '
); then
  echo "❌ Codex check-notify.sh executed main logic (or failed) when sourced"
  FAILED=1
else
  echo "✅ Codex check-notify.sh only defines functions when sourced"
fi
if [ -d "$TEST_HOME/.codex/scripts/limit-unlocked/data" ]; then
  echo "❌ Codex check-notify.sh created state directory as a side effect of sourcing"
  FAILED=1
fi
rm -rf "$TEST_HOME"

echo "Testing Codex check_limit_status parses a usage_limit_exceeded task_complete with a token_count resets_at..."
TEST_HOME=$(mktemp -d)
FIXTURE_JSONL="$TEST_HOME/fixture-rollout.jsonl"
cat > "$FIXTURE_JSONL" <<'EOF'
{"timestamp":"2026-08-02T11:47:20.000Z","type":"event_msg","payload":{"type":"token_count","info":{},"rate_limits":{"limit_id":"codex","limit_name":null,"primary":{"used_percent":100.0,"window_minutes":10080,"resets_at":1786165193},"secondary":null,"credits":{"has_credits":false,"unlimited":false,"balance":"0"},"individual_limit":null,"spend_control_reached":null,"plan_type":"plus","rate_limit_reached_type":null}}}
{"timestamp":"2026-08-02T11:47:24.660Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","last_agent_message":null,"error":{"message":"You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at Aug 8th, 2026 1:59 PM.","codex_error_info":"usage_limit_exceeded"},"started_at":1785671243,"completed_at":1785671244,"duration_ms":1410}}
EOF

RESULT=$(
  bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    check_limit_status "'"$FIXTURE_JSONL"'"
  '
)
IFS=$'\t' read -r is_limited reset_epoch reset_text turn_id <<< "$RESULT"

if [[ "$is_limited" != "1" ]]; then
  echo "❌ check_limit_status did not detect a usage_limit_exceeded task_complete (got: '$RESULT')"
  FAILED=1
else
  echo "✅ check_limit_status detected a usage_limit_exceeded task_complete"
fi

if [[ "$reset_epoch" != "1786165193" ]]; then
  echo "❌ check_limit_status did not use the token_count rate_limits.primary.resets_at epoch (got: '$reset_epoch')"
  FAILED=1
else
  echo "✅ check_limit_status used the token_count rate_limits.primary.resets_at epoch"
fi

if [[ "$reset_text" != *"usage limit"* ]]; then
  echo "❌ check_limit_status did not carry through the error message text (got: '$reset_text')"
  FAILED=1
else
  echo "✅ check_limit_status carried through the error message text"
fi

if [[ "$turn_id" != "t1" ]]; then
  echo "❌ check_limit_status did not carry through the task_complete turn_id (got: '$turn_id')"
  FAILED=1
else
  echo "✅ check_limit_status carried through the task_complete turn_id"
fi

echo "Testing Codex check_limit_status treats error:null task_complete as not limited..."
FIXTURE_JSONL_OK="$TEST_HOME/fixture-rollout-ok.jsonl"
cat > "$FIXTURE_JSONL_OK" <<'EOF'
{"timestamp":"2026-08-02T11:50:00.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t2","last_agent_message":"done","error":null,"started_at":1785671300,"completed_at":1785671301,"duration_ms":900}}
EOF

RESULT_OK=$(
  bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    check_limit_status "'"$FIXTURE_JSONL_OK"'"
  '
)

if [[ "$RESULT_OK" != $'0\t-\t-\t-' ]]; then
  echo "❌ check_limit_status incorrectly reported a limited state for an error:null task_complete (got: '$RESULT_OK')"
  FAILED=1
else
  echo "✅ check_limit_status correctly reported not-limited for an error:null task_complete"
fi

echo "Testing Codex check_limit_status clears a stale usage_limit_exceeded state after a later below-cap token_count..."
FIXTURE_JSONL_STALE_LIMIT="$TEST_HOME/fixture-rollout-stale-limit.jsonl"
cat > "$FIXTURE_JSONL_STALE_LIMIT" <<'EOF'
{"timestamp":"2026-08-02T11:47:24.660Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","last_agent_message":null,"error":{"message":"usage limit hit","codex_error_info":"usage_limit_exceeded"},"started_at":1785671243,"completed_at":1785671244,"duration_ms":1410}}
{"timestamp":"2026-08-08T05:00:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{},"rate_limits":{"primary":{"used_percent":1.0,"window_minutes":300,"resets_at":1786168800},"secondary":null}}}
EOF

RESULT_STALE_LIMIT=$(
  bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    check_limit_status "'"$FIXTURE_JSONL_STALE_LIMIT"'"
  '
)

if [[ "$RESULT_STALE_LIMIT" != $'0\t-\t-\t-' ]]; then
  echo "❌ check_limit_status did not clear a stale usage_limit_exceeded state (got: '$RESULT_STALE_LIMIT')"
  FAILED=1
else
  echo "✅ check_limit_status cleared a stale usage_limit_exceeded state"
fi

rm -rf "$TEST_HOME"

echo "Testing Codex resolve_rollout_path discovers the rollout jsonl via /proc fd scan and picks the newest mtime..."
TEST_HOME=$(mktemp -d)
TEST_HOME=$(readlink -f "$TEST_HOME") # /proc/<pid>/fd の readlink -f 結果と文字列比較できるよう正規化する
TEST_BIN_DIR=$(mktemp -d)
mkdir -p "$TEST_HOME/.codex/sessions/2026/08/02"

OLD_ROLLOUT="$TEST_HOME/.codex/sessions/2026/08/02/rollout-1785660000-old.jsonl"
NEW_ROLLOUT="$TEST_HOME/.codex/sessions/2026/08/02/rollout-1785671200-new.jsonl"
echo '{}' > "$OLD_ROLLOUT"
touch -d "-1 hour" "$OLD_ROLLOUT"
echo '{}' > "$NEW_ROLLOUT"

# 実際に fd を開いたまま維持するバックグラウンドプロセスを立て、fd スキャンが
# 実プロセスの /proc/<pid>/fd を正しく辿れることを end-to-end で検証する
# (同一 pid が複数の rollout fd を開いたままにする、という実運用のケースを再現する)。
# 新しい方の rollout を若い fd 番号(3)に、古い方を後の fd 番号(4)に割り当てることで、
# /proc/<pid>/fd の走査順(数字の小さい順)と mtime の新旧が逆になるようにし、
# 「単に最後に見つかったものを採用する」実装ではこのテストを通せないようにする
bash -c "exec 3<'$NEW_ROLLOUT' 4<'$OLD_ROLLOUT'; sleep 60" &
FAKE_CODEX_PID=$!
sleep 0.2

cat > "$TEST_BIN_DIR/tmux" <<EOF
#!/bin/bash
if [[ "\$1" == "display-message" ]]; then
  echo "$FAKE_CODEX_PID"
  exit 0
fi
exit 1
EOF
chmod +x "$TEST_BIN_DIR/tmux"

RESULT=$(
  PATH="$TEST_BIN_DIR:$PATH" HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    resolve_rollout_path "dummy-session"
  '
)

kill "$FAKE_CODEX_PID" 2>/dev/null || true
wait "$FAKE_CODEX_PID" 2>/dev/null || true

if [[ "$RESULT" != "$NEW_ROLLOUT" ]]; then
  echo "❌ resolve_rollout_path did not pick the rollout jsonl with the newest mtime via /proc fd scan (got: '$RESULT', want: '$NEW_ROLLOUT')"
  FAILED=1
else
  echo "✅ resolve_rollout_path discovered the rollout jsonl via /proc fd scan and picked the newest mtime"
fi

rm -rf "$TEST_HOME" "$TEST_BIN_DIR"

echo "Testing Codex resolve_rollout_path prefers the root session rollout over a newer subagent rollout..."
TEST_HOME=$(mktemp -d)
TEST_HOME=$(readlink -f "$TEST_HOME")
TEST_BIN_DIR=$(mktemp -d)
mkdir -p "$TEST_HOME/.codex/sessions/2026/08/02"

ROOT_ROLLOUT="$TEST_HOME/.codex/sessions/2026/08/02/rollout-root.jsonl"
SUBAGENT_ROLLOUT="$TEST_HOME/.codex/sessions/2026/08/02/rollout-subagent.jsonl"
printf '%s\n' '{"type":"session_meta","payload":{"id":"root","session_id":"root","source":"cli","thread_source":"user"}}' > "$ROOT_ROLLOUT"
touch -d "-1 minute" "$ROOT_ROLLOUT"
printf '%s\n' '{"type":"session_meta","payload":{"id":"subagent","session_id":"root","source":{"subagent":{}},"thread_source":"subagent"}}' > "$SUBAGENT_ROLLOUT"

bash -c "exec 3<'$SUBAGENT_ROLLOUT' 4<'$ROOT_ROLLOUT'; sleep 60" &
FAKE_CODEX_PID=$!
sleep 0.2

cat > "$TEST_BIN_DIR/tmux" <<EOF
#!/bin/bash
if [[ "\$1" == "display-message" ]]; then
  echo "$FAKE_CODEX_PID"
  exit 0
fi
exit 1
EOF
chmod +x "$TEST_BIN_DIR/tmux"

RESULT_ROOT=$(
  PATH="$TEST_BIN_DIR:$PATH" HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    resolve_rollout_path "dummy-session"
  '
)

kill "$FAKE_CODEX_PID" 2>/dev/null || true
wait "$FAKE_CODEX_PID" 2>/dev/null || true

if [[ "$RESULT_ROOT" != "$ROOT_ROLLOUT" ]]; then
  echo "❌ resolve_rollout_path preferred a newer subagent rollout over the root session rollout (got: '$RESULT_ROOT', want: '$ROOT_ROLLOUT')"
  FAILED=1
else
  echo "✅ resolve_rollout_path preferred the root session rollout over a newer subagent rollout"
fi

rm -rf "$TEST_HOME" "$TEST_BIN_DIR"

echo "Testing Codex resolve_rollout_path falls back to the shared app-server daemon's fd when the pane's own codex --remote client holds no rollout fd..."
TEST_HOME=$(mktemp -d)
TEST_HOME=$(readlink -f "$TEST_HOME")
TEST_BIN_DIR=$(mktemp -d)
mkdir -p "$TEST_HOME/.codex/sessions/2026/08/02"

PANE_CWD="/fake/project/path"
DAEMON_ROLLOUT="$TEST_HOME/.codex/sessions/2026/08/02/rollout-daemon.jsonl"
printf '%s\n%s\n' \
  '{"type":"session_meta","payload":{"id":"daemon-thread","session_id":"daemon-thread","source":"cli","thread_source":"user"}}' \
  "{\"type\":\"event_msg\",\"payload\":{\"type\":\"note\",\"text\":\"working in $PANE_CWD\"}}" \
  > "$DAEMON_ROLLOUT"

# daemon プロセス: rollout fd を保持するが pane の子孫ではない
# (`codex()` ラッパーが接続する共有 app-server --remote-control daemon を模す)
bash -c "exec 3<'$DAEMON_ROLLOUT'; sleep 60" &
DAEMON_PID=$!

cat > "$TEST_BIN_DIR/codex" <<'EOF'
#!/bin/bash
sleep 60
EOF
chmod +x "$TEST_BIN_DIR/codex"

# pane プロセス: codex --remote クライアントを子に持つが、そのクライアント自身は
# rollout fd を一切開かない(daemon に接続するだけの薄いクライアントを模す)
cat > "$TEST_BIN_DIR/pane-launcher.sh" <<EOF
#!/bin/bash
"$TEST_BIN_DIR/codex" --remote unix:// --yolo &
wait
EOF
chmod +x "$TEST_BIN_DIR/pane-launcher.sh"
"$TEST_BIN_DIR/pane-launcher.sh" &
PANE_PID=$!
sleep 0.3

cat > "$TEST_BIN_DIR/pgrep" <<EOF
#!/bin/bash
echo "$DAEMON_PID"
EOF
chmod +x "$TEST_BIN_DIR/pgrep"

cat > "$TEST_BIN_DIR/tmux" <<EOF
#!/bin/bash
if [[ "\$1" == "display-message" ]]; then
  for arg in "\$@"; do
    case "\$arg" in
      *pane_current_path*) echo "$PANE_CWD"; exit 0 ;;
    esac
  done
  echo "$PANE_PID"
  exit 0
fi
exit 1
EOF
chmod +x "$TEST_BIN_DIR/tmux"

RESULT=$(
  PATH="$TEST_BIN_DIR:$PATH" HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    resolve_rollout_path "dummy-session"
  '
)

kill "$PANE_PID" "$DAEMON_PID" 2>/dev/null || true
wait "$PANE_PID" "$DAEMON_PID" 2>/dev/null || true

if [[ "$RESULT" != "$DAEMON_ROLLOUT" ]]; then
  echo "❌ resolve_rollout_path did not fall back to the daemon's rollout fd (got: '$RESULT', want: '$DAEMON_ROLLOUT')"
  FAILED=1
else
  echo "✅ resolve_rollout_path fell back to the shared app-server daemon's rollout fd, filtered by pane cwd"
fi

rm -rf "$TEST_HOME" "$TEST_BIN_DIR"

echo "Testing Codex resolve_rollout_path's daemon-fallback cwd filter does not match a rollout that only mentions a deeper subdirectory of the pane's cwd..."
TEST_HOME=$(mktemp -d)
TEST_HOME=$(readlink -f "$TEST_HOME")
TEST_BIN_DIR=$(mktemp -d)
mkdir -p "$TEST_HOME/.codex/sessions/2026/08/02"

PANE_CWD="/fake/project/path"
UNRELATED_ROLLOUT="$TEST_HOME/.codex/sessions/2026/08/02/rollout-unrelated.jsonl"
printf '%s\n%s\n' \
  '{"type":"session_meta","payload":{"id":"unrelated-thread","session_id":"unrelated-thread","source":"cli","thread_source":"user"}}' \
  "{\"type\":\"event_msg\",\"payload\":{\"type\":\"note\",\"text\":\"working in ${PANE_CWD}/subdir/deep\"}}" \
  > "$UNRELATED_ROLLOUT"

# daemon プロセス: pane の cwd の "より深いサブディレクトリ" だけを含む、無関係なセッションの
# rollout fd を保持する(cwd の単純な部分一致では誤って一致してしまうケース)
bash -c "exec 3<'$UNRELATED_ROLLOUT'; sleep 60" &
DAEMON_PID=$!

cat > "$TEST_BIN_DIR/codex" <<'EOF'
#!/bin/bash
sleep 60
EOF
chmod +x "$TEST_BIN_DIR/codex"

cat > "$TEST_BIN_DIR/pane-launcher.sh" <<EOF
#!/bin/bash
"$TEST_BIN_DIR/codex" --remote unix:// --yolo &
wait
EOF
chmod +x "$TEST_BIN_DIR/pane-launcher.sh"
"$TEST_BIN_DIR/pane-launcher.sh" &
PANE_PID=$!
sleep 0.3

cat > "$TEST_BIN_DIR/pgrep" <<EOF
#!/bin/bash
echo "$DAEMON_PID"
EOF
chmod +x "$TEST_BIN_DIR/pgrep"

cat > "$TEST_BIN_DIR/tmux" <<EOF
#!/bin/bash
if [[ "\$1" == "display-message" ]]; then
  for arg in "\$@"; do
    case "\$arg" in
      *pane_current_path*) echo "$PANE_CWD"; exit 0 ;;
    esac
  done
  echo "$PANE_PID"
  exit 0
fi
exit 1
EOF
chmod +x "$TEST_BIN_DIR/tmux"

RESULT_NESTED_DIR=$(
  PATH="$TEST_BIN_DIR:$PATH" HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    if resolve_rollout_path "dummy-session"; then
      :
    else
      printf "%s\n" not-resolved
    fi
  '
)

kill "$PANE_PID" "$DAEMON_PID" 2>/dev/null || true
wait "$PANE_PID" "$DAEMON_PID" 2>/dev/null || true

if [[ "$RESULT_NESTED_DIR" != "not-resolved" ]]; then
  echo "❌ resolve_rollout_path's cwd filter matched a rollout that only mentions a deeper subdirectory of the pane's cwd (got: '$RESULT_NESTED_DIR')"
  FAILED=1
else
  echo "✅ resolve_rollout_path's cwd filter correctly rejected a rollout that only mentions a deeper subdirectory of the pane's cwd"
fi

rm -rf "$TEST_HOME" "$TEST_BIN_DIR"

echo "Testing Codex resolve_rollout_path does not fall back to the daemon for a non-codex pane, even if its cwd happens to match daemon rollout content..."
TEST_HOME=$(mktemp -d)
TEST_HOME=$(readlink -f "$TEST_HOME")
TEST_BIN_DIR=$(mktemp -d)
mkdir -p "$TEST_HOME/.codex/sessions/2026/08/02"

PANE_CWD="/fake/project/path"
DAEMON_ROLLOUT="$TEST_HOME/.codex/sessions/2026/08/02/rollout-daemon.jsonl"
printf '%s\n%s\n' \
  '{"type":"session_meta","payload":{"id":"daemon-thread","session_id":"daemon-thread","source":"cli","thread_source":"user"}}' \
  "{\"type\":\"event_msg\",\"payload\":{\"type\":\"note\",\"text\":\"working in $PANE_CWD\"}}" \
  > "$DAEMON_ROLLOUT"

bash -c "exec 3<'$DAEMON_ROLLOUT'; sleep 60" &
DAEMON_PID=$!

cat > "$TEST_BIN_DIR/claude" <<'EOF'
#!/bin/bash
sleep 60
EOF
chmod +x "$TEST_BIN_DIR/claude"

# pane プロセス: codex ではない別 CLI (claude) のセッションを模す。
# cwd が daemon の rollout 内容とたまたま一致していても、daemon フォールバックの
# 対象になってはならない
cat > "$TEST_BIN_DIR/pane-launcher.sh" <<EOF
#!/bin/bash
"$TEST_BIN_DIR/claude" --permission-mode auto &
wait
EOF
chmod +x "$TEST_BIN_DIR/pane-launcher.sh"
"$TEST_BIN_DIR/pane-launcher.sh" &
PANE_PID=$!
sleep 0.3

cat > "$TEST_BIN_DIR/pgrep" <<EOF
#!/bin/bash
echo "$DAEMON_PID"
EOF
chmod +x "$TEST_BIN_DIR/pgrep"

cat > "$TEST_BIN_DIR/tmux" <<EOF
#!/bin/bash
if [[ "\$1" == "display-message" ]]; then
  for arg in "\$@"; do
    case "\$arg" in
      *pane_current_path*) echo "$PANE_CWD"; exit 0 ;;
    esac
  done
  echo "$PANE_PID"
  exit 0
fi
exit 1
EOF
chmod +x "$TEST_BIN_DIR/tmux"

RESULT_NON_CODEX=$(
  PATH="$TEST_BIN_DIR:$PATH" HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    if resolve_rollout_path "dummy-session"; then
      :
    else
      printf "%s\n" not-resolved
    fi
  '
)

kill "$PANE_PID" "$DAEMON_PID" 2>/dev/null || true
wait "$PANE_PID" "$DAEMON_PID" 2>/dev/null || true

if [[ "$RESULT_NON_CODEX" != "not-resolved" ]]; then
  echo "❌ resolve_rollout_path wrongly matched a non-codex pane to the daemon's rollout via cwd content (got: '$RESULT_NON_CODEX')"
  FAILED=1
else
  echo "✅ resolve_rollout_path correctly refused to resolve a non-codex pane against the daemon's rollouts"
fi

rm -rf "$TEST_HOME" "$TEST_BIN_DIR"

echo "Testing Codex check_limit_status reports status=2 (undetermined) when jq fails to parse the scanned window..."
TEST_HOME=$(mktemp -d)
FIXTURE_JSONL_BROKEN="$TEST_HOME/fixture-rollout-broken.jsonl"
printf '{not valid json\n' > "$FIXTURE_JSONL_BROKEN"

RESULT_BROKEN=$(
  bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    check_limit_status "'"$FIXTURE_JSONL_BROKEN"'"
  '
)

if [[ "$RESULT_BROKEN" != $'2\t-\t-\t-' ]]; then
  echo "❌ check_limit_status did not report status=2 for an unparseable jsonl window (got: '$RESULT_BROKEN')"
  FAILED=1
else
  echo "✅ check_limit_status reported status=2 (undetermined) instead of silently treating a parse failure as not-limited"
fi
rm -rf "$TEST_HOME"

echo "Testing Codex check_limit_status prefers the rate-limit window actually at 100% used_percent over an unconditional primary preference..."
TEST_HOME=$(mktemp -d)
FIXTURE_JSONL_SECONDARY="$TEST_HOME/fixture-rollout-secondary.jsonl"
cat > "$FIXTURE_JSONL_SECONDARY" <<'EOF'
{"timestamp":"2026-08-02T11:47:20.000Z","type":"event_msg","payload":{"type":"token_count","info":{},"rate_limits":{"limit_id":"codex","limit_name":null,"primary":{"used_percent":40.0,"window_minutes":300,"resets_at":1111111111},"secondary":{"used_percent":100.0,"window_minutes":10080,"resets_at":2222222222},"credits":{"has_credits":false,"unlimited":false,"balance":"0"},"individual_limit":null,"spend_control_reached":null,"plan_type":"plus","rate_limit_reached_type":null}}}
{"timestamp":"2026-08-02T11:47:24.660Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","last_agent_message":null,"error":{"message":"usage limit hit","codex_error_info":"usage_limit_exceeded"},"started_at":1785671243,"completed_at":1785671244,"duration_ms":1410}}
EOF

RESULT_SECONDARY=$(
  bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    check_limit_status "'"$FIXTURE_JSONL_SECONDARY"'"
  '
)
IFS=$'\t' read -r _ reset_epoch_secondary _ _ <<< "$RESULT_SECONDARY"

if [[ "$reset_epoch_secondary" != "2222222222" ]]; then
  echo "❌ check_limit_status did not prefer the secondary window's resets_at even though only secondary is at 100% used_percent (got: '$reset_epoch_secondary')"
  FAILED=1
else
  echo "✅ check_limit_status preferred the at-cap secondary window's resets_at over an unconditional primary preference"
fi
rm -rf "$TEST_HOME"

echo "Testing Codex goal_resume_required fails safely when the rollout window contains malformed JSON..."
TEST_HOME=$(mktemp -d)
FIXTURE_JSONL_GOAL_PARSE_ERROR="$TEST_HOME/fixture-rollout-goal-parse-error.jsonl"
cat > "$FIXTURE_JSONL_GOAL_PARSE_ERROR" <<'EOF'
{"timestamp":"2026-08-08T05:00:00.000Z","type":"event_msg","payload":{"type":"thread_goal_updated","threadId":"thread-1","goal":{"threadId":"thread-1","objective":"finish the task","status":"usageLimited","tokensUsed":100,"timeUsedSeconds":60,"createdAt":1,"updatedAt":2}}}
{not-json
EOF

RESULT_GOAL_PARSE_ERROR=$(
  HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    if goal_resume_required "'"$FIXTURE_JSONL_GOAL_PARSE_ERROR"'"; then
      printf "%s\n" required
    else
      printf "%s\n" not-required
    fi
  '
)
if [[ "$RESULT_GOAL_PARSE_ERROR" != "not-required" ]]; then
  echo "❌ goal_resume_required treated a malformed rollout as safely resumable (got: '$RESULT_GOAL_PARSE_ERROR')"
  FAILED=1
else
  echo "✅ goal_resume_required failed safely on malformed rollout JSON"
fi
rm -rf "$TEST_HOME"

echo "Testing Codex resume_session keeps the generic resume message for a non-goal session..."
TEST_HOME=$(mktemp -d)
FIXTURE_JSONL_NON_GOAL="$TEST_HOME/fixture-rollout-non-goal.jsonl"
cat > "$FIXTURE_JSONL_NON_GOAL" <<'EOF'
{"timestamp":"2026-08-08T05:00:00.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","last_agent_message":null,"error":{"message":"usage limit hit","codex_error_info":"usage_limit_exceeded"},"started_at":1,"completed_at":2,"duration_ms":1000}}
EOF

RESULT_NON_GOAL_RESUME=$(
  HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    resolve_rollout_path() { printf "%s\n" "'"$FIXTURE_JSONL_NON_GOAL"'"; }
    sleep() { :; }
    tmux() { printf "%s\n" "$*"; }
    resume_session "sess-1"
  '
)
EXPECTED_NON_GOAL_RESUME="send-keys -t sess-1: <system-reminder>Codex's rate limit has been lifted. Continue the task you were working on before the interruption.</system-reminder>"
EXPECTED_NON_GOAL_RESUME="${EXPECTED_NON_GOAL_RESUME}"$'\n'"send-keys -t sess-1: Enter"
if [[ "$RESULT_NON_GOAL_RESUME" != "$EXPECTED_NON_GOAL_RESUME" ]]; then
  echo "❌ resume_session changed the non-goal resume input unexpectedly (got: '$RESULT_NON_GOAL_RESUME')"
  FAILED=1
else
  echo "✅ resume_session kept the generic resume message for a non-goal session"
fi
rm -rf "$TEST_HOME"

echo "Testing Codex resume_session sends /goal resume when the current goal is usage limited..."
TEST_HOME=$(mktemp -d)
FIXTURE_JSONL_GOAL_LIMITED="$TEST_HOME/fixture-rollout-goal-limited.jsonl"
cat > "$FIXTURE_JSONL_GOAL_LIMITED" <<'EOF'
{"timestamp":"2026-08-08T05:00:00.000Z","type":"event_msg","payload":{"type":"thread_goal_updated","threadId":"thread-1","goal":{"threadId":"thread-1","objective":"finish the task","status":"usageLimited","tokensUsed":100,"timeUsedSeconds":60,"createdAt":1,"updatedAt":2}}}
EOF

RESULT_GOAL_RESUME=$(
  HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    resolve_rollout_path() { printf "%s\n" "'"$FIXTURE_JSONL_GOAL_LIMITED"'"; }
    sleep() { :; }
    tmux() { printf "%s\n" "$*"; }
    resume_session "sess-1"
  '
)
EXPECTED_GOAL_RESUME=$'send-keys -t sess-1: /goal resume\nsend-keys -t sess-1: Enter'
if [[ "$RESULT_GOAL_RESUME" != "$EXPECTED_GOAL_RESUME" ]]; then
  echo "❌ resume_session did not use /goal resume for a usage-limited goal (got: '$RESULT_GOAL_RESUME')"
  FAILED=1
else
  echo "✅ resume_session used /goal resume for a usage-limited goal"
fi
rm -rf "$TEST_HOME"

echo "Testing Codex resume_session sends /goal resume for a goal thread whose logged status never reached usageLimited..."
TEST_HOME=$(mktemp -d)
FIXTURE_JSONL_GOAL_ALWAYS_ACTIVE="$TEST_HOME/fixture-rollout-goal-always-active.jsonl"
cat > "$FIXTURE_JSONL_GOAL_ALWAYS_ACTIVE" <<'EOF'
{"timestamp":"2026-08-08T05:00:00.000Z","type":"event_msg","payload":{"type":"thread_goal_updated","threadId":"thread-1","goal":{"threadId":"thread-1","objective":"finish the task","status":"active","tokensUsed":100,"timeUsedSeconds":60,"createdAt":1,"updatedAt":2}}}
{"timestamp":"2026-08-08T05:10:00.000Z","type":"event_msg","payload":{"type":"thread_goal_updated","threadId":"thread-1","goal":{"threadId":"thread-1","objective":"finish the task","status":"active","tokensUsed":200,"timeUsedSeconds":120,"createdAt":1,"updatedAt":3}}}
{"timestamp":"2026-08-08T05:20:00.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","last_agent_message":null,"error":{"message":"usage limit hit","codex_error_info":"usage_limit_exceeded"},"started_at":1,"completed_at":2,"duration_ms":1000}}
EOF

RESULT_GOAL_ALWAYS_ACTIVE=$(
  HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    resolve_rollout_path() { printf "%s\n" "'"$FIXTURE_JSONL_GOAL_ALWAYS_ACTIVE"'"; }
    sleep() { :; }
    tmux() { printf "%s\n" "$*"; }
    resume_session "sess-1"
  '
)
EXPECTED_GOAL_ALWAYS_ACTIVE=$'send-keys -t sess-1: /goal resume\nsend-keys -t sess-1: Enter'
if [[ "$RESULT_GOAL_ALWAYS_ACTIVE" != "$EXPECTED_GOAL_ALWAYS_ACTIVE" ]]; then
  echo "❌ resume_session did not use /goal resume for a goal thread that never logged status=usageLimited (got: '$RESULT_GOAL_ALWAYS_ACTIVE')"
  FAILED=1
else
  echo "✅ resume_session used /goal resume for a goal thread even though its logged status never reached usageLimited"
fi
rm -rf "$TEST_HOME"

echo "Testing Codex resume_due delays resume until RESUME_DELAY_SECONDS after reset_epoch..."
TEST_HOME=$(mktemp -d)
RESULT_RESUME_DUE=$(
  HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    resume_due "1700000000" "1700000000" && echo "unexpected-due-at-reset-epoch"
    resume_due "1700000000" "1700000059" && echo "unexpected-due-before-delay-elapsed"
    resume_due "1700000000" "1700000060" && echo "due-once-delay-elapsed"
  '
)
if [[ "$RESULT_RESUME_DUE" != "due-once-delay-elapsed" ]]; then
  echo "❌ resume_due did not wait RESUME_DELAY_SECONDS after reset_epoch (got: '$RESULT_RESUME_DUE')"
  FAILED=1
else
  echo "✅ resume_due waits RESUME_DELAY_SECONDS after reset_epoch before allowing resume"
fi
rm -rf "$TEST_HOME"

echo "Testing Codex resume_key_for prefers turn_id and falls back to reset_epoch only when turn_id is missing..."
TEST_HOME=$(mktemp -d)
RESULT_RESUME_KEY=$(
  HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    resume_key_for "1700000000" "turn-a"
    resume_key_for "1700000000" "-"
    resume_key_for "1700000000" ""
  '
)
EXPECTED_RESUME_KEY=$'turn-a\n1700000000\n1700000000'
if [[ "$RESULT_RESUME_KEY" != "$EXPECTED_RESUME_KEY" ]]; then
  echo "❌ resume_key_for did not prefer turn_id / fall back to reset_epoch as expected (got: '$RESULT_RESUME_KEY')"
  FAILED=1
else
  echo "✅ resume_key_for prefers turn_id and falls back to reset_epoch only when turn_id is missing"
fi

RESULT_RESUME_KEY_FALLBACK_ROUNDTRIP=$(
  HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    record_resumed_for "sess-2" "$(resume_key_for "1700000000" "-")"
    already_resumed_for "sess-2" "1700000000" && echo "fallback-key-matches-reset-epoch"
  '
)
if [[ "$RESULT_RESUME_KEY_FALLBACK_ROUNDTRIP" != "fallback-key-matches-reset-epoch" ]]; then
  echo "❌ resume_key_for's reset_epoch fallback did not round-trip through already_resumed_for/record_resumed_for (got: '$RESULT_RESUME_KEY_FALLBACK_ROUNDTRIP')"
  FAILED=1
else
  echo "✅ resume_key_for's reset_epoch fallback round-trips through already_resumed_for/record_resumed_for"
fi
rm -rf "$TEST_HOME"

echo "Testing Codex already_resumed_for / record_resumed_for dedup resume attempts per turn_id, so a new failing turn after a failed resume is retried..."
TEST_HOME=$(mktemp -d)
RESULT_RESUME_DEDUP_BY_TURN=$(
  HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    # reset_epoch の推定値は同じだが、resume 前後で turn_id が異なる2つの失敗turnを想定する
    already_resumed_for "sess-1" "turn-a" && echo "unexpected-already-resumed-turn-a"
    record_resumed_for "sess-1" "turn-a"
    already_resumed_for "sess-1" "turn-a" && echo "resumed-for-same-turn"
    already_resumed_for "sess-1" "turn-b" || echo "not-resumed-for-new-turn-after-failed-resume"
  '
)
EXPECTED_RESUME_DEDUP_BY_TURN=$'resumed-for-same-turn\nnot-resumed-for-new-turn-after-failed-resume'
if [[ "$RESULT_RESUME_DEDUP_BY_TURN" != "$EXPECTED_RESUME_DEDUP_BY_TURN" ]]; then
  echo "❌ already_resumed_for/record_resumed_for did not correctly dedup resume attempts per turn_id (got: '$RESULT_RESUME_DEDUP_BY_TURN')"
  FAILED=1
else
  echo "✅ already_resumed_for/record_resumed_for correctly dedup resume attempts per turn_id, allowing retry after a new failing turn"
fi
rm -rf "$TEST_HOME"

echo "Testing Codex detect_limited_sessions writes a 6-field NEW_STATE_FILE whose confirmed field parses standalone (not concatenated with turn_id)..."
TEST_HOME=$(mktemp -d)
TEST_BIN_DIR=$(mktemp -d)
FIXTURE_JSONL_CONFIRMED_FIELD="$TEST_HOME/fixture-rollout-confirmed-field.jsonl"
cat > "$FIXTURE_JSONL_CONFIRMED_FIELD" <<'EOF'
{"timestamp":"2026-08-08T05:00:00.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-confirmed-check","last_agent_message":null,"error":{"message":"usage limit hit","codex_error_info":"usage_limit_exceeded"},"started_at":1,"completed_at":2,"duration_ms":1000}}
EOF

cat > "$TEST_BIN_DIR/tmux" <<'EOF'
#!/bin/bash
case "$1" in
  list-sessions) echo "sess-confirmed-check" ;;
  display-message) echo "/tmp/proj" ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$TEST_BIN_DIR/tmux"

STATE_FILE_CONFIRMED_FIELD="$TEST_HOME/limited_sessions.txt"
NEW_STATE_FILE_CONFIRMED_FIELD="${STATE_FILE_CONFIRMED_FIELD}.new"
touch "$STATE_FILE_CONFIRMED_FIELD"

RESULT_CONFIRMED_FIELD=$(
  PATH="$TEST_BIN_DIR:$PATH" HOME="$TEST_HOME" \
  STATE_FILE="$STATE_FILE_CONFIRMED_FIELD" NEW_STATE_FILE="$NEW_STATE_FILE_CONFIRMED_FIELD" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    resolve_rollout_path() { printf "%s\n" "'"$FIXTURE_JSONL_CONFIRMED_FIELD"'"; }
    detect_limited_sessions
    IFS=$'"'"'\t'"'"' read -r session cwd reset_epoch reset_text confirmed turn_id < "$NEW_STATE_FILE"
    printf "confirmed=[%s] turn_id=[%s]\n" "$confirmed" "$turn_id"
  '
)
if [[ "$RESULT_CONFIRMED_FIELD" != "confirmed=[1] turn_id=[turn-confirmed-check]" ]]; then
  echo "❌ detect_limited_sessions' NEW_STATE_FILE did not parse as 6 independent fields (got: '$RESULT_CONFIRMED_FIELD')"
  FAILED=1
else
  echo "✅ detect_limited_sessions' NEW_STATE_FILE parses confirmed/turn_id as independent fields"
fi
rm -rf "$TEST_HOME" "$TEST_BIN_DIR"

echo "Testing Codex already_notified_for / record_notified_for dedup Discord notifications for the same reset_epoch..."
TEST_HOME=$(mktemp -d)
RESULT_NOTIFY_DEDUP=$(
  HOME="$TEST_HOME" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    already_notified_for "sess-1" "1700000000" && echo "unexpected-already-notified"
    record_notified_for "sess-1" "1700000000"
    already_notified_for "sess-1" "1700000000" && echo "notified-for-same-epoch"
    already_notified_for "sess-1" "1700000001" || echo "not-notified-for-different-epoch"
  '
)
if [[ "$RESULT_NOTIFY_DEDUP" != $'notified-for-same-epoch\nnot-notified-for-different-epoch' ]]; then
  echo "❌ already_notified_for/record_notified_for did not correctly dedup notifications per reset_epoch (got: '$RESULT_NOTIFY_DEDUP')"
  FAILED=1
else
  echo "✅ already_notified_for/record_notified_for correctly dedup notifications keyed by reset_epoch"
fi
rm -rf "$TEST_HOME"

echo "Testing Codex send_discord returns failure on a non-2xx HTTP response instead of silently swallowing it..."
TEST_BIN_DIR=$(mktemp -d)
cat > "$TEST_BIN_DIR/curl" <<'EOF'
#!/bin/bash
echo -n "500"
EOF
chmod +x "$TEST_BIN_DIR/curl"

if PATH="$TEST_BIN_DIR:$PATH" bash -c '
  source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
  DISCORD_WEBHOOK_URL="https://example.invalid/webhook"
  send_discord "title" "description" 123
' 2>/dev/null; then
  echo "❌ send_discord did not report failure for a non-2xx Discord HTTP response"
  FAILED=1
else
  echo "✅ send_discord reported failure for a non-2xx Discord HTTP response"
fi
rm -rf "$TEST_BIN_DIR"

echo "Testing Codex carry_forward_previous_entry drops a session after enough consecutive resolve failures instead of preserving it forever..."
TEST_HOME=$(mktemp -d)
STATE_FILE_STALE="$TEST_HOME/limited_sessions.txt"
NEW_STATE_FILE_STALE="${STATE_FILE_STALE}.new"
printf 'stale-sess\t/tmp/proj\t1111111111\tsome text\t1\n' > "$STATE_FILE_STALE"
: > "$NEW_STATE_FILE_STALE"

RESULT_STALE=$(
  HOME="$TEST_HOME" STATE_FILE="$STATE_FILE_STALE" NEW_STATE_FILE="$NEW_STATE_FILE_STALE" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    for _ in $(seq 1 12); do
      : > "$NEW_STATE_FILE"
      carry_forward_previous_entry "stale-sess"
    done
    cat "$NEW_STATE_FILE"
  '
)

if [[ -n "$RESULT_STALE" ]]; then
  echo "❌ carry_forward_previous_entry kept carrying a session forward past the consecutive-failure threshold (got: '$RESULT_STALE')"
  FAILED=1
else
  echo "✅ carry_forward_previous_entry stopped carrying a session forward after the consecutive-failure threshold was reached"
fi
rm -rf "$TEST_HOME"

echo "Testing Codex carry_forward_previous_entry preserves the turn_id column (6th field) when carrying a session forward..."
TEST_HOME=$(mktemp -d)
STATE_FILE_TURN_ID="$TEST_HOME/limited_sessions.txt"
NEW_STATE_FILE_TURN_ID="${STATE_FILE_TURN_ID}.new"
printf 'carried-sess\t/tmp/proj\t1111111111\tsome text\t1\tturn-carried\n' > "$STATE_FILE_TURN_ID"
: > "$NEW_STATE_FILE_TURN_ID"

RESULT_CARRIED_TURN_ID=$(
  HOME="$TEST_HOME" STATE_FILE="$STATE_FILE_TURN_ID" NEW_STATE_FILE="$NEW_STATE_FILE_TURN_ID" bash -c '
    source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
    carry_forward_previous_entry "carried-sess"
    IFS=$'"'"'\t'"'"' read -r session cwd reset_epoch reset_text confirmed turn_id < "$NEW_STATE_FILE"
    printf "confirmed=[%s] turn_id=[%s]\n" "$confirmed" "$turn_id"
  '
)
if [[ "$RESULT_CARRIED_TURN_ID" != "confirmed=[0] turn_id=[turn-carried]" ]]; then
  echo "❌ carry_forward_previous_entry did not correctly carry the turn_id column forward (got: '$RESULT_CARRIED_TURN_ID')"
  FAILED=1
else
  echo "✅ carry_forward_previous_entry correctly carries the turn_id column forward"
fi
rm -rf "$TEST_HOME"

echo "Testing Codex detect_limited_sessions preserves STATE_FILE when tmux list-sessions itself fails..."
TEST_HOME=$(mktemp -d)
TEST_BIN_DIR=$(mktemp -d)
STATE_FILE_ENUM_FAIL="$TEST_HOME/limited_sessions.txt"
NEW_STATE_FILE_ENUM_FAIL="${STATE_FILE_ENUM_FAIL}.new"
printf 'tracked-sess\t/tmp/proj\t1111111111\tsome text\t1\n' > "$STATE_FILE_ENUM_FAIL"
cp "$STATE_FILE_ENUM_FAIL" "$TEST_HOME/expected-state.txt"

cat > "$TEST_BIN_DIR/tmux" <<'EOF'
#!/bin/bash
exit 1
EOF
chmod +x "$TEST_BIN_DIR/tmux"

if PATH="$TEST_BIN_DIR:$PATH" HOME="$TEST_HOME" STATE_FILE="$STATE_FILE_ENUM_FAIL" NEW_STATE_FILE="$NEW_STATE_FILE_ENUM_FAIL" bash -c '
  source "'"$PWD"'/home/dot_codex/scripts/limit-unlocked/executable_check-notify.sh"
  detect_limited_sessions
'; then
  echo "❌ detect_limited_sessions did not report failure when tmux list-sessions failed with existing tracked state"
  FAILED=1
else
  echo "✅ detect_limited_sessions reported failure instead of silently wiping tracked state when tmux list-sessions failed"
fi
if ! cmp -s "$STATE_FILE_ENUM_FAIL" "$TEST_HOME/expected-state.txt"; then
  echo "❌ detect_limited_sessions changed tracked state after tmux list-sessions failed"
  FAILED=1
fi
rm -rf "$TEST_HOME" "$TEST_BIN_DIR"

if [ $FAILED -eq 0 ]; then
  echo "✅ All notification script tests passed"
else
  echo "❌ Some notification script tests failed"
  exit 1
fi

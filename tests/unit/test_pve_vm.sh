#!/usr/bin/env bash

# pve-vm.sh の安全ガード・--dry-run・nextid を pve-api.sh スタブ (PVE_API_SCRIPT) で検証する。実ホストには接続しない。
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SCRIPT="$ROOT_DIR/home/dot_claude/skills/proxmox/scripts/pve-vm.sh"
TEST_DIR=$(mktemp -d)
FAILED=0

trap 'rm -rf "$TEST_DIR"' EXIT
mkdir -p "$TEST_DIR/cfg"

cat > "$TEST_DIR/env" <<'ENVF'
PVE_NODE=testnode
PVE_VERIFY_STORAGE=teststore
ENVF

# スタブ: 呼び出しを $STUB_LOG に記録し、パスに応じた固定 JSON を返す。config が無い VMID は失敗させる。
cat > "$TEST_DIR/api-stub.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case "$2" in
    "/cluster/resources?type=vm") cat "$STUB_DIR/vms.json" ;;
    */config)
        if [[ "$1" == GET ]]; then
            id=$(sed -E 's#.*/qemu/([0-9]+)/config#\1#' <<<"$2")
            [[ -f "$STUB_DIR/cfg/$id.json" ]] || exit 1
            cat "$STUB_DIR/cfg/$id.json"
        else
            echo '{"data":null}'
        fi
        ;;
    */status/current) echo '{"data":{"status":"stopped"}}' ;;
    */tasks/*/status) echo '{"data":{"status":"stopped","exitstatus":"OK"}}' ;;
    /nodes/*/status)
        if [ -n "${STUB_AVAIL_BYTES:-}" ]; then
            echo '{"data":{"memory":{"free":'"${STUB_FREE_BYTES:-17179869184}"',"available":'"$STUB_AVAIL_BYTES"'}}}'
        else
            echo '{"data":{"memory":{"free":'"${STUB_FREE_BYTES:-17179869184}"'}}}'
        fi
        ;;
    *) echo '{"data":"UPID:testnode:0001:0002:0003:qmstart:9001:root@pam:"}' ;;
esac
STUB

export STUB_DIR="$TEST_DIR" STUB_LOG="$TEST_DIR/calls.log"
export PVE_API_SCRIPT="$TEST_DIR/api-stub.sh" PVE_ENV_FILE="$TEST_DIR/env" PVE_VM_POLL=0

cfg() { printf '{"data":{"name":"%s","tags":"%s","memory":%s,"template":%s}}' "$2" "$3" "${4:-4096}" "${5:-0}" > "$TEST_DIR/cfg/$1.json"; }

ok() { echo "✅ $1"; }
ng() { echo "❌ $1"; FAILED=1; }

# run_vm <expected: pass|fail> <description> <message-substring> args...
run_vm() {
    local want=$1 desc=$2 msg=$3 rc=0 out
    shift 3
    : > "$STUB_LOG"
    out=$(bash "$SCRIPT" "$@" 2>&1) || rc=$?
    if [[ $want == fail && $rc -eq 0 ]]; then ng "$desc (expected failure)"; return; fi
    if [[ $want == pass && $rc -ne 0 ]]; then ng "$desc (exit $rc: $out)"; return; fi
    if [[ -n $msg && $out != *"$msg"* ]]; then ng "$desc (output missing '$msg': $out)"; return; fi
    ok "$desc"
}

no_mutation() {
    if grep -Ev '^GET ' "$STUB_LOG" | grep -q .; then ng "$1 (mutating call made: $(grep -Ev '^GET ' "$STUB_LOG" | head -1))"; else ok "$1"; fi
}

cfg 9001 vmv-good "vm-verify;vmv-created-1" 4096
cfg 9002 vmv-notag "other" 4096
cfg 9003 prod-name "vm-verify" 4096
cfg 9004 vmv-big "vm-verify" 20000
cfg 9000 vmv-template-win11 "vm-verify" 4096 1
cfg 100 vmv-outside "vm-verify" 4096
cfg 9005 vmv-tmpl "vm-verify" 4096 1

# ガード: 範囲外 / タグ欠落 / 名前不一致 (変更系すべて)
for sub in start stop destroy; do
    run_vm fail "$sub refuses out-of-range VMID" "outside the reserved range" "$sub" 100
    no_mutation "$sub out-of-range made no mutating call"
    run_vm fail "$sub refuses missing tag" "missing tag" "$sub" 9002
    no_mutation "$sub missing tag made no mutating call"
    run_vm fail "$sub refuses wrong name prefix" "does not start with" "$sub" 9003
    no_mutation "$sub wrong prefix made no mutating call"
done
run_vm fail "exec refuses out-of-range VMID" "outside the reserved range" exec 100 -- cmd
run_vm fail "exec refuses missing tag" "missing tag" exec 9002 -- cmd
run_vm fail "exec refuses wrong name prefix" "does not start with" exec 9003 -- cmd
run_vm fail "put refuses missing tag" "missing tag" put 9002 "$TEST_DIR/env" 'C:\x'
no_mutation "put guard made no mutating call"
run_vm fail "refuses a template VM as target" "is a template" destroy 9005
run_vm fail "refuses non-numeric VMID" "outside the reserved range" destroy abc

# テンプレートガード
run_vm fail "clone refuses template outside 9000" "only VMID 9000" clone 9005
run_vm fail "clone refuses 9001 (not a template)" "only VMID 9000" clone 9001

# 正常系と --dry-run
run_vm pass "start allowed for a valid throwaway VM" "" start 9001
if grep -q '^POST /nodes/testnode/qemu/9001/status/start' "$STUB_LOG"; then ok "start posted status/start"; else ng "start did not post status/start"; fi
run_vm fail "start refuses when host memory headroom is too small" "headroom" start 9004
no_mutation "low-memory start made no mutating call"
STUB_FREE_BYTES=104857600 STUB_AVAIL_BYTES=17179869184 run_vm pass "start uses memory.available when present (free is tiny)" "" start 9001
STUB_FREE_BYTES=17179869184 STUB_AVAIL_BYTES=1073741824 run_vm fail "start refuses when memory.available is too small (free is large)" "available memory" start 9001
run_vm fail "clone refuses --mem above the 4096 MB cap" "--mem must be" clone --mem 8192
run_vm pass "--dry-run start" "DRY-RUN" --dry-run start 9001
no_mutation "--dry-run start made no mutating call"
run_vm pass "--dry-run destroy" "DRY-RUN" --dry-run destroy 9001
no_mutation "--dry-run destroy made no mutating call"
run_vm pass "--dry-run exec" "DRY-RUN" --dry-run exec 9001 -- cmd.exe /c ver
no_mutation "--dry-run exec made no mutating call"
run_vm pass "--dry-run put" "DRY-RUN" --dry-run put 9001 "$TEST_DIR/env" 'C:\x'
no_mutation "--dry-run put made no mutating call"
run_vm pass "--dry-run clone" "DRY-RUN" --dry-run clone
no_mutation "--dry-run clone made no mutating call"
run_vm pass "destroy (real) issues DELETE with purge" "" destroy 9001
if grep -q '^DELETE /nodes/testnode/qemu/9001?purge=1&destroy-unreferenced-disks=1' "$STUB_LOG"; then ok "destroy sent purge DELETE"; else ng "destroy did not send purge DELETE"; fi

# nextid は 9001-9099 内で、使用中を避ける
echo '{"data":[{"vmid":100},{"vmid":9000},{"vmid":9001},{"vmid":9002}]}' > "$TEST_DIR/vms.json"
id=$(bash "$SCRIPT" nextid)
if [[ $id == 9003 ]]; then ok "nextid skips used IDs (9003)"; else ng "nextid expected 9003, got '$id'"; fi
echo '{"data":[{"vmid":100}]}' > "$TEST_DIR/vms.json"
id=$(bash "$SCRIPT" nextid)
if [[ $id == 9001 ]]; then ok "nextid starts at 9001 ignoring other VMs"; else ng "nextid expected 9001, got '$id'"; fi
all=$(seq 9001 9099 | sed 's/.*/{"vmid":&}/' | paste -sd, -)
echo "{\"data\":[$all]}" > "$TEST_DIR/vms.json"
run_vm fail "nextid fails when the range is full (never leaves it)" "no free VMID" nextid
if grep -q 'cluster/nextid' "$STUB_LOG"; then ng "nextid used cluster/nextid"; else ok "nextid never calls cluster/nextid"; fi

if [[ $FAILED -ne 0 ]]; then echo "FAILED"; exit 1; fi
echo "All pve-vm tests passed"

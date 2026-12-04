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
    "/cluster/resources?type=vm")
        [[ -z "${STUB_FAIL_LIST:-}" ]] || exit 1
        cat "$STUB_DIR/vms.json"
        ;;
    */agent/ping)
        if [[ -n "${STUB_PING_FAIL:-}" ]]; then echo "ping-boom" >&2; exit 1; fi
        echo '{"data":{}}'
        ;;
    */agent/network-get-interfaces) echo '{"data":{"result":[{"ip-addresses":[{"ip-address-type":"ipv4","ip-address":"127.0.0.1"},{"ip-address-type":"ipv4","ip-address":"192.0.2.10"}]}]}}' ;;
    */agent/exec) echo '{"data":{"pid":5}}' ;;
    */agent/exec-status*) echo '{"data":{"exited":1,"exitcode":'"${STUB_EXITCODE:-0}"',"out-data":"hi","out-truncated":true}}' ;;
    */agent/file-read*)
        if [[ -n "${STUB_FILE_FAIL:-}" ]]; then echo "no-such-file" >&2; exit 1; fi
        echo '{"data":{"content":"abc"}}'
        ;;
    */config)
        if [[ "$1" == GET ]]; then
            id=$(sed -E 's#.*/qemu/([0-9]+)/config#\1#' <<<"$2")
            [[ -f "$STUB_DIR/cfg/$id.json" ]] || exit 1
            cat "$STUB_DIR/cfg/$id.json"
        else
            echo '{"data":null}'
        fi
        ;;
    */status/current) echo '{"data":{"status":"'"${STUB_STATUS:-stopped}"'"}}' ;;
    */tasks/*/status) echo '{"data":{"status":"stopped","exitstatus":"OK"}}' ;;
    /nodes/*/status)
        if [ -n "${STUB_AVAIL_BYTES:-}" ]; then
            echo '{"data":{"memory":{"free":'"${STUB_FREE_BYTES:-17179869184}"',"available":'"$STUB_AVAIL_BYTES"'}}}'
        else
            echo '{"data":{"memory":{"free":'"${STUB_FREE_BYTES:-17179869184}"'}}}'
        fi
        ;;
    *) echo '{"data":"UPID:testnode:0001:0002:0003:qmstart:9101:root@pam:"}' ;;
esac
STUB

echo '{"data":[]}' > "$TEST_DIR/vms.json"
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

cfg 9101 vmv-good "vm-verify;vmv-created-1" 4096
cfg 9102 vmv-notag "other" 4096
cfg 9103 prod-name "vm-verify" 4096
cfg 9104 vmv-big "vm-verify" 20000
cfg 9000 vmv-template-win11 "vm-verify" 4096 1
cfg 100 vmv-outside "vm-verify" 4096
cfg 9105 vmv-tmpl "vm-verify" 4096 1
cfg 9106 vmv-noage "vm-verify" 4096
cfg 9010 vmv-notmpl "vm-verify" 4096 0
cfg 9011 prod-tmpl "vm-verify" 4096 1
cfg 9012 vmv-tmpl-notag "other" 4096 1
cfg 9013 vmv-template-b "vm-verify;vmv-template" 4096 1

# ガード: 範囲外 / タグ欠落 / 名前不一致 (拒否時に変更系の API 呼び出しが無いことも確認する)
for sub in start stop destroy; do
    run_vm fail "$sub refuses out-of-range VMID" "outside the VM area" "$sub" 100
    no_mutation "$sub out-of-range made no mutating call"
    run_vm fail "$sub refuses missing tag" "missing tag" "$sub" 9102
    no_mutation "$sub missing tag made no mutating call"
    run_vm fail "$sub refuses wrong name prefix" "does not start with" "$sub" 9103
    no_mutation "$sub wrong prefix made no mutating call"
done
run_vm fail "exec refuses out-of-range VMID" "outside the VM area" exec 100 -- cmd
no_mutation "exec out-of-range made no mutating call"
run_vm fail "exec refuses missing tag" "missing tag" exec 9102 -- cmd
no_mutation "exec missing tag made no mutating call"
run_vm fail "exec refuses wrong name prefix" "does not start with" exec 9103 -- cmd
no_mutation "exec wrong prefix made no mutating call"
run_vm fail "put refuses out-of-range VMID" "outside the VM area" put 100 "$TEST_DIR/env" 'C:\x'
no_mutation "put out-of-range made no mutating call"
run_vm fail "put refuses missing tag" "missing tag" put 9102 "$TEST_DIR/env" 'C:\x'
no_mutation "put guard made no mutating call"
run_vm fail "put refuses wrong name prefix" "does not start with" put 9103 "$TEST_DIR/env" 'C:\x'
no_mutation "put wrong prefix made no mutating call"
run_vm fail "get refuses out-of-range VMID" "outside the VM area" get 100 'C:\x' "$TEST_DIR/out"
run_vm fail "get refuses missing tag" "missing tag" get 9102 'C:\x' "$TEST_DIR/out"
run_vm fail "ip refuses wrong name prefix" "does not start with" ip 9103
run_vm fail "wait-agent refuses missing tag" "missing tag" wait-agent 9102 5
run_vm fail "screenshot refuses out-of-range VMID" "outside the VM area" screenshot 100 "$TEST_DIR/o.png"
run_vm fail "destroy refuses the template VMID 9000" "outside the VM area" destroy 9000
no_mutation "destroy 9000 made no mutating call"
run_vm fail "refuses a template VM as target" "is a template" destroy 9105
run_vm fail "refuses non-numeric VMID" "outside the VM area" destroy abc

# テンプレートガード
run_vm fail "clone refuses a source outside the template area (VM area)" "outside the template area" clone 9100
run_vm fail "clone refuses a source outside the template area (100)" "outside the template area" clone 100
run_vm fail "clone refuses a source of 9101 (not a template)" "outside the template area" clone 9101
run_vm fail "clone refuses a template-area VM with template=0" "not a template" clone 9010
run_vm fail "clone refuses a template-area template with a wrong name" "does not start with" clone 9011
run_vm fail "clone refuses a template-area template without the tag" "missing tag" clone 9012
no_mutation "refused clones made no mutating call"

# 正常系と --dry-run
run_vm pass "start allowed for a valid throwaway VM" "" start 9101
if grep -q '^POST /nodes/testnode/qemu/9101/status/start' "$STUB_LOG"; then ok "start posted status/start"; else ng "start did not post status/start"; fi
run_vm fail "start refuses when host memory headroom is too small" "headroom" start 9104
no_mutation "low-memory start made no mutating call"
STUB_FREE_BYTES=104857600 STUB_AVAIL_BYTES=17179869184 run_vm pass "start uses memory.available when present (free is tiny)" "" start 9101
STUB_FREE_BYTES=17179869184 STUB_AVAIL_BYTES=1073741824 run_vm fail "start refuses when memory.available is too small (free is large)" "available memory" start 9101
run_vm fail "clone refuses --mem above the 4096 MB cap" "--mem must be" clone --mem 8192
run_vm pass "--dry-run start" "DRY-RUN" --dry-run start 9101
no_mutation "--dry-run start made no mutating call"
run_vm pass "--dry-run destroy" "DRY-RUN" --dry-run destroy 9101
no_mutation "--dry-run destroy made no mutating call"
run_vm pass "--dry-run exec" "DRY-RUN" --dry-run exec 9101 -- cmd.exe /c ver
no_mutation "--dry-run exec made no mutating call"
run_vm pass "--dry-run put" "DRY-RUN" --dry-run put 9101 "$TEST_DIR/env" 'C:\x'
no_mutation "--dry-run put made no mutating call"
run_vm pass "--dry-run clone" "DRY-RUN" --dry-run clone
no_mutation "--dry-run clone made no mutating call"
# --dry-run はサブコマンドの後ろでも有効 (実行されてはいけない)
for sub in start stop destroy; do
    run_vm pass "trailing --dry-run $sub" "DRY-RUN" "$sub" 9101 --dry-run
    no_mutation "trailing --dry-run $sub made no mutating call"
done
run_vm pass "trailing --dry-run exec (before --)" "DRY-RUN" exec 9101 --dry-run -- cmd.exe /c ver
no_mutation "trailing --dry-run exec made no mutating call"
run_vm pass "destroy (real) issues DELETE with purge" "" destroy 9101
if grep -q '^DELETE /nodes/testnode/qemu/9101?purge=1&destroy-unreferenced-disks=1' "$STUB_LOG"; then ok "destroy sent purge DELETE"; else ng "destroy did not send purge DELETE"; fi

# exec: 終了コードの伝播と範囲外コードの扱い
export STUB_EXITCODE
for code in 0 7 255; do
    STUB_EXITCODE=$code run_vm "$([[ $code -eq 0 ]] && echo pass || echo fail)" "exec propagates exit code $code" "" exec 9101 -- cmd
    rc=0; STUB_EXITCODE=$code bash "$SCRIPT" exec 9101 -- cmd >/dev/null 2>&1 || rc=$?
    if [[ $rc -eq $code ]]; then ok "exec exit status is $code"; else ng "exec exit status expected $code, got $rc"; fi
done
for code in 256 1603 -1; do
    rc=0; out=$(STUB_EXITCODE=$code bash "$SCRIPT" exec 9101 -- cmd 2>&1) || rc=$?
    if [[ $rc -eq 1 && $out == *"guest exit code $code"* ]]; then ok "exec reports out-of-range exit code $code and exits 1"; else ng "exec code $code: rc=$rc out=$out"; fi
done
unset STUB_EXITCODE
run_vm pass "exec warns about truncated stdout" "stdout was truncated" exec 9101 -- cmd
run_vm fail "wait-task rejects a non-numeric timeout" "must be seconds" wait-task UPID:a:b x
run_vm fail "wait-agent rejects a non-numeric timeout" "must be seconds" wait-agent 9101 x
STUB_PING_FAIL=1 run_vm fail "wait-agent timeout includes the last error" "ping-boom" wait-agent 9101 0
run_vm fail "clone --name without a value" "needs a value" clone --name
run_vm fail "clone --mem without a value" "needs a value" clone --mem
run_vm fail "sweep --older-than without a value" "needs a value" sweep --older-than
run_vm pass "ip prints the first usable IPv4" "192.0.2.10" ip 9101
no_mutation "ip made no mutating call"
run_vm pass "clone configures with PUT (sync), not POST" "" clone
if grep -q '^PUT /nodes/testnode/qemu/91[0-9][0-9]/config' "$STUB_LOG" && ! grep -q '^POST .*/config' "$STUB_LOG"; then ok "clone used PUT for config"; else ng "clone config call was not PUT"; fi
run_vm pass "dry-run put redacts content" "content@" --dry-run put 9101 "$TEST_DIR/env" 'C:\x'
out=$(bash "$SCRIPT" --dry-run put 9101 "$TEST_DIR/env" 'C:\x' 2>&1)
if [[ $out =~ content@\<[0-9]+\ bytes\> && $out != */tmp* ]]; then ok "dry-run put prints a byte count, not the temp path"; else ng "dry-run put output: $out"; fi
run_vm pass "dry-run exec redacts command values" "command=<" --dry-run exec 9101 -- secretcmd
out=$(bash "$SCRIPT" --dry-run exec 9101 -- secretcmd 2>&1)
if [[ $out == *secretcmd* ]]; then ng "dry-run exec leaked the command text"; else ok "dry-run exec does not print the command text"; fi

# nextid: VM エリア (9100-9199) からは使用中を避け、--template はテンプレートエリア (9000-9099) から返す
echo '{"data":[{"vmid":100},{"vmid":9000},{"vmid":9100},{"vmid":9101},{"vmid":9102}]}' > "$TEST_DIR/vms.json"
id=$(bash "$SCRIPT" nextid)
if [[ $id == 9103 ]]; then ok "nextid skips used IDs (9103)"; else ng "nextid expected 9103, got '$id'"; fi
id=$(bash "$SCRIPT" nextid --template)
if [[ $id == 9001 ]]; then ok "nextid --template skips used IDs (9001)"; else ng "nextid --template expected 9001, got '$id'"; fi
echo '{"data":[{"vmid":100},{"vmid":9001}]}' > "$TEST_DIR/vms.json"
id=$(bash "$SCRIPT" nextid)
if [[ $id == 9100 ]]; then ok "nextid starts at 9100 ignoring other VMs"; else ng "nextid expected 9100, got '$id'"; fi
id=$(bash "$SCRIPT" nextid --template)
if [[ $id == 9000 ]]; then ok "nextid --template starts at 9000"; else ng "nextid --template expected 9000, got '$id'"; fi
run_vm fail "nextid rejects an unknown option" "unknown option" nextid --bogus
STUB_FAIL_LIST=1 run_vm fail "nextid fails when the VM list cannot be read" "cannot list VMs" nextid
STUB_FAIL_LIST=1 run_vm fail "clone fails when the VM list cannot be read" "cannot list VMs" clone
no_mutation "clone with an unreadable VM list made no mutating call"
# clone が返す新 VMID は VM エリア内
echo '{"data":[{"vmid":9100}]}' > "$TEST_DIR/vms.json"
: > "$STUB_LOG"
out=$(bash "$SCRIPT" clone 2>/dev/null)
if [[ $out == 9101 ]]; then ok "clone returns a new VMID in the VM area (9101)"; else ng "clone expected 9101, got '$out'"; fi
if grep -q '^POST /nodes/testnode/qemu/9000/clone' "$STUB_LOG"; then ok "clone sourced the default template 9000"; else ng "clone did not use template 9000"; fi
run_vm pass "clone from another template in the template area" "" clone 9013
if grep -q '^POST /nodes/testnode/qemu/9013/clone' "$STUB_LOG"; then ok "clone sourced template 9013"; else ng "clone did not use template 9013"; fi

# to-template: 停止中の VM エリアの VM から、テンプレートエリアの空き VMID へ (クローン・タグ・テンプレート化の順)
echo '{"data":[{"vmid":9000},{"vmid":9001},{"vmid":9100}]}' > "$TEST_DIR/vms.json"
: > "$STUB_LOG"
rc=0; out=$(bash "$SCRIPT" to-template 9101 2>/dev/null) || rc=$?
if [[ $rc -eq 0 && $out == 9002 ]]; then ok "to-template prints a template-area VMID (9002)"; else ng "to-template expected 9002, got '$out' (rc=$rc)"; fi
exp="POST /nodes/testnode/qemu/9101/clone --data-urlencode newid=9002 --data-urlencode name=vmv-template-9002 --data-urlencode full=1 --data-urlencode storage=teststore
PUT /nodes/testnode/qemu/9002/config --data-urlencode tags=vm-verify;vmv-template
POST /nodes/testnode/qemu/9002/template"
mut=$(grep -E '^(POST|PUT|DELETE) ' "$STUB_LOG" | grep -v '/tasks/' || true)
if [[ $mut == "$exp" ]]; then ok "to-template issued clone, tags, template in order"; else ng "to-template calls: $mut"; fi
if grep -q 'vmv-created' "$STUB_LOG"; then ng "to-template added a vmv-created tag"; else ok "to-template adds no vmv-created tag"; fi
run_vm pass "to-template --name" "" to-template 9101 --name vmv-win11-gpu
if grep -q 'name=vmv-win11-gpu' "$STUB_LOG"; then ok "to-template used the given name"; else ng "to-template ignored --name"; fi
run_vm fail "to-template rejects a name without the vmv- prefix" "name must match" to-template 9101 --name prod-x
no_mutation "to-template with a bad name made no mutating call"
run_vm fail "to-template rejects a name with invalid characters" "name must match" to-template 9101 --name 'vmv-a;b'
STUB_STATUS=running run_vm fail "to-template refuses a running VM" "must be stopped" to-template 9101
no_mutation "to-template of a running VM made no mutating call"
run_vm fail "to-template refuses an out-of-area VMID" "outside the VM area" to-template 9000
run_vm fail "to-template refuses an out-of-area VMID (100)" "outside the VM area" to-template 100
run_vm fail "to-template refuses a missing tag" "missing tag" to-template 9102
run_vm fail "to-template refuses a wrong name prefix" "does not start with" to-template 9103
run_vm fail "to-template refuses a template as the source" "is a template" to-template 9105
no_mutation "refused to-template calls made no mutating call"
run_vm pass "--dry-run to-template" "DRY-RUN" --dry-run to-template 9101
no_mutation "--dry-run to-template made no mutating call"
# 変換に失敗したら作成直後の VM (9002) だけを削除する
cat > "$TEST_DIR/api-fail-template.sh" <<'STUB2'
#!/usr/bin/env bash
case "$2" in
    */template) printf '%s\n' "$*" >> "$STUB_LOG"; echo "template-boom" >&2; exit 1 ;;
    *) exec bash "$STUB_REAL" "$@" ;;
esac
STUB2
export STUB_REAL="$TEST_DIR/api-stub.sh"
PVE_API_SCRIPT="$TEST_DIR/api-fail-template.sh" run_vm fail "to-template fails when the template conversion fails" "failed to convert" to-template 9101
if grep -q '^DELETE /nodes/testnode/qemu/9002?purge=1' "$STUB_LOG" && ! { grep -E '^DELETE ' "$STUB_LOG" | grep -vq '/qemu/9002?'; }; then ok "to-template removed only the VM it just cloned"; else ng "to-template cleanup: $(grep -v '^GET ' "$STUB_LOG" | tr '\n' ' ')"; fi

# 失敗報告でも変換済み (template=1) なら削除しない。未変換 (template=0) なら削除する
cfg 9002 vmv-template-9002 "vm-verify;vmv-template" 4096 1
PVE_API_SCRIPT="$TEST_DIR/api-fail-template.sh" run_vm fail "to-template keeps a VM that is already a template" "already a template" to-template 9101
if grep -q '^DELETE ' "$STUB_LOG"; then ng "to-template deleted an already-converted template"; else ok "to-template issued no DELETE when template=1"; fi
cfg 9002 vmv-template-9002 "vm-verify;vmv-template" 4096 0
PVE_API_SCRIPT="$TEST_DIR/api-fail-template.sh" run_vm fail "to-template fails when conversion failed (template=0)" "failed to convert" to-template 9101
if grep -q '^DELETE /nodes/testnode/qemu/9002?purge=1' "$STUB_LOG"; then ok "to-template issued DELETE when template=0"; else ng "to-template did not delete when template=0"; fi
rm -f "$TEST_DIR/cfg/9002.json"

# sweep: 年齢不明は --older-than で消さない / 一覧取得失敗は非ゼロ / 1 台の失敗で止めない
echo '{"data":[{"vmid":9101},{"vmid":9106}]}' > "$TEST_DIR/vms.json"
run_vm pass "sweep --older-than --destroy destroys only known-old VMs" "keep    9106" sweep --older-than 1 --destroy
if grep -q '^DELETE .*/qemu/9101?' "$STUB_LOG" && ! grep -q '^DELETE .*/qemu/9106?' "$STUB_LOG"; then ok "sweep kept the unknown-age VM"; else ng "sweep deleted the wrong VMs: $(grep -v '^GET ' "$STUB_LOG" | tr '\n' ' ')"; fi
run_vm pass "sweep without --destroy only lists" "found   9101" sweep
no_mutation "sweep (list only) made no mutating call"
echo '{"data":[{"vmid":9101},{"vmid":9102},{"vmid":9103},{"vmid":100}]}' > "$TEST_DIR/vms.json"
run_vm pass "sweep skips guard-refused VMs" "" sweep --destroy
if grep -v '^GET ' "$STUB_LOG" | grep -Eq '/qemu/(9102|9103|100)'; then ng "sweep touched a guard-refused VM"; else ok "sweep never mutates guard-refused VMs"; fi
# sweep はテンプレートエリアの VM を一覧にも削除対象にも含めない
echo '{"data":[{"vmid":9000},{"vmid":9013},{"vmid":9010},{"vmid":9101}]}' > "$TEST_DIR/vms.json"
run_vm pass "sweep lists only the VM area" "found   9101" sweep
if grep -Eq 'qemu/90[0-9][0-9]/' "$STUB_LOG"; then ng "sweep read a template-area VM: $(grep -E 'qemu/90' "$STUB_LOG" | head -1)"; else ok "sweep never touches the template area"; fi
run_vm pass "sweep --destroy skips the template area" "" sweep --destroy
if grep -v '^GET ' "$STUB_LOG" | grep -Eq '/qemu/90[0-9][0-9]'; then ng "sweep --destroy mutated the template area"; else ok "sweep --destroy never mutates the template area"; fi
STUB_FAIL_LIST=1 run_vm fail "sweep fails loudly when the VM list cannot be read" "" sweep
echo '{"data":[{"vmid":9107},{"vmid":9101}]}' > "$TEST_DIR/vms.json"
run_vm fail "sweep reports a config read failure, continues, and exits 1" "cannot read config" sweep --destroy
out=$(bash "$SCRIPT" sweep --destroy 2>&1 || true)
if [[ $out == *"pve-vm: sweep: pve-vm:"* ]]; then ng "sweep message has a doubled prefix"; else ok "sweep message has a single prefix"; fi
if grep -q '^DELETE .*/qemu/9101?' "$STUB_LOG"; then ok "sweep continued after the unreadable VM"; else ng "sweep stopped at the unreadable VM"; fi

all=$(seq 9100 9199 | sed 's/.*/{"vmid":&}/' | paste -sd, -)
echo "{\"data\":[$all]}" > "$TEST_DIR/vms.json"
run_vm fail "nextid fails when the range is full (never leaves it)" "no free VMID" nextid
if grep -q 'cluster/nextid' "$STUB_LOG"; then ng "nextid used cluster/nextid"; else ok "nextid never calls cluster/nextid"; fi

echo '{"data":[]}' > "$TEST_DIR/vms.json"
# 上限の環境変数 (既定 4096 MB / 4 コア)
run_vm fail "clone refuses --cores above the default cap of 4" "--cores must be 1-4" clone --cores 5
run_vm pass "clone accepts --cores 4" "" clone --cores 4
PVE_VERIFY_MAX_MEM_MB=8192 run_vm pass "raised PVE_VERIFY_MAX_MEM_MB lets clone --mem 8192 pass" "" clone --mem 8192
if grep -q 'memory=8192' "$STUB_LOG"; then ok "clone applied memory=8192"; else ng "clone did not apply memory=8192"; fi
PVE_VERIFY_MAX_CORES=8 run_vm pass "raised PVE_VERIFY_MAX_CORES lets clone --cores 8 pass" "" clone --cores 8
PVE_VERIFY_MAX_MEM_MB=8192 run_vm fail "clone still refuses above a raised cap" "--mem must be 512-8192" clone --mem 8193
PVE_VERIFY_MAX_MEM_MB=1024 run_vm fail "a lowered PVE_VERIFY_MAX_MEM_MB is honoured" "--mem must be 512-1024" clone --mem 2048
for bad in abc 0 -1 1.5 ""; do
    [[ -n $bad ]] || continue
    PVE_VERIFY_MAX_MEM_MB=$bad run_vm fail "invalid PVE_VERIFY_MAX_MEM_MB '$bad' fails" "PVE_VERIFY_MAX_MEM_MB must be a positive integer" clone
    PVE_VERIFY_MAX_CORES=$bad run_vm fail "invalid PVE_VERIFY_MAX_CORES '$bad' fails" "PVE_VERIFY_MAX_CORES must be a positive integer" clone
    no_mutation "invalid limit '$bad' made no mutating call"
done
echo 'PVE_VERIFY_MAX_MEM_MB=6144' > "$TEST_DIR/env-limit"
cat "$TEST_DIR/env" "$TEST_DIR/env-limit" > "$TEST_DIR/env-cap"
PVE_ENV_FILE="$TEST_DIR/env-cap" run_vm pass "PVE_VERIFY_MAX_MEM_MB is also read from the env file" "" clone --mem 6144

# set-resources: 範囲内の値でだけ PUT .../config を発行する
run_vm pass "set-resources --mem --cores" "restarted" set-resources 9101 --mem 3072 --cores 3
exp="PUT /nodes/testnode/qemu/9101/config --data-urlencode memory=3072 --data-urlencode cores=3"
mut=$(grep -Ev '^GET ' "$STUB_LOG" || true)
if [[ $mut == "$exp" ]]; then ok "set-resources issued exactly one PUT config"; else ng "set-resources calls: $mut"; fi
run_vm pass "set-resources --mem only" "" set-resources 9101 --mem 1024
if [[ $(grep -Ev '^GET ' "$STUB_LOG") == "PUT /nodes/testnode/qemu/9101/config --data-urlencode memory=1024" ]]; then ok "set-resources --mem only sent memory only"; else ng "set-resources --mem only calls: $(grep -Ev '^GET ' "$STUB_LOG")"; fi
run_vm pass "set-resources --cores only" "" set-resources 9101 --cores 1
if [[ $(grep -Ev '^GET ' "$STUB_LOG") == "PUT /nodes/testnode/qemu/9101/config --data-urlencode cores=1" ]]; then ok "set-resources --cores only sent cores only"; else ng "set-resources --cores only calls: $(grep -Ev '^GET ' "$STUB_LOG")"; fi
run_vm fail "set-resources rejects --mem above the cap" "--mem must be 512-4096" set-resources 9101 --mem 4097
no_mutation "set-resources over-cap mem made no mutating call"
run_vm fail "set-resources rejects --mem below 512" "--mem must be 512-4096" set-resources 9101 --mem 511
no_mutation "set-resources under-min mem made no mutating call"
run_vm fail "set-resources rejects --cores above the cap" "--cores must be 1-4" set-resources 9101 --cores 5
no_mutation "set-resources over-cap cores made no mutating call"
run_vm fail "set-resources rejects --cores 0" "--cores must be 1-4" set-resources 9101 --cores 0
run_vm fail "set-resources rejects a non-numeric --mem" "--mem must be" set-resources 9101 --mem 2g
run_vm fail "set-resources needs --mem or --cores" "give at least one" set-resources 9101
no_mutation "set-resources without options made no mutating call"
run_vm fail "set-resources --mem without a value" "needs a value" set-resources 9101 --mem
run_vm fail "set-resources rejects an unknown option" "unknown option" set-resources 9101 --disk 5
PVE_VERIFY_MAX_MEM_MB=8192 run_vm pass "set-resources honours a raised cap" "" set-resources 9101 --mem 8192
run_vm fail "set-resources refuses an out-of-area VMID" "outside the VM area" set-resources 100 --mem 1024
run_vm fail "set-resources refuses the template area" "outside the VM area" set-resources 9000 --mem 1024
run_vm fail "set-resources refuses a missing tag" "missing tag" set-resources 9102 --mem 1024
run_vm fail "set-resources refuses a wrong name prefix" "does not start with" set-resources 9103 --mem 1024
run_vm fail "set-resources refuses a template VM" "is a template" set-resources 9105 --mem 1024
no_mutation "refused set-resources calls made no mutating call"
run_vm pass "--dry-run set-resources" "DRY-RUN" --dry-run set-resources 9101 --mem 1024
no_mutation "--dry-run set-resources made no mutating call"
run_vm pass "trailing --dry-run set-resources" "DRY-RUN" set-resources 9101 --mem 1024 --dry-run
no_mutation "trailing --dry-run set-resources made no mutating call"

# snapshot / rollback
run_vm pass "snapshot posts snapname" "" snapshot 9101 clean-1
exp="POST /nodes/testnode/qemu/9101/snapshot --data-urlencode snapname=clean-1"
if [[ $(grep -E '^(POST|PUT|DELETE) ' "$STUB_LOG" | grep -v '/tasks/') == "$exp" ]]; then ok "snapshot used POST .../snapshot with snapname"; else ng "snapshot calls: $(grep -Ev '^GET ' "$STUB_LOG")"; fi
if grep -q '^GET /nodes/testnode/tasks/.*/status' "$STUB_LOG"; then ok "snapshot waited for the task"; else ng "snapshot did not wait for the task"; fi
run_vm pass "rollback posts to snapshot/NAME/rollback" "" rollback 9101 clean-1
if [[ $(grep -E '^(POST|PUT|DELETE) ' "$STUB_LOG" | grep -v '/tasks/') == "POST /nodes/testnode/qemu/9101/snapshot/clean-1/rollback" ]]; then ok "rollback used POST .../snapshot/clean-1/rollback"; else ng "rollback calls: $(grep -Ev '^GET ' "$STUB_LOG")"; fi
for sub in snapshot rollback; do
    for bad in 1abc 'a b' 'a/b' 'a;b' '../x' '-x' '_x' "$(printf 'a%.0s' $(seq 1 41))" ''; do
        run_vm fail "$sub rejects the invalid NAME '${bad:0:12}'" "NAME must match" "$sub" 9101 "$bad"
        no_mutation "$sub with the invalid NAME '${bad:0:12}' made no mutating call"
    done
    run_vm pass "$sub accepts a 40-character NAME" "" "$sub" 9101 "$(printf 'a%.0s' $(seq 1 40))"
    run_vm fail "$sub without NAME" "usage" "$sub" 9101
    run_vm fail "$sub refuses an out-of-area VMID" "outside the VM area" "$sub" 100 ok
    run_vm fail "$sub refuses the template area" "outside the VM area" "$sub" 9000 ok
    run_vm fail "$sub refuses a missing tag" "missing tag" "$sub" 9102 ok
    run_vm fail "$sub refuses a wrong name prefix" "does not start with" "$sub" 9103 ok
    no_mutation "refused $sub calls made no mutating call"
    run_vm pass "--dry-run $sub" "DRY-RUN" --dry-run "$sub" 9101 ok
    no_mutation "--dry-run $sub made no mutating call"
done
cat > "$TEST_DIR/api-fail-rollback.sh" <<'STUB3'
#!/usr/bin/env bash
case "$2" in
    */tasks/*/status) printf '%s\n' "$*" >> "$STUB_LOG"; echo '{"data":{"status":"stopped","exitstatus":"rollback failed"}}' ;;
    *) exec bash "$STUB_REAL" "$@" ;;
esac
STUB3
PVE_API_SCRIPT="$TEST_DIR/api-fail-rollback.sh" run_vm fail "rollback reports a failed task" "task failed: rollback failed" rollback 9101 ok

# wait-agent: タイムアウトのメッセージに QEMU-GA のヒントを足す (終了コードは 1 のまま)
rc=0; out=$(STUB_PING_FAIL=1 bash "$SCRIPT" wait-agent 9101 0 2>&1) || rc=$?
if [[ $rc -eq 1 && $out == *"Start-Service QEMU-GA"* && $out == *"ping-boom"* ]]; then ok "wait-agent timeout hints Start-Service QEMU-GA and keeps exit 1"; else ng "wait-agent timeout: rc=$rc out=$out"; fi
rc=0; bash "$SCRIPT" wait-agent 9101 5 >/dev/null 2>&1 || rc=$?
if [[ $rc -eq 0 ]]; then ok "wait-agent still exits 0 when the agent answers"; else ng "wait-agent success exit was $rc"; fi

# start: 同じ hostpci デバイスを使う実行中の別 VM があれば起動しない (best-effort の早期失敗)
cfgraw() { printf '%s' "$2" > "$TEST_DIR/cfg/$1.json"; }
cfgraw 9120 '{"data":{"name":"vmv-gpu","tags":"vm-verify","memory":2048,"hostpci0":"0000:01:00.0,pcie=1"}}'
cfgraw 9121 '{"data":{"name":"vmv-gpu-other","tags":"vm-verify","memory":2048,"hostpci0":"01:00.0,x-vga=1"}}'
cfgraw 9122 '{"data":{"name":"vmv-gpu-diff","tags":"vm-verify","memory":2048,"hostpci1":"host=0000:02:00.0"}}'
cfgraw 9123 '{"data":{"name":"vmv-map","tags":"vm-verify","memory":2048,"hostpci0":"mapping=rtx,pcie=1"}}'
cfgraw 9124 '{"data":{"name":"vmv-multi","tags":"vm-verify","memory":2048,"hostpci2":"host=0000:03:00.0;0000:01:00.0,pcie=1"}}'
cfgraw 9125 '{"data":{"name":"vmv-plain","tags":"vm-verify","memory":2048}}'
vmsjson() { echo "{\"data\":[$1]}" > "$TEST_DIR/vms.json"; }
vmsjson '{"vmid":9120,"status":"stopped","node":"testnode","type":"qemu"},{"vmid":9121,"status":"running","node":"testnode","type":"qemu"}'
run_vm fail "start refuses when a running VM uses the same hostpci device" "running VM 9121 already uses hostpci device '01:00.0'" start 9120
no_mutation "hostpci conflict made no mutating call"
vmsjson '{"vmid":9120,"status":"stopped"},{"vmid":9121,"status":"stopped"}'
run_vm pass "start allowed when the other VM with the same device is stopped" "" start 9120
vmsjson '{"vmid":9120,"status":"running"},{"vmid":9121,"status":"running"}'
run_vm fail "start refuses a conflict even when the target is listed as running" "9121" start 9120
vmsjson '{"vmid":9120,"status":"stopped"},{"vmid":9122,"status":"running"}'
cfgraw 9122 '{"data":{"name":"vmv-gpu-diff","tags":"vm-verify","memory":2048,"hostpci1":"host=0000:02:00.0"}}'
run_vm pass "start allowed when the running VM uses another device" "" start 9120
vmsjson '{"vmid":9124,"status":"stopped"},{"vmid":9120,"status":"running"}'
run_vm fail "start refuses a conflict on one of several host= devices" "already uses hostpci device '01:00.0'" start 9124
vmsjson '{"vmid":9123,"status":"stopped"},{"vmid":9122,"status":"running"},{"vmid":9121,"status":"running"}'
run_vm pass "start allowed when mapping= names differ from other devices" "" start 9123
cfgraw 9126 '{"data":{"name":"vmv-map2","tags":"vm-verify","memory":2048,"hostpci0":"mapping=rtx"}}'
vmsjson '{"vmid":9123,"status":"stopped"},{"vmid":9126,"status":"running"}'
run_vm fail "start refuses a conflict on the same mapping" "uses hostpci device 'mapping=rtx'" start 9123
vmsjson '{"vmid":9125,"status":"stopped"},{"vmid":9121,"status":"running"}'
: > "$STUB_LOG"
run_vm pass "start allowed for a VM without hostpci" "" start 9125
if grep -q 'qemu/9121/config' "$STUB_LOG"; then ng "start read other VM configs although the target has no hostpci"; else ok "start skips the hostpci check for a VM without hostpci"; fi
vmsjson '{"vmid":9120,"status":"stopped"},{"vmid":9121,"status":"running","node":"othernode"}'
run_vm pass "start ignores running VMs on other nodes" "" start 9120
vmsjson '{"vmid":9120,"status":"stopped"},{"vmid":9199,"status":"running"}'
run_vm pass "unreadable config of a running VM warns and continues" "could not read the config of running VM 9199" start 9120
STUB_FAIL_LIST=1 run_vm fail "start fails when the VM list cannot be read for a hostpci VM" "cannot list VMs" start 9120
no_mutation "start with an unreadable VM list made no mutating call"
vmsjson '{"vmid":9120,"status":"stopped"},{"vmid":9121,"status":"running"}'
run_vm fail "--dry-run start still refuses a hostpci conflict" "already uses hostpci device" --dry-run start 9120
no_mutation "--dry-run start with a conflict made no mutating call"

# run-detached: スクリプトの put → 既定は Start-Process、--gui は schtasks /it
vmsjson ''
export PVE_RUN_TOKEN=abcd1234ef
run_vm pass "run-detached prints the token and paths" "token=abcd1234ef" run-detached 9101 -- dir C:\\
out=$(bash "$SCRIPT" run-detached 9101 -- echo hi 2>&1)
for want in 'log=C:\Windows\Temp\pve-run-abcd1234ef.log' 'done=C:\Windows\Temp\pve-run-abcd1234ef.done'; do
    if [[ $out == *"$want"* ]]; then ok "run-detached output has $want"; else ng "run-detached output lacks $want: $out"; fi
done
: > "$STUB_LOG"
bash "$SCRIPT" run-detached 9101 -- echo hi >/dev/null 2>&1
if grep -q '^POST /nodes/testnode/qemu/9101/agent/file-write --data-urlencode file=C:\\Windows\\Temp\\pve-run-abcd1234ef.ps1' "$STUB_LOG"; then ok "run-detached put the script"; else ng "run-detached did not put the script: $(cat "$STUB_LOG")"; fi
if grep -q '^POST /nodes/testnode/qemu/9101/agent/exec .*Start-Process powershell -WindowStyle Hidden.*pve-run-abcd1234ef.ps1' "$STUB_LOG"; then ok "run-detached launches with Start-Process"; else ng "run-detached did not use Start-Process"; fi
if grep -q 'schtasks' "$STUB_LOG"; then ng "run-detached without --gui used schtasks"; else ok "run-detached without --gui does not use schtasks"; fi
put_line=$(grep -n 'agent/file-write' "$STUB_LOG" | head -1 | cut -d: -f1)
exec_line=$(grep -n 'agent/exec ' "$STUB_LOG" | head -1 | cut -d: -f1)
if [[ -n $put_line && -n $exec_line && $put_line -lt $exec_line ]]; then ok "run-detached puts the script before launching"; else ng "run-detached order: put=$put_line exec=$exec_line"; fi
# スクリプトの内容: COMMAND は空白で連結され、PowerShell コードとして本文にだけ入る
cat > "$TEST_DIR/api-capture.sh" <<'STUB4'
#!/usr/bin/env bash
for a in "$@"; do
    case "$a" in content@*) base64 -d < "${a#content@}" > "$STUB_CAPTURE" ;; esac
done
exec bash "$STUB_REAL" "$@"
STUB4
export STUB_CAPTURE="$TEST_DIR/captured.ps1"
PVE_API_SCRIPT="$TEST_DIR/api-capture.sh" bash "$SCRIPT" run-detached 9101 -- Get-Process '|' Select-Object -First 1 >/dev/null 2>&1
if [[ $(head -c 3 "$STUB_CAPTURE" | od -An -tx1 | tr -d ' ') == efbbbf ]]; then ok "script starts with a UTF-8 BOM"; else ng "script has no BOM"; fi
if grep -qxF 'Get-Process | Select-Object -First 1' "$STUB_CAPTURE"; then ok "COMMAND is joined with spaces into the script body"; else ng "script body: $(cat "$STUB_CAPTURE")"; fi
if grep -qF "pve-run-abcd1234ef.log" "$STUB_CAPTURE" && grep -qF "Set-Content -Path 'C:\\Windows\\Temp\\pve-run-abcd1234ef.done'" "$STUB_CAPTURE"; then ok "script writes the log and the done marker"; else ng "script lacks log/done handling: $(cat "$STUB_CAPTURE")"; fi
# ホスト側のシェルで評価されない
PVE_API_SCRIPT="$TEST_DIR/api-capture.sh" bash "$SCRIPT" run-detached 9101 -- 'echo $(touch '"$TEST_DIR"'/pwned) `touch '"$TEST_DIR"'/pwned2`' >/dev/null 2>&1
if [[ -e $TEST_DIR/pwned || -e $TEST_DIR/pwned2 ]]; then ng "run-detached evaluated COMMAND on the host"; else ok "run-detached does not evaluate COMMAND on the host"; fi
# shellcheck disable=SC2016
if grep -qF '$(touch' "$STUB_CAPTURE"; then ok "COMMAND text reaches the script verbatim"; else ng "script body: $(cat "$STUB_CAPTURE")"; fi
run_vm fail "run-detached rejects a command line that would close the here-string" "must not start with" run-detached 9101 -- $'echo a\n'"'@"
no_mutation "run-detached with a closing here-string line made no mutating call"
# --gui
export PVE_VERIFY_WIN_USER=labuser
: > "$STUB_LOG"
run_vm pass "run-detached --gui" "token=abcd1234ef" run-detached 9101 --gui -- notepad.exe
if grep -q 'command=schtasks .*command=/tn .*command=pve-run-abcd1234ef .*command=/tr .*command=/sc .*command=once .*command=/st .*command=00:00 .*command=/it .*command=/ru .*command=labuser .*command=/f' "$STUB_LOG"; then ok "run-detached --gui creates a task with /it for the configured user"; else ng "run-detached --gui schtasks create: $(grep -c schtasks "$STUB_LOG") $(grep schtasks "$STUB_LOG" | head -1)"; fi
if grep -q 'command=schtasks --data-urlencode command=/run --data-urlencode command=/tn --data-urlencode command=pve-run-abcd1234ef$' "$STUB_LOG"; then ok "run-detached --gui runs the task"; else ng "run-detached --gui did not run the task"; fi
if grep -q 'Start-Process' "$STUB_LOG"; then ng "run-detached --gui used Start-Process"; else ok "run-detached --gui does not use Start-Process"; fi
if grep -q 'agent/file-write' "$STUB_LOG"; then ok "run-detached --gui put the script"; else ng "run-detached --gui did not put the script"; fi
unset PVE_VERIFY_WIN_USER
run_vm fail "run-detached --gui without PVE_VERIFY_WIN_USER fails" "PVE_VERIFY_WIN_USER" run-detached 9101 --gui -- notepad.exe
no_mutation "run-detached --gui without a user made no mutating call"
PVE_VERIFY_WIN_USER='bad user;x' run_vm fail "run-detached --gui rejects an invalid user" "invalid characters" run-detached 9101 --gui -- notepad.exe
no_mutation "run-detached --gui with an invalid user made no mutating call"
# 検証失敗・上限超過では変更系 API を発行しない
for tok in 'ab cd' 'abc' 'abcd1234;x' '../../../x1234' 'abcd1234ef0123456789abcd01234567890'; do
    PVE_RUN_TOKEN=$tok run_vm fail "run-detached rejects the token '${tok:0:14}'" "invalid token" run-detached 9101 -- echo hi
    no_mutation "run-detached with the invalid token '${tok:0:14}' made no mutating call"
done
big=$(head -c 40000 /dev/zero | tr '\0' 'a')
run_vm fail "run-detached fails before running when the script exceeds the put limit" "bytes > 32768" run-detached 9101 -- "$big"
no_mutation "oversized run-detached made no mutating call"
if grep -q '/agent/exec' "$STUB_LOG"; then ng "oversized run-detached launched something"; else ok "oversized run-detached did not launch"; fi
run_vm fail "run-detached refuses an out-of-area VMID" "outside the VM area" run-detached 100 -- echo hi
run_vm fail "run-detached refuses a missing tag" "missing tag" run-detached 9102 -- echo hi
run_vm fail "run-detached refuses a wrong name prefix" "does not start with" run-detached 9103 -- echo hi
no_mutation "refused run-detached calls made no mutating call"
run_vm fail "run-detached needs --" "usage" run-detached 9101 echo hi
run_vm fail "run-detached needs a command" "no command given" run-detached 9101 --
run_vm pass "--dry-run run-detached" "DRY-RUN" --dry-run run-detached 9101 -- echo hi
no_mutation "--dry-run run-detached made no mutating call"
out=$(bash "$SCRIPT" --dry-run run-detached 9101 -- secretcmd 2>&1)
if [[ $out == *secretcmd* ]]; then ng "dry-run run-detached leaked the command text"; else ok "dry-run run-detached does not print the command text"; fi
PVE_VERIFY_WIN_USER=labuser run_vm pass "--dry-run run-detached --gui" "DRY-RUN" --dry-run run-detached 9101 --gui -- notepad.exe
unset PVE_RUN_TOKEN
out=$(bash "$SCRIPT" run-detached 9101 -- echo hi 2>/dev/null)
nl=$'\n'
if [[ $out =~ ^token=[0-9a-f]{16}${nl}log= ]]; then ok "run-detached generates a random 16-hex token"; else ng "run-detached random token: $out"; fi

# wait-file: ファイルが現れると内容を出して成功、無いままなら --timeout で失敗する
run_vm pass "wait-file prints the file content" "abc" wait-file 9101 'C:\Windows\Temp\pve-run-abcd1234ef.done'
no_mutation "wait-file made no mutating call"
STUB_FILE_FAIL=1 run_vm fail "wait-file times out when the file never appears" "did not appear within 0s" wait-file 9101 'C:\x' --timeout 0
STUB_FILE_FAIL=1 run_vm fail "wait-file times out with the default option form" "did not appear within 1s" wait-file 9101 'C:\x' --timeout 1
run_vm fail "wait-file rejects a non-numeric timeout" "needs seconds" wait-file 9101 'C:\x' --timeout x
run_vm fail "wait-file rejects an unknown argument" "unknown argument" wait-file 9101 'C:\x' --bogus
run_vm fail "wait-file needs a path" "usage" wait-file 9101
run_vm fail "wait-file refuses an out-of-area VMID" "outside the VM area" wait-file 100 'C:\x'
run_vm fail "wait-file refuses a missing tag" "missing tag" wait-file 9102 'C:\x'
# 数回失敗してから現れるファイルを待てる
cat > "$TEST_DIR/api-late.sh" <<'STUB5'
#!/usr/bin/env bash
case "$2" in
    */agent/file-read*)
        n=$(cat "$STUB_COUNT" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$STUB_COUNT"
        if [[ $n -lt 3 ]]; then echo "no-such-file" >&2; exit 1; fi
        echo '{"data":{"content":"0"}}'
        ;;
    *) exec bash "$STUB_REAL" "$@" ;;
esac
STUB5
export STUB_COUNT="$TEST_DIR/count"
rm -f "$STUB_COUNT"
rc=0; out=$(PVE_API_SCRIPT="$TEST_DIR/api-late.sh" bash "$SCRIPT" wait-file 9101 'C:\x' --timeout 30 2>&1) || rc=$?
if [[ $rc -eq 0 && $out == 0 && $(cat "$STUB_COUNT") -eq 3 ]]; then ok "wait-file polls until the file appears"; else ng "wait-file late: rc=$rc out=$out count=$(cat "$STUB_COUNT")"; fi

if [[ $FAILED -ne 0 ]]; then echo "FAILED"; exit 1; fi
echo "All pve-vm tests passed"

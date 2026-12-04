#!/usr/bin/env bash
# 使い捨て検証 VM の作成・操作・破棄。転送は pve-api.sh に任せ、安全策 (VMID エリア・タグ・名前) をここで強制する。
# 設定は ~/.env から grep で読む (source はしない)。
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
API="${PVE_API_SCRIPT:-$HERE/pve-api.sh}"
ENV_FILE="${PVE_ENV_FILE:-$HOME/.env}"
POLL="${PVE_VM_POLL:-2}"

# VMID は 2 つの重ならないエリアに分ける。変更系の操作が作用するのは VM エリアだけ (例外は to-template が新しい VM をテンプレートエリアに作ること)
TEMPLATE_MIN=9000
TEMPLATE_MAX=9099
RANGE_MIN=9100
RANGE_MAX=9199
TEMPLATE_ID=9000 # PVE_VERIFY_TEMPLATE_VMID の既定値 (テンプレートエリア内)
TAG=vm-verify
PREFIX=vmv-
MIN_FREE_MB=1024 # 起動後もホストに残すメモリ
DEFAULT_MEM=2048
DEFAULT_CORES=2
DRY=0

usage() {
  cat >&2 <<'USAGE'
Usage: bash pve-vm.sh [--dry-run] SUBCOMMAND ...
  nextid [--template]                     free VMID in 9100-9199 (VM area), or in 9000-9099 with --template
  clone [TEMPLATE_VMID] [--name N] [--mem MB] [--cores N]   full clone (about 5-8 min) into the VM area; prints the new VMID; --mem 512-MAX_MEM, default 2048
  to-template VMID [--name N]             full-clone a stopped VM-area VM into a free template-area VMID, tag it and convert it to a template; prints the template VMID
  start VMID | stop VMID | destroy VMID
  set-resources VMID [--mem MB] [--cores N]   update memory/cores (limits as for clone); takes effect after a restart
  snapshot VMID NAME | rollback VMID NAME     NAME matches [A-Za-z][A-Za-z0-9_-]{0,39}
  wait-task UPID [TIMEOUT]
  wait-agent VMID [TIMEOUT]               wait for the guest agent (default 300 s)
  ip VMID                                 first non-loopback, non-link-local IPv4
  exec VMID [--timeout S] -- CMD ARGS...  guest agent exec; exit codes 1-255 propagate, larger ones are reported on stderr and exit 1
  put VMID LOCAL REMOTE                   small files only (max 32 KiB)
  get VMID REMOTE LOCAL
  run-detached VMID [--gui] -- COMMAND... run COMMAND (joined with spaces, written as PowerShell code) detached in the guest; --gui runs it in the interactive session via schtasks /it (needs PVE_VERIFY_WIN_USER); prints the token, log and done paths
  wait-file VMID PATH [--timeout S]       poll until a guest file exists (default 300 s), then print it
  screenshot VMID OUT.png                 VNC screenshot (needs the pve-vnc.py venv)
  sweep [--older-than HOURS] [--destroy]  list (or destroy) leftover throwaway VMs
--dry-run (before or after the subcommand; after -- in exec it is a guest argument): GET requests (guards, lookups) still run; mutating calls are only printed to stderr.
Config in ~/.env: PVE_NODE, PVE_VERIFY_STORAGE, PVE_VERIFY_BRIDGE (vmbr0), PVE_VERIFY_TEMPLATE_VMID (9000),
  PVE_VERIFY_MAX_MEM_MB (4096), PVE_VERIFY_MAX_CORES (4), PVE_VERIFY_WIN_USER (run-detached --gui).
Safety: every VM must be in 9100-9199, tagged vm-verify, named vmv-*; a template must be in 9000-9099 with template=1.
USAGE
}

die() {
  echo "pve-vm: $*" >&2
  exit 1
}

# pve-api.sh と同じ規則で ~/.env から値を読む (最後の行を採用、対の引用符のみ除去)
getenv() {
  [ -r "$ENV_FILE" ] || return 0
  { grep -E "^(export )?$1=" "$ENV_FILE" || true; } | tail -n 1 | tr -d '\r' |
    sed -E "s/^(export )?$1=//; s/^\"(.*)\"\$/\\1/; t; s/^'(.*)'\$/\\1/"
}

NODE=$(getenv PVE_NODE)
STORAGE=$(getenv PVE_VERIFY_STORAGE)
BRIDGE=$(getenv PVE_VERIFY_BRIDGE)
BRIDGE=${BRIDGE:-vmbr0}
TEMPLATE=$(getenv PVE_VERIFY_TEMPLATE_VMID)
TEMPLATE=${TEMPLATE:-$TEMPLATE_ID}

need_node() {
  [ -n "$NODE" ] || die "PVE_NODE is missing in $ENV_FILE"
  [[ "$NODE" =~ ^[A-Za-z0-9-]+$ ]] || die "PVE_NODE has invalid characters"
}

api() { bash "$API" "$@"; }

# 変更を伴う API 呼び出し。--dry-run では内容を stderr に出すだけで何も送らない
mut() {
  if [ "$DRY" = 1 ]; then
    local out="" a key
    for a in "$@"; do
      # content= / command= の値 (ファイル本文やコマンド行) は出力しない
      case "$a" in
        content@*) [ -f "${a#content@}" ] && a="content@<$(stat -c %s "${a#content@}") bytes>" ;;
      esac
      case "$a" in content=* | command=*) key=${a%%=*}; a="$key=<$((${#a} - ${#key} - 1)) bytes>" ;; esac
      out+=" ${a:0:100}"
    done
    echo "DRY-RUN:$out" >&2
    return 0
  fi
  api "$@"
}

is_num() { [[ "${1:-}" =~ ^[0-9]+$ ]]; }

in_range() { is_num "$1" && [ "$1" -ge "$RANGE_MIN" ] && [ "$1" -le "$RANGE_MAX" ]; }

in_template_range() { is_num "$1" && [ "$1" -ge "$TEMPLATE_MIN" ] && [ "$1" -le "$TEMPLATE_MAX" ]; }

# 上限値は環境変数、なければ ~/.env から読む。正の整数でなければ失敗する
env_limit() {
  local v=${!1:-}
  [ -n "$v" ] || v=$(getenv "$1")
  v=${v:-$2}
  [[ "$v" =~ ^[1-9][0-9]*$ ]] || die "$1 must be a positive integer (got '$v')"
  echo "$v"
}

load_limits() {
  MAX_MEM=$(env_limit PVE_VERIFY_MAX_MEM_MB 4096)
  MAX_CORES=$(env_limit PVE_VERIFY_MAX_CORES 4)
}

check_resources() {
  local who=$1 mem=$2 cores=$3
  load_limits
  if [ -n "$mem" ]; then
    is_num "$mem" && [ "$mem" -ge 512 ] && [ "$mem" -le "$MAX_MEM" ] || die "$who: --mem must be 512-$MAX_MEM (MB)"
  fi
  if [ -n "$cores" ]; then
    is_num "$cores" && [ "$cores" -ge 1 ] && [ "$cores" -le "$MAX_CORES" ] || die "$who: --cores must be 1-$MAX_CORES"
  fi
}

cfg_get() { api GET "/nodes/$NODE/qemu/$1/config"; }

# 全 VMID 付きサブコマンドの共通ガード: 範囲 + タグ + 名前 + テンプレートでないこと。通れば VM の config JSON を stdout に出す
guard() {
  local id=$1 cfg name tags
  need_node
  in_range "$id" || die "refusing VMID '$id': outside the VM area $RANGE_MIN-$RANGE_MAX"
  cfg=$(cfg_get "$id" 2>/dev/null) || die "cannot read config of VM $id (does it exist?)"
  name=$(jq -r '.data.name // ""' <<<"$cfg")
  tags=$(jq -r '.data.tags // ""' <<<"$cfg")
  [[ "$name" == "$PREFIX"* ]] || die "refusing VM $id: name '$name' does not start with '$PREFIX'"
  jq -e --arg t "$TAG" '[(.data.tags // "") | splits("[;, ]")] | index($t)' <<<"$cfg" >/dev/null ||
    die "refusing VM $id: missing tag '$TAG' (tags: '$tags')"
  [ "$(jq -r '.data.template // 0' <<<"$cfg")" != 1 ] || die "refusing VM $id: it is a template"
  printf '%s' "$cfg"
}

guard_template() {
  local id=$1 cfg name
  need_node
  in_template_range "$id" || die "refusing template '$id': outside the template area $TEMPLATE_MIN-$TEMPLATE_MAX"
  cfg=$(cfg_get "$id" 2>/dev/null) || die "cannot read config of template $id (not built yet? see references/windows-template.md)"
  [ "$(jq -r '.data.template // 0' <<<"$cfg")" = 1 ] || die "refusing VM $id: not a template (template=1 missing)"
  name=$(jq -r '.data.name // ""' <<<"$cfg")
  [[ "$name" == "$PREFIX"* ]] || die "refusing template $id: name '$name' does not start with '$PREFIX'"
  jq -e --arg t "$TAG" '[(.data.tags // "") | splits("[;, ]")] | index($t)' <<<"$cfg" >/dev/null ||
    die "refusing template $id: missing tag '$TAG'"
}

cmd_nextid() {
  local used id lo=$RANGE_MIN hi=$RANGE_MAX
  case "${1:-}" in
    "") ;;
    --template) lo=$TEMPLATE_MIN; hi=$TEMPLATE_MAX ;;
    *) die "nextid: unknown option '$1'" ;;
  esac
  need_node
  # $(...) の中では set -e が効かないので、一覧取得の失敗は明示的に検出する (空の一覧と取り違えて使用中の VMID を返さないため)
  used=$(api GET "/cluster/resources?type=vm") || die "cannot list VMs (cluster/resources)"
  used=$(jq -r '.data[].vmid' <<<"$used")
  for ((id = lo; id <= hi; id++)); do
    if ! grep -qx "$id" <<<"$used"; then
      echo "$id"
      return 0
    fi
  done
  die "no free VMID in $lo-$hi (run: sweep)"
}

cmd_wait_task() {
  local upid=${1:-} timeout=${2:-600} deadline st
  [[ "$upid" =~ ^UPID:[A-Za-z0-9._:@-]+$ ]] || die "invalid UPID"
  is_num "$timeout" || die "wait-task: TIMEOUT must be seconds"
  need_node
  [ "$DRY" = 1 ] && return 0
  deadline=$(($(date +%s) + timeout))
  while :; do
    st=$(api GET "/nodes/$NODE/tasks/$upid/status" | jq -r '.data | "\(.status) \(.exitstatus // "")"')
    case "$st" in
      "stopped OK") return 0 ;;
      stopped*) die "task failed: ${st#stopped }" ;;
    esac
    [ "$(date +%s)" -lt "$deadline" ] || die "task did not finish within ${timeout}s"
    sleep "$POLL"
  done
}

# POST/DELETE の結果から UPID を取り出して待つ
run_task() {
  local out upid
  out=$(mut "$@")
  [ "$DRY" = 1 ] && return 0
  upid=$(jq -r '.data // ""' <<<"$out")
  cmd_wait_task "$upid" "${TASK_TIMEOUT:-600}"
}

cmd_clone() {
  local tmpl=$TEMPLATE name="" mem=$DEFAULT_MEM cores=$DEFAULT_CORES newid net0 cfg
  if [ $# -gt 0 ] && [[ "$1" != --* ]]; then
    tmpl=$1
    shift
  fi
  while [ $# -gt 0 ]; do
    case "$1" in
      --name) [ $# -ge 2 ] || die "clone: $1 needs a value"; name=$2; shift 2 ;;
      --mem) [ $# -ge 2 ] || die "clone: $1 needs a value"; mem=$2; shift 2 ;;
      --cores) [ $# -ge 2 ] || die "clone: $1 needs a value"; cores=$2; shift 2 ;;
      *) die "clone: unknown option '$1'" ;;
    esac
  done
  check_resources clone "$mem" "$cores"
  [ -n "$STORAGE" ] || die "PVE_VERIFY_STORAGE is missing in $ENV_FILE (do not use local-lvm: it is small)"
  [[ "$STORAGE" =~ ^[A-Za-z0-9._-]+$ ]] || die "PVE_VERIFY_STORAGE has invalid characters"
  [[ "$BRIDGE" =~ ^[A-Za-z0-9._-]+$ ]] || die "PVE_VERIFY_BRIDGE has invalid characters"
  guard_template "$tmpl"
  newid=$(cmd_nextid)
  name=${name:-$PREFIX$newid}
  [[ "$name" =~ ^vmv-[A-Za-z0-9-]+$ ]] || die "clone: name must match vmv-[A-Za-z0-9-]+"
  echo "pve-vm: cloning $tmpl -> $newid ($name)" >&2
  # フルクローンは 64 GiB のディスクで 8 分ほどかかるので待ち時間を長めにする
  TASK_TIMEOUT=1800 run_task POST "/nodes/$NODE/qemu/$tmpl/clone" --data-urlencode "newid=$newid" \
    --data-urlencode "name=$name" --data-urlencode "full=1" --data-urlencode "storage=$STORAGE"
  # クローンは tags を引き継がない場合があるので、タグ・作成時刻 (sweep 用)・サイズ・ブリッジを明示的に設定する
  local args=(--data-urlencode "tags=$TAG;vmv-created-$(date +%s)" --data-urlencode "memory=$mem" --data-urlencode "cores=$cores")
  if [ "$DRY" != 1 ]; then
    cfg=$(cfg_get "$newid") || cfg=""
    net0=$(jq -r '.data.net0 // ""' <<<"$cfg")
    if [[ "$net0" == *bridge=* ]]; then
      args+=(--data-urlencode "net0=$(sed -E "s/bridge=[^,]+/bridge=$BRIDGE/" <<<"$net0")")
    else
      echo "pve-vm: warning: could not read net0 of VM $newid; it keeps the template bridge (not $BRIDGE)" >&2
    fi
  fi
  # config の POST は非同期 (UPID を返す) なので、同期の PUT を使い HTTP エラーをここで検出する
  if ! mut PUT "/nodes/$NODE/qemu/$newid/config" "${args[@]}" >/dev/null; then
    # タグが付かないとガードを通らず孤児になるため、直前に自分で作った VM だけをここで消す
    echo "pve-vm: tagging failed; removing the VM just cloned ($newid)" >&2
    api DELETE "/nodes/$NODE/qemu/$newid?purge=1&destroy-unreferenced-disks=1" >/dev/null || true
    die "clone: failed to configure VM $newid"
  fi
  echo "$newid"
}

cmd_to_template() {
  local id=${1:-} name="" newid status
  shift || true
  while [ $# -gt 0 ]; do
    case "$1" in
      --name) [ $# -ge 2 ] || die "to-template: $1 needs a value"; name=$2; shift 2 ;;
      *) die "to-template: unknown option '$1'" ;;
    esac
  done
  guard "$id" >/dev/null
  [ -n "$STORAGE" ] || die "PVE_VERIFY_STORAGE is missing in $ENV_FILE (do not use local-lvm: it is small)"
  [[ "$STORAGE" =~ ^[A-Za-z0-9._-]+$ ]] || die "PVE_VERIFY_STORAGE has invalid characters"
  status=$(api GET "/nodes/$NODE/qemu/$id/status/current" | jq -r '.data.status // ""')
  [ "$status" = stopped ] || die "to-template: VM $id must be stopped (status: '$status')"
  newid=$(cmd_nextid --template)
  name=${name:-${PREFIX}template-$newid}
  [[ "$name" =~ ^vmv-[A-Za-z0-9-]+$ ]] || die "to-template: name must match vmv-[A-Za-z0-9-]+"
  echo "pve-vm: converting a clone of $id -> template $newid ($name)" >&2
  TASK_TIMEOUT=1800 run_task POST "/nodes/$NODE/qemu/$id/clone" --data-urlencode "newid=$newid" \
    --data-urlencode "name=$name" --data-urlencode "full=1" --data-urlencode "storage=$STORAGE"
  # vmv-created- は付けない (sweep の対象外のため)。run_task は die で exit するので、後始末できるようサブシェルで囲む。
  # 消すのは直前に自分で作った VM だけ
  if ! ( mut PUT "/nodes/$NODE/qemu/$newid/config" --data-urlencode "tags=$TAG;vmv-template" >/dev/null &&
    TASK_TIMEOUT=300 run_task POST "/nodes/$NODE/qemu/$newid/template" ); then
    # 呼び出しは失敗でも変換が済んでいることがあるため、template=1 なら消さない (設定が読めなければ未変換とみなす)
    if [ "$(api GET "/nodes/$NODE/qemu/$newid/config" 2>/dev/null | jq -r '.data.template // 0' 2>/dev/null || true)" = 1 ]; then
      die "to-template: reported failure, but VM $newid is already a template; keeping it (check it, then delete by hand if unwanted)"
    fi
    echo "pve-vm: converting failed; removing the VM just cloned ($newid)" >&2
    run_task DELETE "/nodes/$NODE/qemu/$newid?purge=1&destroy-unreferenced-disks=1"
    die "to-template: failed to convert VM $newid"
  fi
  echo "$newid"
}

# config JSON から hostpciN の値のコンマ前 (PCI アドレスまたは mapping=名前) を 1 行ずつ出す。PCI アドレスは先頭の 0000: を除いて正規化する
hostpci_devs() {
  jq -r '.data | to_entries[] | select(.key | test("^hostpci[0-9]+$")) | .value | tostring | split(",")[0]
    | sub("^host="; "") | split(";")[] | sub("^0000:"; "")' <<<"$1"
}

# 同じ hostpci デバイスを使う実行中の別 VM があれば失敗する。
# 検査と start の間の競合は防げない best-effort の早期失敗で、最終的な拒否は Proxmox に任せる
check_hostpci_conflict() {
  local id=$1 cfg=$2 mine list oid ocfg dev
  mine=$(hostpci_devs "$cfg")
  [ -n "$mine" ] || return 0
  list=$(api GET "/cluster/resources?type=vm") || die "cannot list VMs (cluster/resources)"
  list=$(jq -r --arg n "$NODE" --argjson id "$id" '.data[]
    | select(.status == "running" and .vmid != $id and ((.node // $n) == $n) and ((.type // "qemu") == "qemu")) | .vmid' <<<"$list")
  while read -r oid; do
    [ -n "$oid" ] || continue
    if ! ocfg=$(cfg_get "$oid" 2>/dev/null); then
      echo "pve-vm: warning: could not read the config of running VM $oid; its hostpci devices were not checked" >&2
      continue
    fi
    while read -r dev; do
      [ -n "$dev" ] || continue
      if grep -qxF -- "$dev" <<<"$mine"; then
        die "refusing to start VM $id: running VM $oid already uses hostpci device '$dev'"
      fi
    done <<<"$(hostpci_devs "$ocfg")"
  done <<<"$list"
}

cmd_start() {
  local id=${1:-} cfg mem free
  cfg=$(guard "$id")
  check_hostpci_conflict "$id" "$cfg"
  mem=$(jq -r '.data.memory // 0' <<<"$cfg")
  # memory.free は再利用可能なキャッシュを含まず過小になるため、memory.available を使う (無い場合のみ free)
  free=$(api GET "/nodes/$NODE/status" | jq -r '.data.memory | (.available // .free // 0)')
  free=$((free / 1048576))
  [ $((free - mem)) -ge "$MIN_FREE_MB" ] ||
    die "refusing to start: host available memory ${free} MB - requested ${mem} MB < ${MIN_FREE_MB} MB headroom"
  run_task POST "/nodes/$NODE/qemu/$id/status/start"
}

cmd_stop() {
  local id=${1:-}
  guard "$id" >/dev/null
  run_task POST "/nodes/$NODE/qemu/$id/status/stop"
}

cmd_set_resources() {
  local id=${1:-} mem="" cores="" args=()
  shift || true
  while [ $# -gt 0 ]; do
    case "$1" in
      --mem) [ $# -ge 2 ] || die "set-resources: $1 needs a value"; mem=$2; shift 2 ;;
      --cores) [ $# -ge 2 ] || die "set-resources: $1 needs a value"; cores=$2; shift 2 ;;
      *) die "set-resources: unknown option '$1'" ;;
    esac
  done
  [ -n "$mem" ] || [ -n "$cores" ] || die "set-resources: usage: set-resources VMID [--mem MB] [--cores N] (give at least one)"
  check_resources set-resources "$mem" "$cores"
  guard "$id" >/dev/null
  [ -z "$mem" ] || args+=(--data-urlencode "memory=$mem")
  [ -z "$cores" ] || args+=(--data-urlencode "cores=$cores")
  mut PUT "/nodes/$NODE/qemu/$id/config" "${args[@]}" >/dev/null
  echo "pve-vm: resources of VM $id updated; they take effect after the VM is restarted" >&2
}

check_snapname() {
  [[ "${1:-}" =~ ^[A-Za-z][A-Za-z0-9_-]{0,39}$ ]] || die "$2: NAME must match [A-Za-z][A-Za-z0-9_-]{0,39}"
}

cmd_snapshot() {
  local id=${1:-} name=${2:-}
  [ $# -eq 2 ] || die "snapshot: usage: snapshot VMID NAME"
  check_snapname "$name" snapshot
  guard "$id" >/dev/null
  run_task POST "/nodes/$NODE/qemu/$id/snapshot" --data-urlencode "snapname=$name"
}

cmd_rollback() {
  local id=${1:-} name=${2:-}
  [ $# -eq 2 ] || die "rollback: usage: rollback VMID NAME"
  check_snapname "$name" rollback
  guard "$id" >/dev/null
  run_task POST "/nodes/$NODE/qemu/$id/snapshot/$name/rollback"
}

cmd_destroy() {
  local id=${1:-} status
  guard "$id" >/dev/null
  status=$(api GET "/nodes/$NODE/qemu/$id/status/current" | jq -r '.data.status // ""')
  [ "$status" != running ] || run_task POST "/nodes/$NODE/qemu/$id/status/stop"
  run_task DELETE "/nodes/$NODE/qemu/$id?purge=1&destroy-unreferenced-disks=1"
}

cmd_wait_agent() {
  local id=${1:-} timeout=${2:-300} deadline err
  is_num "$timeout" || die "wait-agent: TIMEOUT must be seconds"
  guard "$id" >/dev/null
  deadline=$(($(date +%s) + timeout))
  until err=$(api POST "/nodes/$NODE/qemu/$id/agent/ping" 2>&1 >/dev/null); do
    [ "$(date +%s)" -lt "$deadline" ] || die "guest agent of VM $id did not respond within ${timeout}s (last error: $err). If the VM booted, start the agent from the console: Start-Service QEMU-GA"
    sleep "$POLL"
  done
}

cmd_ip() {
  local id=${1:-} ip
  guard "$id" >/dev/null
  ip=$(api GET "/nodes/$NODE/qemu/$id/agent/network-get-interfaces" | jq -r '
    [.data.result[]? | (."ip-addresses" // [])[] | select(."ip-address-type" == "ipv4") | ."ip-address"
     | select((startswith("127.") or startswith("169.254.")) | not)] | first // empty')
  [ -n "$ip" ] || die "no usable IPv4 address reported for VM $id"
  echo "$ip"
}

cmd_exec() {
  local id=${1:-} timeout=120 args=() pid deadline st rc
  shift || true
  if [ "${1:-}" = --timeout ]; then
    timeout=${2:-}
    is_num "$timeout" || die "exec: --timeout needs seconds"
    shift 2
  fi
  [ "${1:-}" = -- ] || die "exec: usage: exec VMID [--timeout S] -- CMD ARGS..."
  shift
  [ $# -gt 0 ] || die "exec: no command given"
  guard "$id" >/dev/null
  local a
  for a in "$@"; do args+=(--data-urlencode "command=$a"); done
  if [ "$DRY" = 1 ]; then
    mut POST "/nodes/$NODE/qemu/$id/agent/exec" "${args[@]}"
    return 0
  fi
  pid=$(mut POST "/nodes/$NODE/qemu/$id/agent/exec" "${args[@]}" | jq -r '.data.pid // empty')
  [ -n "$pid" ] || die "exec: no pid returned"
  deadline=$(($(date +%s) + timeout))
  while :; do
    st=$(api GET "/nodes/$NODE/qemu/$id/agent/exec-status?pid=$pid")
    [ "$(jq -r '.data.exited // 0' <<<"$st")" = 1 ] && break
    [ "$(date +%s)" -lt "$deadline" ] || die "exec: still running after ${timeout}s (pid $pid in the guest)"
    sleep "$POLL"
  done
  jq -j '.data["out-data"] // ""' <<<"$st"
  jq -j '.data["err-data"] // ""' <<<"$st" >&2
  [ "$(jq -r '.data["out-truncated"] // false' <<<"$st")" != true ] || echo "pve-vm: warning: stdout was truncated by the API" >&2
  [ "$(jq -r '.data["err-truncated"] // false' <<<"$st")" != true ] || echo "pve-vm: warning: stderr was truncated by the API" >&2
  rc=$(jq -r '.data.exitcode // 1' <<<"$st")
  # シェルの終了コードは 0-255 のみ。範囲外は 256 の倍数などで成功に化けないよう 1 にする
  if ! [[ "$rc" =~ ^[0-9]{1,3}$ ]] || [ "$rc" -gt 255 ]; then
    echo "pve-vm: guest exit code $rc" >&2
    return 1
  fi
  return "$rc"
}

PUT_MAX=32768 # file-write の content 上限は約 60 KiB。base64 化 (4/3 倍) を見込んだ値で、追記 API が無いので分割しない

cmd_put() {
  local id=${1:-} local_path=${2:-} remote=${3:-} size
  [ -n "$local_path" ] && [ -n "$remote" ] || die "put: usage: put VMID LOCAL REMOTE"
  guard "$id" >/dev/null
  [ -f "$local_path" ] || die "put: no such file: $local_path"
  size=$(stat -c %s "$local_path")
  [ "$size" -le "$PUT_MAX" ] || die "put: $size bytes > $PUT_MAX; serve it over HTTP from the host and download it with exec (see SKILL.md)"
  # 本文は 0600 の一時ファイル経由で curl に渡す (読めない場合は空の content を送らないよう先に失敗させる)
  PUT_TMP=$(mktemp)
  trap 'rm -f "$PUT_TMP"' EXIT # EXIT 時に参照するためグローバル変数
  base64 -w0 "$local_path" >"$PUT_TMP" || die "put: cannot read $local_path"
  mut POST "/nodes/$NODE/qemu/$id/agent/file-write" --data-urlencode "file=$remote" \
    --data-urlencode "content@$PUT_TMP" --data-urlencode "encode=0" >/dev/null
}

# ゲストのファイルを local_path に書く。ファイルが無い場合は API エラーで失敗する
fetch_remote() {
  local id=$1 remote=$2 local_path=$3 out
  # wait-file はサブシェルの条件文脈で呼ぶため set -e が効かない。API の失敗は明示的に検出する
  out=$(api GET "/nodes/$NODE/qemu/$id/agent/file-read?file=$(jq -rn --arg f "$remote" '$f|@uri')") || die "cannot read $remote on VM $id"
  [ "$(jq -r '.data.truncated // 0' <<<"$out")" != 1 ] || echo "pve-vm: warning: file was truncated by the API" >&2
  # file-read は各バイトを Latin-1 文字として UTF-8 の JSON 文字列に載せて返すので、元のバイト列に戻す (全文字が U+00FF 以下のとき可逆)
  jq -j '.data.content // ""' <<<"$out" >"$local_path.tmp.$$" || { rm -f "$local_path.tmp.$$"; die "get: unexpected response"; }
  if iconv -f UTF-8 -t ISO-8859-1 <"$local_path.tmp.$$" >"$local_path" 2>/dev/null; then
    rm -f "$local_path.tmp.$$"
  else
    echo "pve-vm: warning: content is not Latin-1; wrote the API text as UTF-8" >&2
    mv "$local_path.tmp.$$" "$local_path"
  fi
}

cmd_get() {
  local id=${1:-} remote=${2:-} local_path=${3:-}
  [ -n "$remote" ] && [ -n "$local_path" ] || die "get: usage: get VMID REMOTE LOCAL"
  guard "$id" >/dev/null
  fetch_remote "$id" "$remote" "$local_path"
}

# token は PVE_RUN_TOKEN (テスト用の固定値) か、ランダムな 16 桁の 16 進数。ゲストのパスに入るので検証してから使う
cmd_run_detached() {
  local id=${1:-} gui=0 cmd token script log done_f user tmp
  shift || true
  if [ "${1:-}" = --gui ]; then gui=1; shift; fi
  [ "${1:-}" = -- ] || die "run-detached: usage: run-detached VMID [--gui] -- COMMAND..."
  shift
  [ $# -gt 0 ] || die "run-detached: no command given"
  # COMMAND は空白で連結し、PowerShell コードとしてスクリプトファイルにだけ書く (ホスト側のシェルでは評価しない)
  cmd="$*"
  # ヒアドキュメントを閉じる行 ('@) があると本文が途中で終わるため拒否する
  if [[ $'\n'"$cmd" == *$'\n'"'@"* ]]; then die "run-detached: a command line must not start with '@"; fi
  guard "$id" >/dev/null
  token=${PVE_RUN_TOKEN:-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')}
  [[ "$token" =~ ^[A-Za-z0-9]{8,32}$ ]] || die "run-detached: invalid token '$token'"
  if [ "$gui" = 1 ]; then
    user=${PVE_VERIFY_WIN_USER:-}
    [ -n "$user" ] || user=$(getenv PVE_VERIFY_WIN_USER)
    [ -n "$user" ] || die "run-detached: --gui needs PVE_VERIFY_WIN_USER in $ENV_FILE"
    [[ "$user" =~ ^[A-Za-z0-9._@\\-]+$ ]] || die "run-detached: PVE_VERIFY_WIN_USER has invalid characters"
  fi
  script="C:\\Windows\\Temp\\pve-run-$token.ps1"
  log="C:\\Windows\\Temp\\pve-run-$token.log"
  done_f="C:\\Windows\\Temp\\pve-run-$token.done"
  tmp=$(mktemp)
  # PowerShell 5.1 は BOM の無いスクリプトを ANSI として読むので、UTF-8 BOM を付ける
  {
    printf '\357\273\277'
    # shellcheck disable=SC2016 # PowerShell の変数をそのまま書く
    printf '%s\n' '$rc = 0' 'try {' "Invoke-Expression @'" "$cmd" "'@ *> '$log'" 'if ($LASTEXITCODE) { $rc = $LASTEXITCODE }' \
      "} catch { \$_ | Out-File -FilePath '$log' -Append -Encoding utf8; \$rc = 1 }" \
      "Set-Content -Path '$done_f' -Value \$rc -Encoding ascii"
  } >"$tmp"
  # put は EXIT の trap を使うので、一時ファイルを確実に消せるようサブシェルで実行する
  if ! ( cmd_put "$id" "$tmp" "$script" ); then
    rm -f "$tmp"
    die "run-detached: could not write $script to VM $id"
  fi
  rm -f "$tmp"
  if [ "$gui" = 1 ]; then
    cmd_exec "$id" -- schtasks /create /tn "pve-run-$token" \
      /tr "powershell -NoProfile -ExecutionPolicy Bypass -File $script" /sc once /st 00:00 /it /ru "$user" /f >/dev/null ||
      die "run-detached: schtasks /create failed"
    cmd_exec "$id" -- schtasks /run /tn "pve-run-$token" >/dev/null || die "run-detached: schtasks /run failed"
  else
    cmd_exec "$id" -- powershell -NoProfile -Command \
      "Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','$script'" >/dev/null ||
      die "run-detached: Start-Process failed"
  fi
  echo "token=$token"
  echo "log=$log"
  echo "done=$done_f"
}

cmd_wait_file() {
  local id=${1:-} remote=${2:-} timeout=300 deadline tmp
  [ -n "$remote" ] || die "wait-file: usage: wait-file VMID PATH [--timeout S]"
  shift 2
  if [ "${1:-}" = --timeout ]; then
    timeout=${2:-}
    is_num "$timeout" || die "wait-file: --timeout needs seconds"
    shift 2
  fi
  [ $# -eq 0 ] || die "wait-file: unknown argument '$1'"
  guard "$id" >/dev/null
  tmp=$(mktemp)
  # shellcheck disable=SC2064
  trap "rm -f '$tmp'" EXIT # local の $tmp は EXIT 時に参照できないため、設定時に展開する
  deadline=$(($(date +%s) + timeout))
  # ファイルがまだ無い間の API エラーは待ち続けるので、サブシェルで失敗を吸収する
  until ( fetch_remote "$id" "$remote" "$tmp" ) 2>/dev/null; do
    [ "$(date +%s)" -lt "$deadline" ] || die "wait-file: $remote did not appear within ${timeout}s"
    sleep "$POLL"
  done
  cat "$tmp"
}

cmd_screenshot() {
  local id=${1:-} out=${2:-} venv="${PVE_VENV:-${TMPDIR:-/tmp}/pve-venv}"
  [ -n "$out" ] || die "screenshot: usage: screenshot VMID OUT.png"
  guard "$id" >/dev/null
  [ -x "$venv/bin/python" ] || die "screenshot: venv missing at $venv (see SKILL.md, VNC prerequisites)"
  [ "$DRY" != 1 ] || { echo "DRY-RUN: pve-vnc.py $NODE $id $out key shift wait 3" >&2; return 0; }
  "$venv/bin/python" "$HERE/pve-vnc.py" "$NODE" "$id" "$out" key shift wait 3
}

cmd_sweep() {
  local older="" destroy=0 id cfg created age now line list fail=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --older-than) [ $# -ge 2 ] || die "sweep: $1 needs a value"; older=$2; is_num "$older" || die "sweep: --older-than needs hours"; shift 2 ;;
      --destroy) destroy=1; shift ;;
      *) die "sweep: unknown option '$1'" ;;
    esac
  done
  need_node
  now=$(date +%s)
  # 一覧は先に変数へ取る (API 失敗を set -e で確実に検出するため)
  list=$(api GET "/cluster/resources?type=vm" | jq -r --argjson lo "$RANGE_MIN" --argjson hi "$RANGE_MAX" \
    '.data[] | select(.vmid >= $lo and .vmid <= $hi) | .vmid')
  while read -r id; do
    [ -n "$id" ] || continue
    if ! cfg=$(guard "$id" 2>&1); then
      # ガード拒否は対象外として黙ってスキップするが、config 取得失敗は通知する
      case "$cfg" in *"cannot read config"*) echo "pve-vm: sweep: ${cfg#pve-vm: }" >&2; fail=1 ;; esac
      continue
    fi
    created=$(jq -r '[(.data.tags // "") | splits("[;, ]") | select(startswith("vmv-created-")) | ltrimstr("vmv-created-")] | first // ""' <<<"$cfg")
    if is_num "$created"; then age=$(((now - created) / 3600)); else age=unknown; fi
    line="$id $(jq -r '.data.name' <<<"$cfg") age_hours=$age"
    # 作成時刻が不明な VM は --older-than では消さない
    if [ -n "$older" ] && { [ "$age" = unknown ] || [ "$age" -lt "$older" ]; }; then
      echo "keep    $line"
      continue
    fi
    if [ "$destroy" = 1 ]; then
      echo "destroy $line"
      # 1 台の失敗で残りの掃除を止めない
      ( cmd_destroy "$id" ) || { echo "destroy failed: $id" >&2; fail=1; }
    else
      echo "found   $line"
    fi
  done <<<"$list"
  exit "$fail"
}

while [ "${1:-}" = --dry-run ]; do
  DRY=1
  shift
done
sub=${1:-}
[ $# -eq 0 ] || shift
# サブコマンドの後ろの --dry-run も有効にする (exec の -- 以降はゲスト側の引数なので除く)
rest=()
seen_sep=0
for a in "$@"; do
  [ "$a" != -- ] || seen_sep=1
  if [ "$seen_sep" = 0 ] && [ "$a" = --dry-run ]; then DRY=1; else rest+=("$a"); fi
done
set -- "${rest[@]+"${rest[@]}"}"
case "$sub" in
  nextid) cmd_nextid "$@" ;;
  clone) cmd_clone "$@" ;;
  to-template) cmd_to_template "$@" ;;
  set-resources) cmd_set_resources "$@" ;;
  snapshot) cmd_snapshot "$@" ;;
  rollback) cmd_rollback "$@" ;;
  start) cmd_start "$@" ;;
  stop) cmd_stop "$@" ;;
  destroy) cmd_destroy "$@" ;;
  wait-task) cmd_wait_task "$@" ;;
  wait-agent) cmd_wait_agent "$@" ;;
  ip) cmd_ip "$@" ;;
  exec) cmd_exec "$@" ;;
  put) cmd_put "$@" ;;
  get) cmd_get "$@" ;;
  run-detached) cmd_run_detached "$@" ;;
  wait-file) cmd_wait_file "$@" ;;
  screenshot) cmd_screenshot "$@" ;;
  sweep) cmd_sweep "$@" ;;
  -h | --help) usage ;;
  *)
    usage
    exit 2
    ;;
esac

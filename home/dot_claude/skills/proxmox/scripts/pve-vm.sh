#!/usr/bin/env bash
# 使い捨て検証 VM の作成・操作・破棄。転送は pve-api.sh に任せ、安全策 (VMID 範囲・タグ・名前) をここで強制する。
# 設定は ~/.env から grep で読む (source はしない)。
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
API="${PVE_API_SCRIPT:-$HERE/pve-api.sh}"
ENV_FILE="${PVE_ENV_FILE:-$HOME/.env}"
POLL="${PVE_VM_POLL:-2}"

RANGE_MIN=9001
RANGE_MAX=9099
TEMPLATE_ID=9000 # テンプレート専用の予約 VMID (範囲は 9000..9000)
TAG=vm-verify
PREFIX=vmv-
MIN_FREE_MB=1024 # 起動後もホストに残すメモリ
DEFAULT_MEM=2048
DEFAULT_CORES=2
MAX_CORES=4
MAX_MEM=4096
DRY=0

usage() {
  cat >&2 <<'USAGE'
Usage: bash pve-vm.sh [--dry-run] SUBCOMMAND ...
  nextid                                  free VMID in 9001-9099
  clone [TEMPLATE_VMID] [--name N] [--mem MB] [--cores N]   full clone (about 5-8 min); prints the new VMID; --mem 512-4096, default 2048
  start VMID | stop VMID | destroy VMID
  wait-task UPID [TIMEOUT]
  wait-agent VMID [TIMEOUT]               wait for the guest agent (default 300 s)
  ip VMID                                 first non-loopback, non-link-local IPv4
  exec VMID [--timeout S] -- CMD ARGS...  guest agent exec; exit codes 1-255 propagate, larger ones are reported on stderr and exit 1
  put VMID LOCAL REMOTE                   small files only (max 32 KiB)
  get VMID REMOTE LOCAL
  screenshot VMID OUT.png                 VNC screenshot (needs the pve-vnc.py venv)
  sweep [--older-than HOURS] [--destroy]  list (or destroy) leftover throwaway VMs
--dry-run (before or after the subcommand; after -- in exec it is a guest argument): GET requests (guards, lookups) still run; mutating calls are only printed to stderr.
Config in ~/.env: PVE_NODE, PVE_VERIFY_STORAGE, PVE_VERIFY_BRIDGE (vmbr0), PVE_VERIFY_TEMPLATE_VMID (9000).
Safety: every VMID must be 9001-9099, tagged vm-verify, named vmv-*; the template must be 9000 with template=1.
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

cfg_get() { api GET "/nodes/$NODE/qemu/$1/config"; }

# 全 VMID 付きサブコマンドの共通ガード: 範囲 + タグ + 名前 + テンプレートでないこと。通れば VM の config JSON を stdout に出す
guard() {
  local id=$1 cfg name tags
  need_node
  in_range "$id" || die "refusing VMID '$id': outside the reserved range $RANGE_MIN-$RANGE_MAX"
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
  [ "$id" = "$TEMPLATE_ID" ] || die "refusing template '$id': only VMID $TEMPLATE_ID is reserved for the template"
  cfg=$(cfg_get "$id" 2>/dev/null) || die "cannot read config of template $id (not built yet? see references/windows-template.md)"
  [ "$(jq -r '.data.template // 0' <<<"$cfg")" = 1 ] || die "refusing VM $id: not a template (template=1 missing)"
  name=$(jq -r '.data.name // ""' <<<"$cfg")
  [[ "$name" == "$PREFIX"* ]] || die "refusing template $id: name '$name' does not start with '$PREFIX'"
  jq -e --arg t "$TAG" '[(.data.tags // "") | splits("[;, ]")] | index($t)' <<<"$cfg" >/dev/null ||
    die "refusing template $id: missing tag '$TAG'"
}

cmd_nextid() {
  need_node
  local used id
  used=$(api GET "/cluster/resources?type=vm" | jq -r '.data[].vmid')
  for ((id = RANGE_MIN; id <= RANGE_MAX; id++)); do
    if ! grep -qx "$id" <<<"$used"; then
      echo "$id"
      return 0
    fi
  done
  die "no free VMID in $RANGE_MIN-$RANGE_MAX (run: sweep)"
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
  is_num "$mem" && [ "$mem" -ge 512 ] && [ "$mem" -le "$MAX_MEM" ] || die "clone: --mem must be 512-$MAX_MEM (MB)"
  is_num "$cores" && [ "$cores" -ge 1 ] && [ "$cores" -le "$MAX_CORES" ] || die "clone: --cores must be 1-$MAX_CORES"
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

cmd_start() {
  local id=${1:-} cfg mem free
  cfg=$(guard "$id")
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
    [ "$(date +%s)" -lt "$deadline" ] || die "guest agent of VM $id did not respond within ${timeout}s (last error: $err)"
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

cmd_get() {
  local id=${1:-} remote=${2:-} local_path=${3:-} out
  [ -n "$remote" ] && [ -n "$local_path" ] || die "get: usage: get VMID REMOTE LOCAL"
  guard "$id" >/dev/null
  out=$(api GET "/nodes/$NODE/qemu/$id/agent/file-read?file=$(jq -rn --arg f "$remote" '$f|@uri')")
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
  nextid) cmd_nextid ;;
  clone) cmd_clone "$@" ;;
  start) cmd_start "$@" ;;
  stop) cmd_stop "$@" ;;
  destroy) cmd_destroy "$@" ;;
  wait-task) cmd_wait_task "$@" ;;
  wait-agent) cmd_wait_agent "$@" ;;
  ip) cmd_ip "$@" ;;
  exec) cmd_exec "$@" ;;
  put) cmd_put "$@" ;;
  get) cmd_get "$@" ;;
  screenshot) cmd_screenshot "$@" ;;
  sweep) cmd_sweep "$@" ;;
  -h | --help) usage ;;
  *)
    usage
    exit 2
    ;;
esac

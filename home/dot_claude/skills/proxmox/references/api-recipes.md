# Raw API recipes behind pve-vm.sh

All calls go through `bash "${CLAUDE_SKILL_DIR}/scripts/pve-api.sh" METHOD PATH [curl args]`. `<node>` is `PVE_NODE`. Prefer `pve-vm.sh`: it adds the guards (VM area 9100-9199, template area 9000-9099, tag `vm-verify`, name `vmv-*`) that raw calls do not have. Never use raw calls to create or delete VMs, except the template build in `windows-template.md`.

| Subcommand | Calls |
|---|---|
| `nextid` | `GET /cluster/resources?type=vm`, then the lowest free VMID in the VM area 9100-9199, or in the template area 9000-9099 with `--template` (never `/cluster/nextid`) |
| guard | `GET /nodes/<node>/qemu/<vmid>/config`: `name` starts with `vmv-`, `tags` contains `vm-verify`, `template` is not 1 |
| `clone` | `POST /nodes/<node>/qemu/<template>/clone` (a template in the template area, default `PVE_VERIFY_TEMPLATE_VMID`) with `newid`, `name=vmv-<id>`, `full=1`, `storage=<PVE_VERIFY_STORAGE>`; wait on the UPID; then `PUT /nodes/<node>/qemu/<newid>/config` (synchronous; the POST variant is async and returns a UPID) with `tags=vm-verify;vmv-created-<epoch>`, `memory`, `cores`, and `net0` with `bridge=` rewritten |
| `to-template` | `GET .../status/current` (must be `stopped`); `POST /nodes/<node>/qemu/<vmid>/clone` into a free template-area VMID with `name`, `full=1`, `storage=`; `PUT .../<newid>/config` with `tags=vm-verify;vmv-template`; `POST .../<newid>/template`; wait on each UPID; on failure the new VM is deleted |
| `set-resources` | `PUT /nodes/<node>/qemu/<vmid>/config` with `memory` and/or `cores` |
| `snapshot` / `rollback` | `POST .../qemu/<vmid>/snapshot` with `snapname=<NAME>`; `POST .../qemu/<vmid>/snapshot/<NAME>/rollback`; wait on the UPID |
| `run-detached` | `POST .../agent/file-write` of `C:\Windows\Temp\pve-run-<token>.ps1`, then `agent/exec` of `powershell ... Start-Process powershell -WindowStyle Hidden ...` (or `schtasks /create ... /it` + `/run` with `--gui`) |
| `wait-file` | `GET .../agent/file-read?file=<path>` repeatedly until it succeeds or the timeout passes |
| `wait-task` | `GET /nodes/<node>/tasks/<UPID>/status` until `status` is `stopped`; `exitstatus` must be `OK` |
| `start` | `GET /cluster/resources?type=vm` and the config of each other running VM (same `hostpci` device check), `GET /nodes/<node>/status` (`memory.available` bytes, `memory.free` only if the field is absent), then `POST /nodes/<node>/qemu/<vmid>/status/start` |
| `stop` | `POST /nodes/<node>/qemu/<vmid>/status/stop` |
| `wait-agent` | `POST /nodes/<node>/qemu/<vmid>/agent/ping` until it succeeds |
| `ip` | `GET .../agent/network-get-interfaces`: first IPv4 in `data.result[]."ip-addresses"[]` that is not 127.x or 169.254.x |
| `exec` | `POST .../agent/exec` with one `--data-urlencode "command=<arg>"` per argv element; returns `data.pid`; poll `GET .../agent/exec-status?pid=<pid>` until `exited` is 1; read `out-data`, `err-data`, `exitcode`; exit codes 1-255 propagate, anything else is reported on stderr and exits 1 |
| `put` | `POST .../agent/file-write` with `file=<path>`, `content=<base64>`, `encode=0` |
| `get` | `GET .../agent/file-read?file=<urlencoded path>`; the file is in `data.content`, which holds each byte as a Latin-1 character, so the script converts it back with `iconv -f UTF-8 -t ISO-8859-1` |
| `screenshot` | `pve-vnc.py <node> <vmid> out.png key shift wait 3` (VNC, see SKILL.md) |
| `destroy` | `POST .../status/stop` if running, then `DELETE /nodes/<node>/qemu/<vmid>?purge=1&destroy-unreferenced-disks=1`; wait on each UPID |
| `sweep` | `GET /cluster/resources?type=vm`, filter VMID 9100-9199 (the template area is never listed), guard each, age from the `vmv-created-<epoch>` tag |

Notes:

- `file-write` accepts roughly 60 KiB of content per call and has no append mode, so `put` refuses files over 32 KiB. For larger files use HTTP from the host and download inside the guest. `encode=0` (content already base64) and the `file-read` behavior above were verified against a live Windows 11 guest with text files. A missing file makes `file-read` fail with HTTP 596. `exec-status` output is the guest code page (CP932 on a Japanese guest) labeled as UTF-8; decode with `iconv -f utf-8 -t latin1 | iconv -f cp932 -t utf-8`. A full clone of the 64 GiB template takes about 5-8 minutes.
- Mutating calls under `--dry-run` (the flag works before or after the subcommand; after `--` in `exec` it is a guest argument) are printed to stderr and not sent; `content=` and `command=` values are replaced by their length. GET calls used for guards still run.
- Known limitation: only the PVE login ticket/cookie appears in the `curl` argv (a local process listing can see it while the call runs; this is how `pve-api.sh` forwards arguments; `put` content goes through a mode-0600 temp file via `--data-urlencode content@file`). Use this on a single-user machine only.
- A `clone` interrupted mid-way (Ctrl-C, killed shell) can leave a VMID in the VM area. Recover with `pve-vm.sh sweep` (`sweep --destroy` once the VM is yours to remove). Tags are copied from the template, so the leftover usually passes the guard; if the guard refuses, report it to the user instead of using a raw API delete.

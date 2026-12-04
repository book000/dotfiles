# Building the Windows 11 throwaway template (one time)

Building a template is a one-time action. It consumes host CPU, RAM, and disk for the duration of the install, so it needs explicit user approval before starting. Do not start it on your own initiative.

VMIDs are split into two areas: templates live in the template area `9000-9099`, throwaway VMs and template builds live in the VM area `9100-9199`. The template is therefore built as an ordinary VM in the VM area (`pve-vm.sh nextid` gives a free VMID) and then converted with `pve-vm.sh to-template <vmid> --name vmv-template-win11`, which full-clones it into a free template-area VMID (`9000` when free) with tags `vm-verify;vmv-template`. Result: a template named `vmv-template-win11` with 2048 MiB RAM, 2 cores and a 64 GiB disk on `PVE_VERIFY_STORAGE`. Throwaway VMs are full clones of it (`pve-vm.sh clone [TEMPLATE_VMID]`; the default source is `PVE_VERIFY_TEMPLATE_VMID`, default `9000`).

Verified on Proxmox VE 9.2 with `Win11_25H2_Japanese_x64.iso` (Windows 11 Pro, build 26200) and virtio-win 0.1.285. A real build took about 87 minutes from first boot to a responding guest agent at 2048 MiB (roughly 25 minutes of Setup file copy and install, 30 minutes of offline servicing at 0 to 94%, then about 30 minutes of specialize and OOBE including downloading updates over the network). Plan for 90 minutes.

## Prerequisites

- Memory headroom on the host. Use `memory.available` from `GET /nodes/<node>/status`, not `memory.free` (free excludes reclaimable cache and is much too low on a host that has been up for a while). Start only if `available` minus the VM memory is at least 2 GiB, and abort (stop the build VM) if `available` drops under 1.5 GiB or swap use grows past 256 MiB during the install.
- A directory storage with images content for the disks (`PVE_VERIFY_STORAGE`), not the small `local-lvm`. The EFI and TPM disks can live there too.
- On an ISO storage: a Windows 11 multi-edition ISO and `virtio-win.iso`. Find the exact volume names with `GET /nodes/<node>/storage/<iso-storage>/content?content=iso`.
- A tool that can write an ISO: `xorriso`, `genisoimage` or `mkisofs`. If none is installed and there is no sudo, `pip install pycdlib` into a venv works (pure Python; the helper below uses it).
- The VNC venv from SKILL.md (`pve-vnc.py`) to watch the install.

## autounattend ISO

Two files at the ISO root: `autounattend.xml` and `vmv-setup.ps1`. Setup finds `autounattend.xml` on any attached removable drive. Generate the ISO locally with the real password substituted, upload it with a name starting `vmv-`, and delete both the local copy and the uploaded volume when the build is done.

Credentials: generate a random password and append `PVE_VERIFY_WIN_USER` / `PVE_VERIFY_WIN_PASSWORD` to `~/.env` (do not touch other lines, never echo the value). The build helper reads them from there; the XML below uses placeholders. The password must reach the ISO builder through an environment variable that Python reads itself (`os.environ`), never through argv, and it must be XML-escaped (`xml.sax.saxutils.escape`) before it is substituted into `autounattend.xml`. Build the ISO inside a `mktemp -d` directory, `chmod 600` the ISO, and delete it also on interruption (`trap 'rm -rf "$dir"' EXIT INT TERM`).

Minimal pycdlib builder (run it with the venv's python; adjust the paths):

```python
import io, pycdlib
iso = pycdlib.PyCdlib(); iso.new(interchange_level=3, joliet=3, vol_ident='VMVAU')
for iso_name, joliet_name, data in (('AUTOUNAT.XML;1', 'autounattend.xml', xml_bytes), ('VMVSETUP.PS1;1', 'vmv-setup.ps1', ps1_bytes)):
    iso.add_fp(io.BytesIO(data), len(data), '/' + iso_name, joliet_path='/' + joliet_name)
iso.write('vmv-autounattend.iso'); iso.close()
```

Upload: `pve-api.sh POST /nodes/<node>/storage/<iso-storage>/upload -F content=iso -F filename=@vmv-autounattend.iso`. Delete later: `pve-api.sh DELETE "/nodes/<node>/storage/<iso-storage>/content/<iso-storage>:iso/vmv-autounattend.iso"`.

### autounattend.xml (working)

Replace `<USER>` and `<PASSWORD_PLACEHOLDER>`. Notes on what each part is for:

- `LabConfig` `RunSynchronous` in windowsPE bypasses the 4 GiB RAM check (verified: Setup ran with 2048 MiB). The other three bypass keys are harmless with TPM2 + OVMF present.
- The `DriverPaths` list every plausible drive letter because WinPE assigns letters by enumeration. Verified letters: in WinPE the virtio-win ISO is `D:`; after install the CD-ROMs are `D:` virtio-win, `E:` Windows ISO and `F:` autounattend ISO (with `ide0` = virtio-win, `ide2` = Windows, `ide3` = autounattend). Nonexistent paths are ignored. The SCSI disk and the NIC are visible to Setup only through these drivers.
- The Windows ISO has several editions: `InstallFrom` selects `Windows 11 Pro` by name and the generic Pro install key `VK7JG-NPHTM-C97JM-9MPGT-3V66T` (a public install key, not an activation) avoids the edition prompt. The VM stays unactivated, which is fine for throwaway use.
- `FirstLogonCommands` finds the drive that holds `vmv-setup.ps1` instead of hard-coding a letter.

```xml
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="windowsPE">
    <component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <SetupUILanguage><UILanguage>ja-JP</UILanguage></SetupUILanguage>
      <InputLocale>0411:00000411</InputLocale>
      <SystemLocale>ja-JP</SystemLocale>
      <UILanguage>ja-JP</UILanguage>
      <UserLocale>ja-JP</UserLocale>
    </component>
    <component name="Microsoft-Windows-PnpCustomizationsWinPE" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <DriverPaths>
        <PathAndCredentials wcm:action="add" wcm:keyValue="1"><Path>D:\vioscsi\w11\amd64</Path></PathAndCredentials>
        <PathAndCredentials wcm:action="add" wcm:keyValue="2"><Path>E:\vioscsi\w11\amd64</Path></PathAndCredentials>
        <PathAndCredentials wcm:action="add" wcm:keyValue="3"><Path>F:\vioscsi\w11\amd64</Path></PathAndCredentials>
        <PathAndCredentials wcm:action="add" wcm:keyValue="4"><Path>G:\vioscsi\w11\amd64</Path></PathAndCredentials>
        <PathAndCredentials wcm:action="add" wcm:keyValue="5"><Path>D:\NetKVM\w11\amd64</Path></PathAndCredentials>
        <PathAndCredentials wcm:action="add" wcm:keyValue="6"><Path>E:\NetKVM\w11\amd64</Path></PathAndCredentials>
        <PathAndCredentials wcm:action="add" wcm:keyValue="7"><Path>F:\NetKVM\w11\amd64</Path></PathAndCredentials>
        <PathAndCredentials wcm:action="add" wcm:keyValue="8"><Path>G:\NetKVM\w11\amd64</Path></PathAndCredentials>
      </DriverPaths>
    </component>
    <component name="Microsoft-Windows-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <RunSynchronous>
        <RunSynchronousCommand wcm:action="add"><Order>1</Order><Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassRAMCheck /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add"><Order>2</Order><Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassStorageCheck /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add"><Order>3</Order><Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassTPMCheck /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add"><Order>4</Order><Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassSecureBootCheck /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
      </RunSynchronous>
      <DiskConfiguration>
        <Disk wcm:action="add">
          <DiskID>0</DiskID>
          <WillWipeDisk>true</WillWipeDisk>
          <CreatePartitions>
            <CreatePartition wcm:action="add"><Order>1</Order><Type>EFI</Type><Size>100</Size></CreatePartition>
            <CreatePartition wcm:action="add"><Order>2</Order><Type>MSR</Type><Size>16</Size></CreatePartition>
            <CreatePartition wcm:action="add"><Order>3</Order><Type>Primary</Type><Extend>true</Extend></CreatePartition>
          </CreatePartitions>
          <ModifyPartitions>
            <ModifyPartition wcm:action="add"><Order>1</Order><PartitionID>1</PartitionID><Format>FAT32</Format><Label>EFI</Label></ModifyPartition>
            <ModifyPartition wcm:action="add"><Order>2</Order><PartitionID>2</PartitionID></ModifyPartition>
            <ModifyPartition wcm:action="add"><Order>3</Order><PartitionID>3</PartitionID><Format>NTFS</Format><Label>Windows</Label><Letter>C</Letter></ModifyPartition>
          </ModifyPartitions>
        </Disk>
      </DiskConfiguration>
      <ImageInstall><OSImage>
        <InstallFrom><MetaData wcm:action="add"><Key>/IMAGE/NAME</Key><Value>Windows 11 Pro</Value></MetaData></InstallFrom>
        <InstallTo><DiskID>0</DiskID><PartitionID>3</PartitionID></InstallTo>
      </OSImage></ImageInstall>
      <UserData>
        <AcceptEula>true</AcceptEula>
        <ProductKey><Key>VK7JG-NPHTM-C97JM-9MPGT-3V66T</Key></ProductKey>
      </UserData>
    </component>
  </settings>
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <ComputerName>vmv-win11</ComputerName>
      <TimeZone>Tokyo Standard Time</TimeZone>
    </component>
    <component name="Microsoft-Windows-Deployment" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <RunSynchronous>
        <RunSynchronousCommand wcm:action="add"><Order>1</Order><Path>reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE /v BypassNRO /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
      </RunSynchronous>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <InputLocale>0411:00000411</InputLocale>
      <SystemLocale>ja-JP</SystemLocale>
      <UILanguage>ja-JP</UILanguage>
      <UserLocale>ja-JP</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <TimeZone>Tokyo Standard Time</TimeZone>
      <OOBE>
        <HideEULAPage>true</HideEULAPage>
        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
        <HideLocalAccountScreen>true</HideLocalAccountScreen>
        <ProtectYourPC>3</ProtectYourPC>
      </OOBE>
      <UserAccounts>
        <LocalAccounts>
          <LocalAccount wcm:action="add">
            <Name><USER></Name>
            <Group>Administrators</Group>
            <Password><Value><PASSWORD_PLACEHOLDER></Value><PlainText>true</PlainText></Password>
          </LocalAccount>
        </LocalAccounts>
      </UserAccounts>
      <AutoLogon>
        <Enabled>true</Enabled>
        <Username><USER></Username>
        <Password><Value><PASSWORD_PLACEHOLDER></Value><PlainText>true</PlainText></Password>
        <LogonCount>999999</LogonCount>
      </AutoLogon>
      <FirstLogonCommands>
        <SynchronousCommand wcm:action="add">
          <Order>1</Order>
          <CommandLine>powershell -NoProfile -ExecutionPolicy Bypass -Command "foreach($d in 'D','E','F','G','H'){ if(Test-Path ${d}:\vmv-setup.ps1){ &amp; ${d}:\vmv-setup.ps1; break } }"</CommandLine>
        </SynchronousCommand>
      </FirstLogonCommands>
    </component>
  </settings>
</unattend>
```

### vmv-setup.ps1 (working)

The full `virtio-win-gt-x64.msi` installs the vioserial driver that the guest agent needs; the agent MSI alone is not enough. The registry lines disable the lock screen, the screen lock and UAC prompts; `EnableLUA=0` takes effect at the next boot (the template is rebooted several times before use).

```powershell
Start-Transcript -Path C:\vmv-setup.log -Force
$vd = $null
foreach ($d in 'D','E','F','G','H') { if (Test-Path "${d}:\virtio-win-gt-x64.msi") { $vd = "${d}:"; break } }
if ($vd) {
  Start-Process msiexec -Wait -ArgumentList "/i $vd\virtio-win-gt-x64.msi /qn /norestart"
  Start-Process msiexec -Wait -ArgumentList "/i $vd\guest-agent\qemu-ga-x86_64.msi /qn /norestart"
} else { Write-Output 'virtio ISO not found' }
powercfg /h off
powercfg /change standby-timeout-ac 0
powercfg /change monitor-timeout-ac 0
powercfg /change disk-timeout-ac 0
reg add HKLM\SOFTWARE\Policies\Microsoft\Windows\Personalization /v NoLockScreen /t REG_DWORD /d 1 /f
reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System /v ConsentPromptBehaviorAdmin /t REG_DWORD /d 0 /f
reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System /v EnableLUA /t REG_DWORD /d 0 /f
reg add HKLM\SOFTWARE\Policies\Microsoft\Windows\System /v DisableLockWorkstation /t REG_DWORD /d 1 /f
reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System /v InactivityTimeoutSecs /t REG_DWORD /d 0 /f
Set-Service qemu-ga -StartupType Automatic -ErrorAction SilentlyContinue
Start-Service qemu-ga -ErrorAction SilentlyContinue
Stop-Transcript
```

OpenSSH is not installed (not needed: everything goes through the guest agent).

## Create the VM

Equivalent of `qm create`: `POST /nodes/<node>/qemu` through `pve-api.sh` (a manual one-time step, not a `pve-vm.sh` subcommand; guards do not apply, so take the VMID from `pve-vm.sh nextid` and double-check that it is inside 9100-9199 and unused). Each line is one `--data-urlencode`.

```text
vmid=<VMID from pve-vm.sh nextid>
name=vmv-build-win11
tags=vm-verify
ostype=win11
machine=q35
bios=ovmf
cpu=host
cores=2
memory=2048
agent=1
scsihw=virtio-scsi-single
scsi0=<PVE_VERIFY_STORAGE>:64,discard=on,iothread=1
efidisk0=<PVE_VERIFY_STORAGE>:1,efitype=4m,pre-enrolled-keys=1
tpmstate0=<PVE_VERIFY_STORAGE>:1,version=v2.0
net0=virtio,bridge=vmbr0
ide2=<iso-storage>:iso/<windows11>.iso,media=cdrom
ide0=<iso-storage>:iso/virtio-win.iso,media=cdrom
ide3=<iso-storage>:iso/vmv-autounattend.iso,media=cdrom
boot=order=ide2;scsi0
vga=std
```

Wait for the returned UPID with `pve-vm.sh wait-task <UPID>` (it only checks task status, so it is safe to use here). Then `POST /nodes/<node>/qemu/<vmid>/status/start`.

## Install

1. Right after the start the OVMF boot menu may appear (the first VNC `key` presses land on it): press `enter` on the first entry (`UEFI QEMU DVD-ROM QM00003` was the Windows ISO). Windows Setup then shows "Press any key to boot from CD" only briefly; sending `space` a few times is enough. Do not press `space` once Setup has started: on the Setup progress screen it activates the focused Cancel button and a "really quit?" dialog appears (answer `enter`, the default is No).
2. After the first reboot the machine continued from the disk without further input (it did not drop back into the installer). No further keys were needed: the remaining phases are Setup file copy, "installing 0%..100%" offline servicing, specialize, OOBE with a short "why did the PC restart" screen (press `enter` once if it stays), update check, and the auto-logon. One "PC restarted because of a problem" page during OOBE was harmless.
3. The guest agent answers (`agent/ping`) only after the first logon script finished the virtio MSI. `agent/ping` returns HTTP 500 `QEMU guest agent is not running` until then.
4. Monitor `memory.available` and swap on the node while it runs. At 2048 MiB the install did not touch swap and the node stayed above 8 GiB available.

## Verify, then shut down and convert

1. Through the API: `POST .../agent/ping`, `GET .../agent/get-osinfo` (reports `pretty-name` "Windows 10 Pro" on Windows 11 builds: version is `Microsoft Windows 11`, kernel-release `26200`), `POST .../agent/exec` with `cmd /c echo ok`, `GET .../agent/network-get-interfaces`. All four worked. `guest-exec` calls made in the first minutes after boot sometimes fail with HTTP 500 `got timeout`; retry after a few seconds.
2. `agent/exec` runs as SYSTEM. Its output is Shift-JIS bytes mislabeled as UTF-8: decode with `iconv -f utf-8 -t latin1 | iconv -f cp932 -t utf-8`. The logon user is visible through `GET .../agent/get-users`.
3. Interactive session test: `schtasks /create /tn t /tr "<cmd>" /sc once /st 00:00 /it /ru <user> /f` then `schtasks /run /tn t` works at 2048 MiB (the command ran as the auto-logon user and wrote the file). Over VNC, symbols such as backslash, colon and pipe can come out wrong on the Japanese keyboard layout: type only ASCII letters and digits there and do real work through `agent/exec`.
4. Shut the guest down (`POST .../status/shutdown`) and wait for `stopped` (about 1 to 2 minutes).
5. Detach the install media and fix the boot order in one call: `PUT /nodes/<node>/qemu/<vmid>/config` with `delete=ide0,ide2,ide3` and `boot=order=scsi0`. Confirm no `ide*` entry remains and that `name` and `tags` are intact.
6. Convert: with the build VM stopped, run `pve-vm.sh to-template <vmid> --name vmv-template-win11`. It prints the template VMID in `9000-9099`. The template is read-only; `pve-vm.sh clone` makes full clones into `PVE_VERIFY_STORAGE`. The build VM is kept: once the template is confirmed, `pve-vm.sh destroy <vmid>`. Then delete the uploaded `vmv-autounattend.iso` from the ISO storage and the local copy, which contains the password. The script never deletes a template: removing an old template is a manual action that needs the user's approval. Warning: `pve-vm.sh sweep --destroy` without `--older-than` also destroys in-progress build VMs (for example `vmv-build-*`) in the VM area, so use `--older-than` or promote the build with `to-template` first.

Security note: every clone shares the one known admin password and auto-logon with UAC off, and sits on `PVE_VERIFY_BRIDGE` (default `vmbr0`, normally the production bridge). For untrusted software, put the clones on an isolated bridge or VLAN, or add a Proxmox firewall rule that blocks them from the production network.

Sysprep is not used: clones get a new MAC from Proxmox and keep the same Windows identity, which is acceptable for short-lived lab VMs that are never joined to a domain.

A template cannot be edited in place. To refresh it, build a new VM in the VM area with this procedure (or `clone` the old template, change it, and `to-template` it again) and convert it into a new template-area VMID, then delete the old template by hand after the user approves.

## Agent resilience (delayed start and recovery)

Observed: after a reboot the QEMU guest agent sometimes did not start by itself. Run once in the template (before shutting it down), as an administrator:

```text
sc.exe config QEMU-GA start= delayed-auto
sc.exe failure QEMU-GA reset= 0 actions= restart/5000/restart/5000/restart/5000
```

The first makes the service start after the other automatic services; the second restarts it after each of the first three failures (5 s delay, counter never reset). Whether they cure the missing-agent symptom is unverified. Fallback when `pve-vm.sh wait-agent` times out: open the console (VNC `type`, IME off) and run `Start-Service QEMU-GA`.

## Windows Firewall dialog

An unsigned server binary started for the first time makes Windows show the "Allow access" firewall dialog on the interactive desktop, which blocks the test until someone clicks it (whether this also delays the command itself is unverified). Pre-create an inbound allow rule for each tool in the template instead, for example:

```text
netsh advfirewall firewall add rule name="vmv-mediamtx" dir=in action=allow program="C:\tools\mediamtx\mediamtx.exe" enable=yes profile=any
```

Use the real program path (or `protocol=TCP localport=<port>` for a port rule). Keep the rules inside the template so clones inherit them.

## Second template: toolchain and GPU passthrough

A toolchain template (for building and running native apps, optionally with a passed-through GPU) is a second template built the same way: clone the base template into the VM area, add the following, shut down, then `to-template` it with a distinct name such as `vmv-template-win11-dev`. Use it with `pve-vm.sh clone <its VMID>`.

Contents:

- MSYS2 UCRT64 with `git` installed (`pacman -S git`, needed by CMake `FetchContent`) and the compiler toolchain.
- A version-pinned FFmpeg build.
- MediaMTX (or the media server your app talks to), with an inbound firewall rule (see above).
- PowerShell 7.
- PATH entries for all of the above, set machine-wide so SYSTEM and the auto-logon user both see them.
- The agent delayed start and recovery settings (see above).

GPU passthrough notes:

- Add the device to the build or clone VM with a `hostpciN` entry. Setting `hostpci` through the API needs `root@pam`; whether the configured `PROXMOX_USER` is enough is unverified.
- Only one running VM can use a given `hostpci` device. `pve-vm.sh start` refuses to boot a VM when another running VM uses the same device (best-effort check, Proxmox decides finally), so stop the other VM first. Run one such VM at a time.
- The NVIDIA driver must be installed from the interactive session (for example `pve-vm.sh run-detached <vmid> --gui -- <installer> -s`, or by hand on the console), not as a silent installer started from the SYSTEM guest agent: such a run exited with code 9 once (cause unverified; interactive installation steps and the use of `root@pam` are unverified on this host).
- A VM with PCI passthrough cannot take a RAM snapshot; take `snapshot` only while it is stopped (unverified).

## Memory sizing (measured)

All runs used this template, 2 vCPU, `cpu=host`, Windows 11 Pro 25H2 build 26200.

| RAM | Result |
|---|---|
| 2048 MiB | Install completes with the LabConfig bypass. Boots to the auto-logon desktop in about 3.5 minutes (agent ping answers after about 45 s), guest agent exec works, and the interactive `schtasks /it` test completed (exit result 0, file written). Chosen as the template and clone default. |
| 1536 MiB | Boots and the agent answers (about 46 s), but the `schtasks /it` task stayed in the Running state with no `cmd.exe` process in the user session, in two separate boots (10 minutes after boot the second time). Guest showed about 280 MB free of 1.5 GB and about 320 pages/s of paging. Not usable. |
| 1024 MiB | Boots to the desktop and the agent answers (about 42 s), then `guest-exec` calls time out and the agent soon reports `not running`. Not usable. |

So 2048 MiB is the lowest tested value that passes the whole check (boot, agent, exec, interactive task). The clone memory can be raised up to 4096 with `--mem` for heavier apps; `pve-vm.sh` refuses above `PVE_VERIFY_MAX_MEM_MB` (default 4096; raise it in the environment or `~/.env` only with the user's approval).

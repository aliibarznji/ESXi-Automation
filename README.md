# ESXi Infrastructure Automation

PowerShell automation that builds a small Ubuntu lab on a standalone VMware ESXi 8.x host over SSH. It needs no vCenter and no PowerCLI.

One command validates the host, builds unattended Ubuntu installer media, uploads it, creates three VMs, powers them on, and confirms that each guest answers over SSH.

```powershell
.\scripts\Deploy-Infrastructure.ps1 -Deploy -Verify
```

## Contents

- [Design principles](#design-principles)
- [How it works](#how-it-works)
- [Repository layout](#repository-layout)
- [Requirements](#requirements)
- [Setup](#setup)
- [Usage](#usage)
- [Configuration](#configuration)
- [Script reference](#script-reference)
- [Safety guarantees](#safety-guarantees)
- [Troubleshooting](#troubleshooting)
- [Known limitations](#known-limitations)

## Design principles

- **Validate first, change later.** Every deployment script runs read-only by default. You must pass `-Deploy` to make changes.
- **Idempotent.** You can run the scripts again at any time. Existing VMs, disks, ISOs and seed files are detected and skipped, never replaced.
- **No destructive actions.** The scripts never delete, overwrite, unregister or power off existing resources.
- **Atomic uploads.** Files upload to a `.uploading` temp path, the size is verified, and only then is the file renamed into place.
- **Input hardening.** Values that reach a remote shell (host alias, datastore, VM names, paths) are checked against strict allow-list patterns.
- **No secrets in git.** SSH keys, generated cloud-init data, ISOs and logs are excluded by `.gitignore`.

## How it works

```
Deploy-Infrastructure.ps1
 ├─ 1. Check ESXi SSH connection         (vmware -v)
 ├─ 2. Report EXISTS / MISSING per VM    (vim-cmd vmsvc/getallvms)
 └─ 3. With -Deploy:
     ├─ Prepare-UbuntuISOs.ps1
     │   ├─ Build-UbuntuInstaller.ps1    remaster Ubuntu ISO with autoinstall GRUB entry (xorriso)
     │   ├─ upload installer ISO         → /vmfs/volumes/<datastore>/ISO/
     │   ├─ New-UbuntuAutoinstall.ps1    write per-VM user-data / meta-data
     │   ├─ create_seed.py               pack each into a CIDATA seed.iso (pycdlib)
     │   └─ upload seed ISOs             → /vmfs/volumes/<datastore>/<vm>/seed.iso
     ├─ Deploy-AllVMs.ps1 -Deploy
     │   ├─ validate installer, port group, seed ISOs
     │   ├─ pre-check every VM folder before anything is created
     │   └─ per missing VM: vmkfstools thin disk → upload VMX → register → power on
     └─ With -Verify: Test-UbuntuVMs.ps1
         └─ read guest IP from VMware Tools → SSH as ubuntuadmin → check hostname
```

Each VM boots the remastered installer ISO (first CD-ROM) and reads its identity from its own NoCloud seed ISO (second CD-ROM). Ubuntu Subiquity then installs without any prompts.

## Repository layout

```
ESXi-Automation/
├── config/
│   └── vm-definitions.json        Lab definition: host, datastore, network, VMs
├── scripts/
│   ├── Deploy-Infrastructure.ps1  Main entry point (orchestrator)
│   ├── Test-Prerequisites.ps1     Read-only pre-flight checks
│   ├── Prepare-UbuntuISOs.ps1     Build and upload installer and seed ISOs
│   ├── Build-UbuntuInstaller.ps1  Remaster the Ubuntu ISO for autoinstall
│   ├── New-UbuntuAutoinstall.ps1  Generate cloud-init user-data / meta-data
│   ├── Deploy-AllVMs.ps1          Create, register and power on missing VMs
│   ├── New-VMHardware.ps1         Render VMX files locally for review
│   ├── Upload-ESXiFile.ps1        Shared safe-upload helper (dot-sourced)
│   ├── Test-ISOUpload.ps1         Smoke test for the upload path
│   ├── Test-UbuntuVMs.ps1         Post-install SSH verification
│   ├── Check-Health.ps1           Host health report
│   ├── Connect-ESXi.ps1           Basic connectivity check
│   └── Configure-Storage.ps1      Guarded datastore provisioning (dry run)
├── modules/
│   └── ESXi.Common.psm1           Logging, SSH command runner with timeout, connection test
├── autoinstall/
│   └── create_seed.py             Build CIDATA seed ISOs
└── .gitignore
```

These folders are generated locally and are not committed: `build/`, `secrets/`, `logs/`, `ISO/` and `autoinstall/ubuntu-*/`.

## Requirements

### ESXi host

- VMware ESXi 8.x with SSH enabled
- A mounted VMFS-6 datastore (default name: `IaC-Datastore`)
- A standard vSwitch port group (default name: `VM Network`) with DHCP on the network
- Enough free capacity for 3 VMs × (1 vCPU, 1.5 GB RAM, 8 GB thin disk)

### Windows workstation

| Tool | Purpose |
|------|---------|
| Windows PowerShell 5.1 | Runs all scripts |
| OpenSSH client (`ssh.exe`, `scp.exe`) | Remote commands and uploads |
| [MSYS2](https://www.msys2.org/) with `xorriso` at `C:\msys64\usr\bin\` | Remastering the installer ISO |
| OpenSSL CLI (`openssl.exe` on `PATH`) | SHA-512 password hashing for cloud-init |
| Python 3 with `pycdlib` | Building seed ISOs |
| Ubuntu Server live ISO | Installation source |

Install the Python dependency:

```powershell
pip install pycdlib
```

Install xorriso from an MSYS2 shell:

```bash
pacman -S xorriso
```

## Setup

### 1. Put the project at the expected path

Several scripts default to `C:\ESXi-Automation`. Clone or copy the project there:

```powershell
git clone <repo-url> C:\ESXi-Automation
cd C:\ESXi-Automation
```

### 2. Configure key-based SSH to ESXi

The scripts connect with `ssh esxi` in `BatchMode`, so password prompts are not possible. Add a host alias to `%USERPROFILE%\.ssh\config`:

```
Host esxi
    HostName 192.168.50.105
    User root
    IdentityFile ~/.ssh/id_ed25519
```

On the ESXi host, add your public key to `/etc/ssh/keys-root/authorized_keys`. Then accept the host key once:

```powershell
ssh esxi "vmware -v"
```

### 3. Create the Ubuntu admin key

The guests accept only key-based login for user `ubuntuadmin`:

```powershell
New-Item -ItemType Directory -Force secrets | Out-Null
ssh-keygen -t ed25519 -f secrets\ubuntu_admin_ed25519 -C ubuntuadmin
```

### 4. Stage the installation media

1. Copy the Ubuntu Server ISO to `ISO\ubuntu-26.04.1-live-server-amd64.iso`.
2. Upload the same ISO to the datastore at the path that `iso` in the config gives (for example `/vmfs/volumes/IaC-Datastore/ISO/...`). The pre-flight check looks for it.
3. Create `build\installer\grub.cfg` with a menu entry that boots the installer unattended. `Build-UbuntuInstaller.ps1` refuses to run if this line is missing:

   ```
   linux /casper/vmlinuz autoinstall ds=nocloud ---
   ```

## Usage

### Recommended workflow

```powershell
# 1. Read-only pre-flight: SSH, ESXi version, datastore, ISO, port group, name availability
.\scripts\Test-Prerequisites.ps1

# 2. Dry run: report which VMs exist or are missing. Makes no changes.
.\scripts\Deploy-Infrastructure.ps1

# 3. Full deployment and SSH verification
.\scripts\Deploy-Infrastructure.ps1 -Deploy -Verify
```

The Ubuntu installation takes several minutes. If `-Verify` fails because no guest IP is available yet, wait and run the verification again:

```powershell
.\scripts\Test-UbuntuVMs.ps1
```

### Running stages individually

```powershell
.\scripts\Prepare-UbuntuISOs.ps1          # build and upload media only
.\scripts\Deploy-AllVMs.ps1               # validate VM prerequisites only
.\scripts\Deploy-AllVMs.ps1 -Deploy       # create missing VMs
.\scripts\New-VMHardware.ps1              # render VMX files to build\vmx\ for review
.\scripts\Check-Health.ps1                # version, CPU, memory, datastores, VM inventory
```

Connect to a guest after installation:

```powershell
ssh -i secrets\ubuntu_admin_ed25519 ubuntuadmin@<guest-ip>
```

## Configuration

`config/vm-definitions.json`:

```json
{
  "environment": "lab",
  "esxiHost": "esxi",
  "datastore": "IaC-Datastore",
  "network": "VM Network",
  "iso": "ISO/ubuntu-26.04.1-live-server-amd64.iso",
  "virtualMachines": [
    { "name": "ubuntu-01", "cpu": 1, "memoryMB": 1536, "diskGB": 8 },
    { "name": "ubuntu-02", "cpu": 1, "memoryMB": 1536, "diskGB": 8 },
    { "name": "ubuntu-03", "cpu": 1, "memoryMB": 1536, "diskGB": 8 }
  ]
}
```

| Key | Meaning |
|-----|---------|
| `esxiHost` | SSH host alias from `~/.ssh/config` (not an IP address) |
| `datastore` | Target VMFS datastore name |
| `network` | Port group name for each VM's NIC |
| `iso` | Path of the stock Ubuntu ISO, relative to the datastore root |
| `virtualMachines` | VM name, vCPU count, memory (MB) and thin disk size (GB) |

The scripts enforce these limits:

- Exactly **3** VMs, with unique names that match `ubuntu-01` to `ubuntu-03`
- `Test-Prerequisites.ps1`: 1–2 vCPU, 1024–4096 MB RAM, 8–20 GB disk
- `New-VMHardware.ps1`: exactly 1 vCPU, 1536 MB and 8 GB

### Generated VM hardware

- EFI firmware with Secure Boot off, virtual hardware version 20, guest OS `ubuntu-64`
- LSI Logic SCSI controller with a thin-provisioned disk
- e1000e NIC on the configured port group
- SATA CD-ROM 0: autoinstall installer ISO. SATA CD-ROM 1: per-VM `seed.iso`

### Guest configuration (cloud-init)

- Hostname is the VM name. The admin user is `ubuntuadmin`.
- SSH server is installed. Password login is disabled and only the generated Ed25519 key is accepted.
- The account password is random, hashed with SHA-512, and never printed or saved.
- DHCP on all `en*` interfaces. The `direct` storage layout uses the whole disk.

## Script reference

| Script | Changes things? | Description |
|--------|-----------------|-------------|
| `Deploy-Infrastructure.ps1` | Only with `-Deploy` | Orchestrator. `-Verify` adds SSH verification. |
| `Test-Prerequisites.ps1` | No | Pre-flight checks with strict host-key checking. Exits 1 on any failure. |
| `Prepare-UbuntuISOs.ps1` | Yes | Builds missing media and uploads only missing files. |
| `Build-UbuntuInstaller.ps1` | Local only | Remasters the ISO with xorriso and replays the original boot records. Refuses to overwrite its output. |
| `New-UbuntuAutoinstall.ps1` | Local only | Writes `user-data` and `meta-data` with LF line endings. Skips complete sets and stops on partial ones. |
| `create_seed.py` | Local only | Packs each VM's files into a `CIDATA` ISO. Skips existing ISOs. |
| `Deploy-AllVMs.ps1` | Only with `-Deploy` | Creates, registers and powers on only the VMs that are missing. |
| `New-VMHardware.ps1` | Local only | Renders VMX files to `build\vmx\`. |
| `Upload-ESXiFile.ps1` | Library | `Test-ESXiRemoteFile` and `Send-ESXiFileIfMissing`. |
| `Test-ISOUpload.ps1` | Yes (test file) | Upload smoke test. Leaves `automation-upload-test.txt` on the datastore. |
| `Test-UbuntuVMs.ps1` | No | Gets the guest IP through VMware Tools and checks `hostname` over SSH. |
| `Check-Health.ps1` | No | Host status report. |
| `Connect-ESXi.ps1` | No | TCP/22 check and ESXi version. |
| `Configure-Storage.ps1` | No (dry run) | Disk safety checks for datastore creation. The format step is disabled. |
| `ESXi.Common.psm1` | Library | `Write-ESXiLog`, `Invoke-ESXiCommand` (timeout support), `Test-ESXiConnection`. Logs to `C:\ESXi-Automation\logs\`. |

## Safety guarantees

- **Existing VMs are preserved.** A VM name that is already registered is reported and skipped. Its power state stays the same.
- **Pre-check before changes.** `Deploy-AllVMs.ps1` checks every VM folder before it creates any disk. If a `.vmx` or `.vmdk` already exists, the script stops.
- **Check again just before creation.** The folder is checked a second time immediately before `vmkfstools` runs.
- **Duplicate detection.** Duplicate registered VM names cause a hard failure. The script never guesses which VM is meant.
- **No overwrite on upload.** The upload helper refuses to replace an existing destination or temp file.
- **Storage guard.** `Configure-Storage.ps1` checks disk size, boot-device status, device type, existing VMFS extents and partitions. It also requires you to type `CREATE`. Even then it only reports; the format step stays disabled.

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| `ESXi connection failed` / `Permission denied (publickey)` | Check the `esxi` alias and that your key is in `/etc/ssh/keys-root/authorized_keys`. Test with `ssh -o BatchMode=yes esxi vmware -v`. |
| `Host key verification failed` | Run `ssh esxi` once by hand to accept the host key. |
| `Missing required file: ...grub.cfg` | Create `build\installer\grub.cfg` (see [Setup step 4](#4-stage-the-installation-media)). |
| `Output already exists: ...ubuntu-autoinstall-amd64.iso` | Move the old installer ISO away. The build never overwrites it. |
| `OpenSSL CLI is required` | Install OpenSSL and add `openssl.exe` to `PATH`. |
| `Incomplete configuration for ubuntu-0X` | One of `user-data` / `meta-data` is missing. Check that folder, then delete it to regenerate. |
| `Unsafe VM folder or existing files` | An orphaned `.vmx` or `.vmdk` is on the datastore. Clean it up by hand. The script never deletes files. |
| `Guest IP unavailable` | Installation is still running or VMware Tools has not started yet. Wait and run `Test-UbuntuVMs.ps1` again. |
| `Remote destination or temporary file already exists` | Remove the stale `*.uploading` file from an interrupted upload. |

## Known limitations

- Some scripts hardcode `C:\ESXi-Automation`, the ESXi IP `192.168.50.105`, and the `IaC-Datastore` name. Edit them if your environment is different.
- The VM count is fixed at three by validation rules.
- Guests use DHCP only. Static IP addressing is not supported yet.
- `Configure-Storage.ps1` does not provision storage yet. Its destructive step is disabled on purpose.
- Boot-record inspection does not prove the remastered ISO boots. Test it in a disposable VM first.

## License

No license is specified. All rights reserved by the author unless a license is added.

# hyperv-tools

Tools for Hyper-V hosts on Windows, started from one menu:

1. **Create a virtual machine** (`create-vm/New-VM.ps1`)
2. **Rename a virtual machine** (`rename-vm/rename-hyperv-vm.ps1`)

## Quick start

Run PowerShell as Administrator on the Hyper-V host:

```powershell
& ([scriptblock]::Create((irm "https://raw.githubusercontent.com/pavlobilan/hyperv-tools/main/hyperv-tools.ps1")))
```

The script asks which operation to run, downloads that tool from the latest commit (so a fresh push is used at once, without the 5-minute raw.githubusercontent.com cache) to a temporary folder and runs it in a separate PowerShell process:

```text
hyperv-tools
  1) Create a virtual machine
  2) Rename a virtual machine
  0) Exit
```

To skip the menu, pass `create` or `rename`; further arguments go to the tool:

```powershell
& ([scriptblock]::Create((irm "https://raw.githubusercontent.com/pavlobilan/hyperv-tools/main/hyperv-tools.ps1"))) rename -OldName vm01 -NewName vm02 -Yes
```

From a clone:

```powershell
git clone https://github.com/pavlobilan/hyperv-tools.git
cd hyperv-tools
powershell -ExecutionPolicy Bypass -File .\hyperv-tools.ps1          # menu
powershell -ExecutionPolicy Bypass -File .\hyperv-tools.ps1 create   # create a VM without the menu
```

To always run a reviewed version, replace `main` with a commit hash in the URL, and set `$env:HVT_BRANCH = '<branch>'` before running to download the tools from another branch.

If the download fails with "Could not create SSL/TLS secure channel" (Windows PowerShell 5.1 uses an old TLS version, while GitHub accepts only TLS 1.2 and newer), enable TLS 1.2 for the session first:

```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
```

Or enable it for .NET permanently: run once as Administrator and open a new PowerShell window (no reboot needed):

```powershell
'v4.0.30319','v2.0.50727' | % { foreach ($r in 'HKLM:\SOFTWARE\Microsoft\.NETFramework','HKLM:\SOFTWARE\Wow6432Node\Microsoft\.NETFramework') { $p = "$r\$_"; if (Test-Path $p) { Set-ItemProperty $p SchUseStrongCrypto 1 -Type DWord; Set-ItemProperty $p SystemDefaultTlsVersions 1 -Type DWord } } }
```

Each tool can also be run on its own, as shown in its section.

| File | Tool |
| --- | --- |
| `hyperv-tools.ps1` | Menu |
| `create-vm/New-VM.ps1` | Creating a VM |
| `rename-vm/rename-hyperv-vm.ps1` | Renaming a VM |

---

## 1. Create a virtual machine

Interactively creates a Generation 2 Hyper-V virtual machine prepared to act as a host for nested VMs.

### Run on its own

Download `New-VM.ps1` to a temporary file and run it (keeps the `#Requires` checks):

```powershell
$f = "$env:TEMP\New-VM.ps1"; try { irm "https://raw.githubusercontent.com/pavlobilan/hyperv-tools/main/create-vm/New-VM.ps1" -OutFile $f -ErrorAction Stop; powershell -ExecutionPolicy Bypass -File $f; exit } catch { $_ }
```

Or run without saving to disk:

```powershell
irm "https://raw.githubusercontent.com/pavlobilan/hyperv-tools/main/create-vm/New-VM.ps1" | iex
```

At the end the script asks whether to start the VM (Enter = yes) and then closes the PowerShell window after a countdown (3 seconds by default). If an error occurs, it waits for Enter so the error can be read. The window also closes when the script is started from the menu.

### What it configures

- vCPU: asked at runtime, from 1 to the host's logical processor count (default 4, or the host maximum if lower)
- Memory: static, size asked at runtime in GB (`8`, `0.5`) or in MB with the unit (`512 MB`); default 8 GB, from 32 MB to host memory, rounded up to a multiple of 2 MB
- Disks: number and sizes asked at runtime (default 2 disks: 60 GB and 200 GB), all dynamic VHDX
- Secure Boot: asked at runtime, off by default; when enabled, the template is chosen (Microsoft Windows or Microsoft UEFI CA for Linux)
- Virtual TPM: asked at runtime, off by default (uses a local key protector); without it the Linux EFI stub prints a harmless "Failed to measure data" warning at boot
- Nested virtualization: enabled
- MAC address spoofing: asked at runtime, on by default (required for a KVM host so that its bridged VMs can reach the network)
- Static MAC address from the Hyper-V range `00-15-5D-xx-xx-xx`, unique among VMs on the host
- Automatic start action: Nothing
- Automatic stop action: Shut down (the Shutdown integration service is enabled)
- Optional ISO attached as the first boot device
- Optional start of the VM after creation (default: yes)

### Folder layout

```text
<Folder>\<VMName>\
├── Virtual Machines\
└── Virtual Hard Disks\
    ├── <VMName>.vhdx
    ├── <VMName>-Data.vhdx
    └── <VMName>-Data2.vhdx ...
```

The folder is asked at runtime; the default (`I:\HyperV`) is pre-filled and can be edited. If the folder already contains a subfolder with the VM name, the script asks for another folder.

### Requirements

- Windows with the Hyper-V role and the Hyper-V PowerShell module
- PowerShell run as Administrator

### Defaults

Edit the variables at the top of the script to change defaults:

| Variable | Default | Meaning |
|---|---|---|
| `$DefaultCpuCount` | `4` | vCPU count |
| `$DefaultMemoryGB` | `8` | memory, GB |
| `$MinMemoryMB` | `32` | minimum memory, MB |
| `$DefaultDisks` | `2` | number of disks |
| `$DefaultSizesGB` | `60, 200` | sizes of disk 1, 2, ..., GB |
| `$ExtraDiskSizeGB` | `100` | size of further disks, GB |
| `$DefaultRoot` | `I:\HyperV` | folder for virtual machines |
| `$CloseDelaySec` | `3` | countdown before the window closes, seconds |

---

## 2. Rename a virtual machine

Renames a Hyper-V virtual machine together with its folder and virtual disks.

What it does:

- shuts the VM down cleanly (like "Shut down" in Windows) if it is running; a VM in the Saved or Paused state is resumed first and then shut down the same way (after asking);
- deletes all checkpoints, if there are any (after asking), and waits until Hyper-V merges them into the disks;
- renames it in Hyper-V;
- moves its configuration and disks to a new folder (by default next to the old one, named after the new VM name);
- renames disk files whose names contain the old VM name and reattaches them at the new path;
- deletes the old folder if no files are left in it;
- starts the VM again if it was not turned off.

Example: VM `vm01` in `D:\Hyper-V\vm01` with disk `vm01.vhdx` becomes VM `vm02` in `D:\Hyper-V\vm02` with disk `vm02.vhdx`.

### Run on its own

PowerShell as Administrator on the Hyper-V host:

```powershell
& ([scriptblock]::Create((irm "https://raw.githubusercontent.com/pavlobilan/hyperv-tools/main/rename-vm/rename-hyperv-vm.ps1")))
```

The script lists the VMs, asks for the current and new names and the new folder (Enter for the default), shows what it is going to do and asks for confirmation.

Without prompts:

```powershell
& ([scriptblock]::Create((irm "https://raw.githubusercontent.com/pavlobilan/hyperv-tools/main/rename-vm/rename-hyperv-vm.ps1"))) -OldName vm01 -NewName vm02 -Yes
```

The same parameters can be passed through the menu script after `rename`.

### Parameters

| Parameter | Meaning |
|---|---|
| `-OldName` | current VM name |
| `-NewName` | new VM name |
| `-Destination` | new VM folder; default: next to the old one, named after the new VM name |
| `-Yes` | do not ask for confirmation |
| `-DeleteCheckpoints` | delete checkpoints without asking; with `-Yes` but without this switch a VM with checkpoints is left as is |
| `-ResumeSaved` | resume a Saved or Paused VM and shut it down without asking; with `-Yes` but without this switch such a VM is left as is |

### Limitations

- Checkpoints are deleted for good: after that the VM cannot be reverted to them. The script lists them and asks before deleting; if the answer is no, the VM is left as is.
- For a VM in the Saved or Paused state the script asks whether to resume it and shut it down; if the answer is no, the VM is left as is.
- Merging checkpoints needs free space on the disk and may take a long time for large disks.
- The computer name inside the guest OS is not changed - do that inside the VM.

## License

MIT

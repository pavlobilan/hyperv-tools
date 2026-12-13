<#
  Rename a Hyper-V virtual machine together with its folder and virtual disks.

  What it does:
    - shuts the VM down cleanly (like "Shut down" in Windows) if it is running;
      a VM in the Saved or Paused state is resumed first and then shut down the same way (after asking);
    - deletes all checkpoints, if there are any (after asking), and waits until Hyper-V merges them into the disks;
    - renames it in Hyper-V;
    - moves its configuration and disks to a new folder (by default next to the old one, named after the new VM name);
    - renames disk files whose names contain the old VM name and reattaches them at the new path;
    - deletes the old folder if no files are left in it;
    - starts the VM again if it was not turned off.

  Checkpoints are deleted for good: the VM can no longer be reverted to them.
  With -Yes the script does not ask, so it deletes checkpoints only with -DeleteCheckpoints
  and resumes a Saved or Paused VM only with -ResumeSaved; otherwise it stops.
  The computer name inside the guest OS is not changed - do that inside the VM.

  Run (PowerShell as Administrator on the Hyper-V host):
    & ([scriptblock]::Create((irm "https://raw.githubusercontent.com/pavlobilan/hyperv-tools/main/rename-vm/rename-hyperv-vm.ps1")))
  Without prompts:
    & ([scriptblock]::Create((irm "https://raw.githubusercontent.com/pavlobilan/hyperv-tools/main/rename-vm/rename-hyperv-vm.ps1"))) -OldName vm01 -NewName vm02 -Yes
#>
param(
    [string]$OldName,
    [string]$NewName,
    [string]$Destination,       # new VM folder; default: next to the old one, named after the new VM name
    [switch]$Yes,               # do not ask for confirmation
    [switch]$DeleteCheckpoints, # delete checkpoints without asking
    [switch]$ResumeSaved        # resume a Saved or Paused VM and shut it down without asking
)

$ErrorActionPreference = 'Stop'

function Fail([string]$msg) { Write-Host $msg -ForegroundColor Red; throw $msg }

# yes/no question; $allowed - already allowed by a switch, $switchName - the switch that allows it with -Yes
function Confirm-Step([string]$question, [bool]$allowed, [string]$switchName) {
    if ($allowed) { return $true }
    if ($Yes) { Write-Host "-Yes was given without $switchName." -ForegroundColor Yellow; return $false }
    (Read-Host "$question (y/N)").Trim() -match '^(y|yes)$'
}

# administrator rights and the Hyper-V module
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Fail 'Run PowerShell as Administrator.'
}
if (-not (Get-Module -ListAvailable -Name Hyper-V)) { Fail 'Hyper-V module not found: run this on a Hyper-V host.' }
Import-Module Hyper-V

# current VM
if (-not $OldName) {
    Write-Host 'Virtual machines:' -ForegroundColor Cyan
    Get-VM | Sort-Object Name | ForEach-Object { Write-Host ('  {0}  ({1})' -f $_.Name, $_.State) }
    $OldName = (Read-Host 'Current VM name').Trim()
}
$vms = @(Get-VM -Name $OldName -ErrorAction SilentlyContinue)
if ($vms.Count -eq 0) { Fail "VM '$OldName' not found." }
if ($vms.Count -gt 1) { Fail "There are several VMs named '$OldName' - rename it manually." }
$vm = $vms[0]

# new name
if (-not $NewName) { $NewName = (Read-Host 'New VM name').Trim() }
if (-not $NewName) { Fail 'The new name is empty.' }
if ($NewName -eq $OldName) { Fail 'The new name is the same as the current one.' }
if ($NewName.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) { Fail "'$NewName' cannot be used as a folder or file name." }
if (Get-VM -Name $NewName -ErrorAction SilentlyContinue) { Fail "A VM named '$NewName' already exists." }

# states the script can handle
if ($vm.State -notin 'Off', 'Running', 'Saved', 'Paused') {
    Fail "The VM is in the '$($vm.State)' state. Wait until it is Off or Running and run the script again."
}

# Saved or Paused: the VM has to be resumed and shut down first
if ($vm.State -in 'Saved', 'Paused') {
    Write-Host "VM '$OldName' is in the '$($vm.State)' state. To rename it, the script has to resume it and shut down the guest OS." -ForegroundColor Yellow
    if (-not (Confirm-Step 'Resume and shut down the VM?' $ResumeSaved.IsPresent '-ResumeSaved')) {
        Write-Host "Cancelled: VM '$OldName' was left as is. Turn it off and run the script again."
        return
    }
}

# checkpoints: with them the disks cannot be moved and renamed, so they have to be deleted (merged into the disks)
$snapshots = @(Get-VMSnapshot -VMName $OldName -ErrorAction SilentlyContinue)
if ($snapshots.Count -gt 0) {
    Write-Host "VM '$OldName' has checkpoints ($($snapshots.Count)):" -ForegroundColor Yellow
    $snapshots | Sort-Object CreationTime | ForEach-Object { Write-Host "  - $($_.Name)  ($($_.CreationTime))" }
    Write-Host 'To rename the VM, they have to be deleted (merged into the disks). The VM can no longer be reverted to them.' -ForegroundColor Yellow
    if (-not (Confirm-Step 'Delete all checkpoints?' $DeleteCheckpoints.IsPresent '-DeleteCheckpoints')) {
        Write-Host "Cancelled: VM '$OldName' was left as is. Delete or merge the checkpoints and run the script again."
        return
    }
}

# the disk file that remains after the checkpoints are merged: the first one in the chain that is not .avhdx
function Get-BaseDisk([string]$path) {
    while ([IO.Path]::GetExtension($path) -eq '.avhdx') {
        $parent = (Get-VHD -Path $path).ParentPath
        if (-not $parent) { break }
        $path = $parent
    }
    $path
}

# folder
$oldPath = $vm.Path.TrimEnd('\')
$defaultDest = Join-Path (Split-Path $oldPath -Parent) $NewName
if (-not $Destination) {
    $answer = (Read-Host "New VM folder (Enter for $defaultDest)").Trim()
    $Destination = if ($answer) { $answer } else { $defaultDest }
}
$Destination = $Destination.TrimEnd('\')
if ((Test-Path $Destination) -and @(Get-ChildItem -Path $Destination -Recurse -File -Force).Count -gt 0) {
    Fail "Folder '$Destination' already exists and is not empty."
}

$disks = @(Get-VMHardDiskDrive -VMName $OldName)
Write-Host ''
Write-Host 'Plan:' -ForegroundColor Cyan
Write-Host "  VM:      $OldName  ->  $NewName"
Write-Host "  folder:  $oldPath  ->  $Destination"
if ($snapshots.Count -gt 0) { Write-Host "  checkpoints: $($snapshots.Count) will be deleted (merged into the disks)" -ForegroundColor Yellow }
foreach ($d in $disks) {
    $leaf = Split-Path (Get-BaseDisk $d.Path) -Leaf
    $newLeaf = $leaf -replace [regex]::Escape($OldName), $NewName
    Write-Host "  disk:    $leaf  ->  $newLeaf"
}
switch ($vm.State) {
    'Running' { Write-Host '  the VM will be shut down and started again afterwards' }
    'Saved'   { Write-Host '  the VM will be restored from the saved state, shut down and started again afterwards' }
    'Paused'  { Write-Host '  the VM will be resumed, shut down and started again afterwards' }
}
if (-not $Yes) {
    $ok = (Read-Host 'Continue? (y/N)').Trim()
    if ($ok -notmatch '^(y|yes)$') { Write-Host 'Cancelled.'; return }
}

# shut down (a saved or paused VM is resumed first, so that the guest OS shuts down cleanly)
$wasRunning = $vm.State -ne 'Off'
if ($vm.State -eq 'Saved') {
    Write-Host 'Restoring the VM from the saved state...'
    Start-VM -Name $OldName
} elseif ($vm.State -eq 'Paused') {
    Write-Host 'Resuming the VM...'
    Resume-VM -Name $OldName
}
if ((Get-VM -Name $OldName).State -ne 'Off') {
    Write-Host 'Shutting down the VM...'
    Stop-VM -Name $OldName -Force
}

# delete checkpoints and wait until the merge is finished
if ($snapshots.Count -gt 0) {
    Write-Host "Deleting checkpoints ($($snapshots.Count))..."
    # root checkpoints together with all their children
    Get-VMSnapshot -VMName $OldName | Where-Object { -not $_.ParentSnapshotId } | Remove-VMSnapshot -IncludeAllChildSnapshots
    Write-Host 'Waiting for the disks to merge (this may take a while)...'
    $deadline = (Get-Date).AddHours(6)
    while ($true) {
        $cur = Get-VM -Name $OldName
        $avhdx = @(Get-VMHardDiskDrive -VMName $OldName | Where-Object { [IO.Path]::GetExtension($_.Path) -eq '.avhdx' })
        if ($avhdx.Count -eq 0 -and $cur.Status -notmatch 'Merg') { break }
        if ((Get-Date) -gt $deadline) { Fail "The disks of '$OldName' are still not merged. Check the VM in Hyper-V Manager and run the script again." }
        Write-Host "  $($cur.Status)"
        Start-Sleep -Seconds 5
    }
    if (@(Get-VMSnapshot -VMName $OldName -ErrorAction SilentlyContinue).Count -gt 0) {
        Fail "Not all checkpoints of '$OldName' were deleted. Check them in Hyper-V Manager and run the script again."
    }
    Write-Host 'Checkpoints deleted and merged.'
}

# rename and move
Write-Host 'Renaming the VM...'
Rename-VM -Name $OldName -NewName $NewName
Write-Host 'Moving files (this may take a few minutes)...'
Move-VMStorage -VMName $NewName -DestinationStoragePath $Destination

# rename disks whose names contain the old VM name and reattach them at the new path
foreach ($d in @(Get-VMHardDiskDrive -VMName $NewName)) {
    $leaf = Split-Path $d.Path -Leaf
    $newLeaf = $leaf -replace [regex]::Escape($OldName), $NewName
    if ($newLeaf -eq $leaf) { continue }
    $newPath = Join-Path (Split-Path $d.Path -Parent) $newLeaf
    if (Test-Path $newPath) { Write-Host "Disk '$newPath' already exists - leaving '$leaf' as is." -ForegroundColor Yellow; continue }
    Write-Host "Renaming disk $leaf -> $newLeaf..."
    Rename-Item -Path $d.Path -NewName $newLeaf
    Set-VMHardDiskDrive -VMHardDiskDrive $d -Path $newPath
}

# remove the old folder if no files are left in it
if ((Test-Path $oldPath) -and ($oldPath -ne $Destination)) {
    if (@(Get-ChildItem -Path $oldPath -Recurse -File -Force).Count -eq 0) {
        Remove-Item -Path $oldPath -Recurse -Force
        Write-Host "Old folder $oldPath deleted."
    } else {
        Write-Host "Files are still left in the old folder $oldPath - not deleting it, please check manually." -ForegroundColor Yellow
    }
}

if ($wasRunning) { Write-Host 'Starting the VM...'; Start-VM -Name $NewName }

Write-Host ''
Write-Host "Done: '$NewName' in $Destination" -ForegroundColor Green
Get-VMHardDiskDrive -VMName $NewName | ForEach-Object { Write-Host "  disk: $($_.Path)" }
Write-Host 'The computer name inside the guest OS is changed separately, inside the VM.'

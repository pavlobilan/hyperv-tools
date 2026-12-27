<#
  hyperv-tools: one entry point for the Hyper-V tools of this repository.
    1) create a virtual machine (create-vm/New-VM.ps1)
    2) rename a virtual machine (rename-vm/rename-hyperv-vm.ps1)

  Run (PowerShell as Administrator on the Hyper-V host):
    & ([scriptblock]::Create((irm "https://raw.githubusercontent.com/pavlobilan/hyperv-tools/main/hyperv-tools.ps1")))
  Skip the menu with an operation (create or rename); further arguments go to the tool, e.g.:
    & ([scriptblock]::Create((irm "https://raw.githubusercontent.com/pavlobilan/hyperv-tools/main/hyperv-tools.ps1"))) rename -OldName vm01 -NewName vm02 -Yes
  From a clone of the repository:
    .\hyperv-tools.ps1 [create|rename] [arguments of the tool]

  The tool runs in a separate PowerShell process. When run from a clone, the files next to this
  script are used; otherwise the chosen tool is downloaded to a temporary folder, from the latest
  commit of the branch $env:HVT_BRANCH (default main), so a fresh push is used without cache delay.
#>
# No [CmdletBinding()]/[Parameter()]: arguments that do not match $Operation stay in $args and go to the tool
param([string]$Operation)

$ErrorActionPreference = 'Stop'

$Repo   = 'pavlobilan/hyperv-tools'
$Branch = if ($env:HVT_BRANCH) { $env:HVT_BRANCH } else { 'main' }
$Tools  = @{
    create = 'create-vm/New-VM.ps1'
    rename = 'rename-vm/rename-hyperv-vm.ps1'
}

function Fail([string]$msg) { Write-Host "Error: $msg" -ForegroundColor Red; throw $msg }

# --- Administrator rights and the Hyper-V module (both tools need them) ---
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Fail 'Run PowerShell as Administrator.'
}
if (-not (Get-Module -ListAvailable -Name Hyper-V)) { Fail 'Hyper-V module not found: run this on a Hyper-V host.' }

# --- Operation: from the first argument, or asked in the menu ---
if (-not $Operation) {
    Write-Host 'hyperv-tools' -ForegroundColor Cyan
    Write-Host '  1) Create a virtual machine'
    Write-Host '  2) Rename a virtual machine'
    Write-Host '  0) Exit'
    while ($true) {
        $Operation = (Read-Host 'Choose an operation [1-2, 0 = exit]').Trim()
        if ($Operation -in '1', '2') { break }
        if ($Operation -eq '0') { return }
        Write-Host '  Enter 1, 2 or 0.' -ForegroundColor Yellow
    }
}
$Op = switch ($Operation.ToLower()) {
    { $_ -in '1', 'create', 'new', 'new-vm', 'vm' } { 'create'; break }
    { $_ -in '2', 'rename', 'rename-vm' }           { 'rename'; break }
    default { Fail "Unknown operation '$Operation'; use create or rename." }
}

# --- Tool file: from the clone next to this script, or downloaded ---
$TempDir = $null
$Local = if ($PSScriptRoot) { Join-Path $PSScriptRoot $Tools[$Op] } else { $null }
if ($Local -and (Test-Path -LiteralPath $Local -PathType Leaf)) {
    $Script = $Local
} else {
    # Windows PowerShell 5.1 may use an old TLS version by default; GitHub needs TLS 1.2 or newer
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $TempDir = Join-Path $env:TEMP ('hyperv-tools-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $TempDir | Out-Null
    $Script = Join-Path $TempDir (Split-Path $Tools[$Op] -Leaf)
    # raw.githubusercontent.com caches a branch URL for up to 5 minutes, so the branch is resolved
    # to its latest commit first and the tool is downloaded by that commit (falls back to the branch)
    $Ref = $Branch
    try {
        $Sha = (Invoke-WebRequest -Uri "https://api.github.com/repos/$Repo/commits/$Branch" -Headers @{ Accept = 'application/vnd.github.sha' } -UseBasicParsing).Content
        if ($Sha -is [byte[]]) { $Sha = [Text.Encoding]::ASCII.GetString($Sha) }
        $Sha = "$Sha".Trim()
        if ($Sha -match '^[0-9a-f]{40}$') { $Ref = $Sha }
    } catch { }
    $Url = "https://raw.githubusercontent.com/$Repo/$Ref/$($Tools[$Op])"
    Write-Host "Downloading $($Tools[$Op])..."
    try {
        Invoke-WebRequest -Uri $Url -OutFile $Script -UseBasicParsing
    } catch {
        Remove-Item -LiteralPath $TempDir -Recurse -Force -ErrorAction SilentlyContinue
        Fail "Failed to download $Url : $($_.Exception.Message)"
    }
}

# --- Run the tool in a separate process of the same PowerShell (keeps the #Requires checks of New-VM.ps1) ---
$Exe = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
if ((Split-Path $Exe -Leaf) -notmatch '^(powershell|pwsh)\.exe$') { $Exe = 'powershell.exe' }   # e.g. PowerShell ISE
Write-Host ''
try {
    & $Exe -NoProfile -ExecutionPolicy Bypass -File $Script @args
    $ExitCode = $LASTEXITCODE
} finally {
    if ($TempDir) { Remove-Item -LiteralPath $TempDir -Recurse -Force -ErrorAction SilentlyContinue }
}

# New-VM.ps1 closes the PowerShell window when it finishes; keep that behaviour when it is started from the menu
if ($Op -eq 'create') { [Environment]::Exit($ExitCode) }

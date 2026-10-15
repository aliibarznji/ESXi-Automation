#Requires -Version 5.1
$ErrorActionPreference = "Stop"

$Root = Split-Path $PSScriptRoot -Parent
$Config = Get-Content "$Root\config\vm-definitions.json" -Raw |
    ConvertFrom-Json

$HostAlias = [string]$Config.esxiHost
$Datastore = [string]$Config.datastore
$RemoteRoot = "/vmfs/volumes/$Datastore"

function Test-RemoteFile([string]$Path) {
    & ssh.exe -o BatchMode=yes $HostAlias "test -f '$Path'"
    return ($LASTEXITCODE -eq 0)
}

function Upload-IfMissing([string]$Local, [string]$Remote) {
    if (Test-RemoteFile $Remote) {
        Write-Host "[SKIP] Already on ESXi: $Remote" -ForegroundColor Green
        return
    }

    if (-not (Test-Path -LiteralPath $Local -PathType Leaf)) {
        throw "Local file missing: $Local"
    }

    Write-Host "[UPLOAD] $Remote" -ForegroundColor Yellow

    & scp.exe -o BatchMode=yes $Local "${HostAlias}:$Remote"

    if ($LASTEXITCODE -ne 0) {
        throw "Upload failed: $Remote"
    }
}

Write-Host "`n=== UBUNTU ISO PREPARATION ===" -ForegroundColor Cyan

$Installer = "$Root\build\installer\ubuntu-autoinstall-amd64.iso"
$RemoteInstaller = "$RemoteRoot/ISO/ubuntu-autoinstall-amd64.iso"

if (-not (Test-RemoteFile $RemoteInstaller)) {
    if (-not (Test-Path $Installer)) {
        & "$PSScriptRoot\Build-UbuntuInstaller.ps1"
        if (-not $?) { throw "Installer build failed." }
    }
& ssh.exe -o BatchMode=yes $HostAlias "mkdir -p '$RemoteRoot/ISO'"

if ($LASTEXITCODE -ne 0) {
    throw "Cannot create remote ISO directory."
}
    Upload-IfMissing $Installer $RemoteInstaller
}
else {
    Write-Host "[SKIP] Installer already on ESXi"
}

$MissingSeeds = @(
    $Config.virtualMachines | Where-Object {
        -not (Test-Path "$Root\autoinstall\$($_.name)\seed.iso")
    }
)

if ($MissingSeeds.Count -gt 0) {
    Write-Host "[PREPARE] Generating missing seed ISOs..."

    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File `
        "$PSScriptRoot\New-UbuntuAutoinstall.ps1"

    if ($LASTEXITCODE -ne 0) {
        throw "Autoinstall configuration generation failed."
    }

    & python.exe "$Root\autoinstall\create_seed.py"

    if ($LASTEXITCODE -ne 0) {
        throw "Seed ISO creation failed."
    }
}
foreach ($VM in $Config.virtualMachines) {
    $Name = [string]$VM.name
    $Local = "$Root\autoinstall\$Name\seed.iso"
    $Remote = "$RemoteRoot/$Name/seed.iso"

    if (-not (Test-RemoteFile $Remote)) {
        & ssh.exe -o BatchMode=yes $HostAlias "mkdir -p '$RemoteRoot/$Name'"
        if ($LASTEXITCODE -ne 0) {
            throw "Cannot create remote directory for $Name"
        }
    }

    Upload-IfMissing $Local $Remote
}

Write-Host "`nISO preparation completed!" -ForegroundColor Green

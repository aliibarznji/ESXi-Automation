
#Requires -Version 5.1
$ErrorActionPreference = "Stop"

$Root = Split-Path $PSScriptRoot -Parent
$ConfigPath = Join-Path $Root "config\vm-definitions.json"
$HelperPath = Join-Path $PSScriptRoot "Upload-ESXiFile.ps1"

try {
    # --------------------------------------------
    # STEP 1: Load and validate configuration
    # --------------------------------------------

    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        throw "Configuration file missing: $ConfigPath"
    }

    if (-not (Test-Path -LiteralPath $HelperPath -PathType Leaf)) {
        throw "Upload helper missing: $HelperPath"
    }

    # Load reusable upload functions.
    . $HelperPath

    $Config = Get-Content -LiteralPath $ConfigPath -Raw |
        ConvertFrom-Json

    $HostAlias = [string]$Config.esxiHost
    $Datastore = [string]$Config.datastore

    if ($HostAlias -notmatch '^[a-zA-Z0-9._-]+$' -or
        $HostAlias.Contains('..')) {
        throw "Invalid ESXi host alias."
    }

    if ($Datastore -notmatch '^[a-zA-Z0-9._-]+$' -or
        $Datastore.Contains('..')) {
        throw "Invalid datastore name."
    }

    if (@($Config.virtualMachines).Count -eq 0) {
        throw "No virtual machines defined in configuration."
    }

    $RemoteRoot = "/vmfs/volumes/$Datastore"

    Write-Host "`n=== UBUNTU ISO PREPARATION ===" -ForegroundColor Cyan

    # --------------------------------------------
    # STEP 2: Prepare Ubuntu installer ISO
    # --------------------------------------------

    $Installer = Join-Path $Root `
        "build\installer\ubuntu-autoinstall-amd64.iso"

    $RemoteInstaller = "$RemoteRoot/ISO/ubuntu-autoinstall-amd64.iso"

    if (Test-ESXiRemoteFile `
        -HostAlias $HostAlias `
        -RemotePath $RemoteInstaller) {

        Write-Host "[SKIP] Installer already on ESXi" -ForegroundColor Green
    }
    else {
        if (-not (Test-Path -LiteralPath $Installer -PathType Leaf)) {
            Write-Host "[BUILD] Creating Ubuntu installer ISO..." -ForegroundColor Yellow

            & powershell.exe -NoProfile -ExecutionPolicy Bypass `
                -File "$PSScriptRoot\Build-UbuntuInstaller.ps1"

            if ($LASTEXITCODE -ne 0) {
                throw "Ubuntu installer build failed."
            }
        }

        & ssh.exe -o BatchMode=yes $HostAlias `
            "mkdir -p '$RemoteRoot/ISO'"

        if ($LASTEXITCODE -ne 0) {
            throw "Cannot create remote ISO directory."
        }

        Send-ESXiFileIfMissing `
            -HostAlias $HostAlias `
            -LocalPath $Installer `
            -RemotePath $RemoteInstaller
    }

    # --------------------------------------------
    # STEP 3: Check local seed ISOs
    # --------------------------------------------

    $MissingSeeds = @(
        $Config.virtualMachines | Where-Object {
            $Name = [string]$_.name

            if ($Name -notmatch '^[a-z][a-z0-9-]{0,62}$') {
                throw "Invalid VM name: $Name"
            }

            $SeedPath = Join-Path $Root "autoinstall\$Name\seed.iso"

            -not (Test-Path -LiteralPath $SeedPath -PathType Leaf)
        }
    )

    if ($MissingSeeds.Count -gt 0) {
        Write-Host "[PREPARE] Generating missing seed ISOs..." -ForegroundColor Yellow

        & powershell.exe -NoProfile -ExecutionPolicy Bypass `
            -File "$PSScriptRoot\New-UbuntuAutoinstall.ps1"

        if ($LASTEXITCODE -ne 0) {
            throw "Autoinstall configuration generation failed."
        }

        & python.exe "$Root\autoinstall\create_seed.py"

        if ($LASTEXITCODE -ne 0) {
            throw "Seed ISO creation failed."
        }
    }
    else {
        Write-Host "[SKIP] All local seed ISOs exist" -ForegroundColor Green
    }

    # --------------------------------------------
    # STEP 4: Upload missing seed ISOs
    # --------------------------------------------

    foreach ($VM in $Config.virtualMachines) {
        $Name = [string]$VM.name

        if ($Name -notmatch '^[a-z][a-z0-9-]{0,62}$') {
            throw "Invalid VM name: $Name"
        }

        $Local = Join-Path $Root "autoinstall\$Name\seed.iso"
        $Remote = "$RemoteRoot/$Name/seed.iso"

        if (Test-ESXiRemoteFile `
            -HostAlias $HostAlias `
            -RemotePath $Remote) {

            Write-Host "[SKIP] Already on ESXi: $Remote" -ForegroundColor Green
            continue
        }

        & ssh.exe -o BatchMode=yes $HostAlias `
            "mkdir -p '$RemoteRoot/$Name'"

        if ($LASTEXITCODE -ne 0) {
            throw "Cannot create remote directory for $Name"
        }

        Send-ESXiFileIfMissing `
            -HostAlias $HostAlias `
            -LocalPath $Local `
            -RemotePath $Remote
    }

    Write-Host "`n[PASS] ISO preparation completed!" -ForegroundColor Green
}
catch {
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

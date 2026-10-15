
#Requires -Version 5.1
$ErrorActionPreference = "Stop"

$Root = Split-Path $PSScriptRoot -Parent
$ConfigPath = Join-Path $Root "config\vm-definitions.json"

try {
    $Config = Get-Content -LiteralPath $ConfigPath -Raw |
        ConvertFrom-Json

    $HostAlias = [string]$Config.esxiHost
    $Datastore = [string]$Config.datastore
    $RemoteRoot = "/vmfs/volumes/$Datastore"

    if ($HostAlias -notmatch '^[a-zA-Z0-9_.-]+$') {
        throw "Invalid ESXi host alias."
    }

    if ($Datastore -notmatch '^[a-zA-Z0-9_.-]+$') {
        throw "Invalid datastore name."
    }

    function Test-RemoteFile([string]$Path) {
        & ssh.exe -o BatchMode=yes $HostAlias "test -f '$Path'"
        $Code = $LASTEXITCODE

        if ($Code -eq 0) {
            return $true
        }

        if ($Code -eq 1) {
            return $false
        }

        throw "Cannot check remote file: $Path (exit $Code)"
    }

    function Ensure-RemoteDirectory([string]$Path) {
        & ssh.exe -o BatchMode=yes $HostAlias "mkdir -p '$Path'"

        if ($LASTEXITCODE -ne 0) {
            throw "Cannot create remote directory: $Path"
        }
    }

    function Upload-IfMissing(
        [string]$Local,
        [string]$Remote
    ) {
        if (Test-RemoteFile $Remote) {
            Write-Host "[SKIP] Already on ESXi: $Remote" -ForegroundColor Green
            return
        }

        if (-not (Test-Path -LiteralPath $Local -PathType Leaf)) {
            throw "Local file missing: $Local"
        }

        $Temp = "$Remote.uploading"

        # Refuse to overwrite an existing temporary upload.
        & ssh.exe -o BatchMode=yes $HostAlias "test ! -e '$Temp'"

        if ($LASTEXITCODE -ne 0) {
            throw "Temporary upload exists or cannot be checked: $Temp"
        }

        Write-Host "[UPLOAD] $Remote" -ForegroundColor Yellow

        # Upload to a temporary filename.
        & scp.exe -o BatchMode=yes $Local "${HostAlias}:$Temp"

        if ($LASTEXITCODE -ne 0) {
            throw "Upload failed. Inspect temporary file: $Temp"
        }

        # Verify uploaded file size.
        $LocalSize = (Get-Item -LiteralPath $Local).Length

        $RemoteSize = & ssh.exe -o BatchMode=yes $HostAlias `
            "stat -c %s '$Temp'"

        if ($LASTEXITCODE -ne 0) {
            throw "Cannot read uploaded file size: $Temp"
        }

        $RemoteSizeText = ([string]($RemoteSize | Select-Object -First 1)).Trim()

        if ($RemoteSizeText -notmatch '^\d+$') {
            throw "Invalid uploaded file size: $RemoteSizeText"
        }

        if ([long]$RemoteSizeText -ne $LocalSize) {
            throw "Uploaded file size mismatch: $Temp"
        }

        # Publish the completed file without replacing an existing one.
        & ssh.exe -o BatchMode=yes $HostAlias `
            "test ! -e '$Remote' && mv '$Temp' '$Remote'"

        if ($LASTEXITCODE -ne 0) {
            throw "Could not publish uploaded file: $Remote"
        }

        Write-Host "[PASS] Uploaded: $Remote" -ForegroundColor Green
    }

    Write-Host "`n=== UBUNTU ISO PREPARATION ===" -ForegroundColor Cyan

    # --------------------------------------------------
    # STEP 1: Prepare Ubuntu installer ISO
    # --------------------------------------------------

    $Installer = Join-Path $Root `
        "build\installer\ubuntu-autoinstall-amd64.iso"

    $RemoteInstaller = "$RemoteRoot/ISO/ubuntu-autoinstall-amd64.iso"

    if (Test-RemoteFile $RemoteInstaller) {
        Write-Host "[SKIP] Installer already on ESXi" -ForegroundColor Green
    }
    else {
        if (-not (Test-Path -LiteralPath $Installer -PathType Leaf)) {
            Write-Host "[BUILD] Creating Ubuntu installer ISO..."

            & powershell.exe -NoProfile -ExecutionPolicy Bypass `
                -File "$PSScriptRoot\Build-UbuntuInstaller.ps1"

            if ($LASTEXITCODE -ne 0) {
                throw "Ubuntu installer build failed."
            }
        }

        Ensure-RemoteDirectory "$RemoteRoot/ISO"

        Upload-IfMissing $Installer $RemoteInstaller
    }

    # --------------------------------------------------
    # STEP 2: Check local seed ISOs
    # --------------------------------------------------

    $MissingSeeds = @(
        $Config.virtualMachines | Where-Object {
            $SeedPath = Join-Path $Root `
                "autoinstall\$($_.name)\seed.iso"

            -not (Test-Path -LiteralPath $SeedPath -PathType Leaf)
        }
    )

    if ($MissingSeeds.Count -gt 0) {
        Write-Host "[PREPARE] Generating missing seed ISOs..."

        & powershell.exe -NoProfile -ExecutionPolicy Bypass `
            -File "$PSScriptRoot\New-UbuntuAutoinstall.ps1" `
            -Root $Root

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

    # --------------------------------------------------
    # STEP 3: Upload missing seed ISOs
    # --------------------------------------------------

    foreach ($VM in $Config.virtualMachines) {
        $Name = [string]$VM.name

        if ($Name -notmatch '^[a-z][a-z0-9-]{0,62}$') {
            throw "Invalid VM name: $Name"
        }

        $Local = Join-Path $Root "autoinstall\$Name\seed.iso"
        $Remote = "$RemoteRoot/$Name/seed.iso"

        if (Test-RemoteFile $Remote) {
            Write-Host "[SKIP] Already on ESXi: $Remote" -ForegroundColor Green
            continue
        }

        Ensure-RemoteDirectory "$RemoteRoot/$Name"

        Upload-IfMissing $Local $Remote
    }

    Write-Host "`nISO preparation completed!" -ForegroundColor Green
}
catch {
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

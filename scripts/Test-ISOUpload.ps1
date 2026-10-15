
#Requires -Version 5.1
$ErrorActionPreference = "Stop"

$HostAlias = "esxi"
$RemoteDir = "/vmfs/volumes/IaC-Datastore"
$Remote = "$RemoteDir/automation-upload-test.txt"
$Temp = "$Remote.uploading"
$Local = Join-Path $env:TEMP "automation-upload-test.txt"

try {
    Write-Host "=== SAFE UPLOAD TEST ===" -ForegroundColor Cyan

    if (Test-Path -LiteralPath $Local) {
        throw "Local test file already exists: $Local"
    }

    [System.IO.File]::WriteAllText($Local, "ESXi automation upload test")

    & ssh.exe -o BatchMode=yes $HostAlias `
        "test ! -e '$Remote' && test ! -e '$Temp'"

    if ($LASTEXITCODE -ne 0) {
        throw "Remote test file already exists or preflight failed."
    }

    & scp.exe -o BatchMode=yes $Local "${HostAlias}:$Temp"

    if ($LASTEXITCODE -ne 0) {
        throw "SCP upload failed."
    }

    $LocalSize = (Get-Item -LiteralPath $Local).Length

    $RemoteSize = & ssh.exe -o BatchMode=yes $HostAlias `
        "stat -c %s '$Temp'"

    if ($LASTEXITCODE -ne 0 -or
        [string]$RemoteSize -notmatch '^\d+$' -or
        [long]$RemoteSize -ne $LocalSize) {
        throw "Upload size verification failed."
    }

    & ssh.exe -o BatchMode=yes $HostAlias `
        "test ! -e '$Remote' && mv '$Temp' '$Remote'"

    if ($LASTEXITCODE -ne 0) {
        throw "Publishing uploaded file failed."
    }

    Write-Host "[PASS] Upload and size verification successful!" -ForegroundColor Green
    Write-Host "Remote test file: $Remote"
}
catch {
    Write-Host "[FAIL] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    if (Test-Path -LiteralPath $Local) {
        Remove-Item -LiteralPath $Local -Force
    }
}

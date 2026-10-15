
#Requires -Version 5.1

function Test-ESXiRemoteFile {
    param(
        [Parameter(Mandatory=$true)][string]$HostAlias,
        [Parameter(Mandatory=$true)][string]$RemotePath
    )

    & ssh.exe -o BatchMode=yes $HostAlias "test -f '$RemotePath'"
    $Code = $LASTEXITCODE

    if ($Code -eq 0) { return $true }
    if ($Code -eq 1) { return $false }

    throw "Remote file check failed: $RemotePath (exit $Code)"
}

function Send-ESXiFileIfMissing {
    param(
        [Parameter(Mandatory=$true)][string]$HostAlias,
        [Parameter(Mandatory=$true)][string]$LocalPath,
        [Parameter(Mandatory=$true)][string]$RemotePath
    )

    if ($HostAlias -notmatch '^[a-zA-Z0-9._-]+$') {
        throw "Invalid ESXi host alias."
    }

    if ($RemotePath -notmatch '^/vmfs/volumes/[a-zA-Z0-9._/-]+$' -or
        $RemotePath.Contains('..')) {
        throw "Unsafe remote path: $RemotePath"
    }

    if (Test-ESXiRemoteFile -HostAlias $HostAlias -RemotePath $RemotePath) {
        Write-Host "[SKIP] Already exists: $RemotePath" -ForegroundColor Green
        return
    }

    if (-not (Test-Path -LiteralPath $LocalPath -PathType Leaf)) {
        throw "Local file missing: $LocalPath"
    }

    $Temp = "$RemotePath.uploading"

    & ssh.exe -o BatchMode=yes $HostAlias `
        "test ! -e '$RemotePath' && test ! -e '$Temp'"

    if ($LASTEXITCODE -ne 0) {
        throw "Remote destination or temporary file already exists."
    }

    Write-Host "[UPLOAD] $RemotePath" -ForegroundColor Yellow

    & scp.exe -o BatchMode=yes $LocalPath "${HostAlias}:$Temp"

    if ($LASTEXITCODE -ne 0) {
        throw "SCP upload failed: $Temp"
    }

    $LocalSize = (Get-Item -LiteralPath $LocalPath).Length

    $RemoteSize = & ssh.exe -o BatchMode=yes $HostAlias `
        "stat -c %s '$Temp'"

    if ($LASTEXITCODE -ne 0 -or
        [string]$RemoteSize -notmatch '^\d+$' -or
        [long]$RemoteSize -ne $LocalSize) {
        throw "Upload size verification failed: $Temp"
    }

    & ssh.exe -o BatchMode=yes $HostAlias `
        "test ! -e '$RemotePath' && mv '$Temp' '$RemotePath'"

    if ($LASTEXITCODE -ne 0) {
        throw "Could not publish uploaded file: $RemotePath"
    }

    Write-Host "[PASS] Uploaded: $RemotePath" -ForegroundColor Green
}

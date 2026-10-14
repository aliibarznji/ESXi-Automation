
$ErrorActionPreference = "Stop"

$ESXiIP = "192.168.50.105"
$Disk = "mpx.vmhba0:C0:T1:L0"
$Datastore = "IaC-Datastore"
$DiskPath = "/vmfs/devices/disks/$Disk"

Write-Host "=== ESXi Storage Automation ===" -ForegroundColor Cyan

function Invoke-ESXi {
    param([string]$Command)

    $Result = @(ssh "root@$ESXiIP" $Command)

    if ($LASTEXITCODE -ne 0) {
        throw "ESXi command failed: $Command"
    }

    return $Result
}

# Step 1: Check existing datastore
Write-Host "`n[1/4] Checking existing datastore..."

$Filesystems = Invoke-ESXi "esxcli storage filesystem list"
$Extents = Invoke-ESXi "esxcli storage vmfs extent list"

$Existing = @($Filesystems | Where-Object {
    $_ -match "\b$([regex]::Escape($Datastore))\b"
})

if ($Existing.Count -gt 0) {
    $MatchingExtent = @($Extents | Where-Object {
        $_ -match "^\s*$([regex]::Escape($Datastore))\s+" -and
        $_ -match [regex]::Escape($Disk)
    })

    if ($MatchingExtent.Count -eq 0) {
        throw "Datastore name exists, but target disk does not match."
    }

    Write-Host "Datastore already exists on the target disk." -ForegroundColor Green
    Write-Host "Skipping provisioning."
    return
}

# Step 2: Validate disk
Write-Host "`n[2/4] Checking target disk..."

$Info = Invoke-ESXi "esxcli storage core device list -d '$Disk'"
$Text = $Info -join "`n"

if ($Text -notmatch '(?m)^\s*Size:\s+40960\s*$') {
    throw "Unexpected disk size."
}

if ($Text -notmatch '(?m)^\s*Is Boot Device:\s+false\s*$') {
    throw "Unsafe disk: boot device check failed."
}

if ($Text -notmatch '(?m)^\s*Device Type:\s+Direct-Access\s*$') {
    throw "Target is not a standard disk."
}

if (($Extents -join "`n").Contains($Disk)) {
    throw "Target disk is already used by another VMFS datastore."
}

$Partitions = Invoke-ESXi "partedUtil getptbl $DiskPath"

if (@($Partitions | Select-Object -Skip 2 |
    Where-Object { $_.Trim() }).Count -gt 0) {
    throw "Disk contains existing partitions."
}

# Step 3: Require explicit confirmation
Write-Host "`n[3/4] Safety checks passed." -ForegroundColor Green
Write-Host "Disk: $Disk"
Write-Host "Datastore: $Datastore"
Write-Host "WARNING: Provisioning will modify the target disk."

$Confirmation = Read-Host "Type CREATE to provision"

if ($Confirmation -cne "CREATE") {
    throw "Operation cancelled."
}

# Step 4: Provisioning intentionally disabled
Write-Host "`n[4/4] Provisioning validation complete."
Write-Host "No disk changes were made." -ForegroundColor Yellow
Write-Host "Destructive operations remain disabled pending final validation."

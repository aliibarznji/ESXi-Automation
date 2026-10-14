
$ErrorActionPreference = "Stop"

$ESXiIP = "192.168.50.105"
$Disk = "mpx.vmhba0:C0:T1:L0"
$Datastore = "IaC-Datastore"
$Existing = ssh "root@$ESXiIP" "esxcli storage filesystem list"

if ($LASTEXITCODE -ne 0) {
    throw "Cannot check existing datastores."
}

if ($Existing -match "IaC-Datastore") {
    Write-Host "IaC-Datastore already exists. Skipping creation." -ForegroundColor Green
    exit 0
}
Write-Host "=== ESXi Storage Automation ===" -ForegroundColor Cyan

# Check target disk information
Write-Host "`n[1/3] Checking disk..."

$Info = ssh "root@$ESXiIP" "esxcli storage core device list -d '$Disk'"

if ($LASTEXITCODE -ne 0) {
    throw "Cannot inspect target disk."
}

$Text = $Info -join "`n"

if ($Text -notmatch 'Size:\s+40960') {
    throw "Unexpected disk size. Stopping."
}

if ($Text -notmatch 'Is Boot Device:\s+false') {
    throw "Disk safety check failed. Stopping."
}

# Check existing partitions
Write-Host "`n[2/3] Checking partitions..."

$Partitions = ssh "root@$ESXiIP" "partedUtil getptbl /vmfs/devices/disks/$Disk"

if ($LASTEXITCODE -ne 0) {
    throw "Cannot inspect partitions."
}

if (($Partitions | Select-Object -Skip 2 | Where-Object { $_.Trim() }).Count -gt 0) {
    throw "Existing partitions detected. Stopping."
}

# Check VMFS usage
Write-Host "`n[3/3] Checking datastore usage..."

$Extents = ssh "root@$ESXiIP" "esxcli storage vmfs extent list"

if ($LASTEXITCODE -ne 0) {
    throw "Cannot inspect VMFS extents."
}

if (($Extents -join "`n").Contains($Disk)) {
    throw "Disk already belongs to a VMFS datastore. Stopping."
}

Write-Host "`nSafety checks passed." -ForegroundColor Green
Write-Host "Target disk: $Disk"
Write-Host "Planned datastore: $Datastore"
$Confirmation = Read-Host "Type CREATE to prepare datastore creation"

if ($Confirmation -cne "CREATE") {
    throw "Operation cancelled."
}

Write-Host "Confirmation received. Disk is ready for provisioning." -ForegroundColor Green
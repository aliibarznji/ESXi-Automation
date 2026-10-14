
$ESXiIP = "192.168.50.105"

Write-Host "=== ESXi Health Check ===" -ForegroundColor Cyan

# Check SSH connectivity
if (-not (Test-NetConnection $ESXiIP -Port 22 -InformationLevel Quiet)) {
    Write-Host "ESXi is unreachable!" -ForegroundColor Red
    exit 1
}

# Commands to execute
$Commands = @(
    "esxcli system version get"
    "esxcli hardware cpu global get"
    "esxcli hardware memory get"
    "esxcli storage filesystem list"
    "vim-cmd vmsvc/getallvms"
)

$Titles = @(
    "ESXi VERSION"
    "CPU INFORMATION"
    "MEMORY INFORMATION"
    "DATASTORES"
    "REGISTERED VIRTUAL MACHINES"
)

for ($i = 0; $i -lt $Commands.Count; $i++) {
    Write-Host "`n=== $($Titles[$i]) ===" -ForegroundColor Yellow

    ssh "root@$ESXiIP" $Commands[$i]

    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Command failed: $($Commands[$i])"
    }
}

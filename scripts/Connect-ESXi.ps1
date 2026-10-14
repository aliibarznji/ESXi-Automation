$ESXiIP = "192.168.50.105"

Write-Host "=== ESXi Automation Lab ==="

# Check SSH connection
Write-Host "Checking SSH connectivity..."

$Result = Test-NetConnection $ESXiIP -Port 22

if ($Result.TcpTestSucceeded) {
    Write-Host "ESXi SSH is reachable" -ForegroundColor Green
} else {
    Write-Host "Cannot connect to ESXi" -ForegroundColor Red
    exit 1
}

# Retrieve ESXi version
Write-Host "Getting ESXi information..."

ssh "root@$ESXiIP" "esxcli system version get"
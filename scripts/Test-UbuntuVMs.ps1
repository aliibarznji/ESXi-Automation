#Requires -Version 5.1
$ErrorActionPreference = "Stop"

$Key = "C:\ESXi-Automation\secrets\ubuntu_admin_ed25519"
$User = "ubuntuadmin"

$VMs = @(
    @{ Name = "ubuntu-01"; IP = "192.168.50.113" }
    @{ Name = "ubuntu-02"; IP = "192.168.50.111" }
    @{ Name = "ubuntu-03"; IP = "192.168.50.112" }
)

if (-not (Test-Path $Key)) {
    throw "Ubuntu SSH private key not found."
}

$Failures = 0

foreach ($VM in $VMs) {
    Write-Host "Checking $($VM.Name)..." -ForegroundColor Cyan

    $Result = & ssh.exe -i $Key `
        -o BatchMode=yes `
        -o ConnectTimeout=5 `
        -o StrictHostKeyChecking=accept-new `
        "$User@$($VM.IP)" "hostname" 2>&1

    if ($LASTEXITCODE -eq 0 -and
        ($Result -join "`n").Trim() -eq $VM.Name) {
        Write-Host "[PASS] $($VM.Name) SSH verified" -ForegroundColor Green
    }
    else {
        Write-Host "[FAIL] $($VM.Name) SSH verification failed" -ForegroundColor Red
        $Failures++
    }
}

if ($Failures -gt 0) {
    throw "$Failures VM health checks failed."
}

Write-Host "All Ubuntu VMs verified!" -ForegroundColor Green

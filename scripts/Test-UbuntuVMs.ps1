#Requires -Version 5.1
$ErrorActionPreference = "Stop"

$ConfigPath = Join-Path $PSScriptRoot "..\config\vm-definitions.json"
$KeyPath = Join-Path $PSScriptRoot "..\secrets\ubuntu_admin_ed25519"
$Config = Get-Content $ConfigPath -Raw | ConvertFrom-Json

$HostAlias = [string]$Config.esxiHost
$Username = "ubuntuadmin"
$Failures = 0

if (-not (Test-Path $KeyPath)) {
    throw "Ubuntu SSH key not found: $KeyPath"
}

Write-Host "`n=== AUTOMATIC UBUNTU VM VERIFICATION ===" -ForegroundColor Cyan

$Registered = & ssh.exe -o BatchMode=yes $HostAlias "vim-cmd vmsvc/getallvms"

if ($LASTEXITCODE -ne 0) {
    throw "Cannot retrieve registered VMs from ESXi."
}

foreach ($VM in $Config.virtualMachines) {
    $Name = [string]$VM.name
    Write-Host "`nChecking $Name..." -ForegroundColor Cyan

    $Pattern = '(?m)^\s*(\d+)\s+' + [regex]::Escape($Name) + '\s+'
    $MatchesFound = [regex]::Matches(($Registered -join "`n"), $Pattern)

    if ($MatchesFound.Count -ne 1) {
        Write-Host "[FAIL] VM missing or duplicate" -ForegroundColor Red
        $Failures++
        continue
    }

    $VMId = $MatchesFound[0].Groups[1].Value

    $GuestInfo = & ssh.exe -o BatchMode=yes $HostAlias "vim-cmd vmsvc/get.guest $VMId"

    if ($LASTEXITCODE -ne 0) {
        Write-Host "[FAIL] Cannot retrieve guest information" -ForegroundColor Red
        $Failures++
        continue
    }

    $IPMatch = [regex]::Match(
        ($GuestInfo -join "`n"),
        '(?m)^   ipAddress = "(\d{1,3}(?:\.\d{1,3}){3})"'
    )

    if (-not $IPMatch.Success) {
        Write-Host "[FAIL] Guest IP unavailable" -ForegroundColor Red
        $Failures++
        continue
    }

    $IP = $IPMatch.Groups[1].Value

    Write-Host "[FOUND] VM ID: $VMId | IP: $IP"

    $Result = & ssh.exe -i $KeyPath `
        -o BatchMode=yes `
        -o ConnectTimeout=10 `
        -o StrictHostKeyChecking=accept-new `
        "$Username@$IP" "hostname" 2>&1

    if ($LASTEXITCODE -eq 0 -and ($Result -join "`n").Trim() -eq $Name) {
        Write-Host "[PASS] $Name SSH verified" -ForegroundColor Green
    }
    else {
        Write-Host "[FAIL] $Name SSH verification failed" -ForegroundColor Red
        $Failures++
    }
}

if ($Failures -gt 0) {
    throw "$Failures VM verification checks failed."
}

Write-Host "`nAll Ubuntu VMs verified successfully!" -ForegroundColor Green

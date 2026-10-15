#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$Deploy, [switch]$Verify
)

$ErrorActionPreference = "Stop"
$ConfigPath = "C:\ESXi-Automation\config\vm-definitions.json"

Write-Host "`n=== ESXi INFRASTRUCTURE AUTOMATION ===" -ForegroundColor Cyan

try {
    $Config = Get-Content $ConfigPath -Raw | ConvertFrom-Json

    Write-Host "[1/3] Checking ESXi connection..."

    & ssh.exe -o BatchMode=yes $Config.esxiHost "vmware -v"
    if ($LASTEXITCODE -ne 0) {
        throw "ESXi connection failed."
    }

    Write-Host "[2/3] Checking registered VMs..."

    $Registered = & ssh.exe $Config.esxiHost "vim-cmd vmsvc/getallvms"
    if ($LASTEXITCODE -ne 0) {
        throw "Cannot retrieve ESXi VMs."
    }

    foreach ($VM in $Config.virtualMachines) {
        $Name = [string]$VM.name

        if ($Registered -match "(?m)^\s*\d+\s+$([regex]::Escape($Name))\s+") {
            Write-Host "[EXISTS] $Name" -ForegroundColor Green
        }
        else {
            Write-Host "[MISSING] $Name" -ForegroundColor Yellow
        }
    }

    if ($Deploy) {
        Write-Host "[3/3] Deploying missing VMs..."

        Write-Host "[PREPARE] Checking Ubuntu installation media..."
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\Prepare-UbuntuISOs.ps1"
        if ($LASTEXITCODE -ne 0) {
            throw "ISO preparation failed."
        }

        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\Deploy-AllVMs.ps1" -Deploy

        if ($LASTEXITCODE -ne 0) {
            throw "VM deployment failed."
        }
    }
    else {
        Write-Host "[3/3] Validation completed. No changes made."
    }

    if ($Verify) {
        Write-Host "[VERIFY] Checking Ubuntu SSH connectivity..."
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\Test-UbuntuVMs.ps1"
        if ($LASTEXITCODE -ne 0) {
            throw "Ubuntu verification failed."
        }
    }

    Write-Host "`nWorkflow completed." -ForegroundColor Green
}
catch {
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}




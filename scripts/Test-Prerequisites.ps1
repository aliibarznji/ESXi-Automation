
#Requires -Version 5.1
# ============================================================
# ESXi VM DEPLOYMENT - PRE-FLIGHT VALIDATION
# Version: 1.0.0
# Windows PowerShell 5.1
# Read-only: does not create, delete or modify ESXi resources
# ============================================================

[CmdletBinding()]
param(
    [string]$ConfigPath = "C:\ESXi-Automation\config\vm-definitions.json"
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$Failures = 0
$Warnings = 0

function Write-Check {
    param(
        [string]$Name,
        [bool]$Passed,
        [string]$Details
    )

    if ($Passed) {
        Write-Host "[PASS] $Name - $Details" -ForegroundColor Green
    }
    else {
        Write-Host "[FAIL] $Name - $Details" -ForegroundColor Red
        $script:Failures++
    }
}

function Invoke-ReadOnlySSH {
    param([string]$Command)

    $result = & ssh.exe `
        -o BatchMode=yes `
        -o ConnectTimeout=10 `
        -o StrictHostKeyChecking=yes `
        $Config.esxiHost `
        $Command 2>&1

    if ($LASTEXITCODE -ne 0) {
        throw "SSH failed: $Command. $result"
    }

    return ($result -join "`n")
}

try {
    Write-Host "=== ESXi DEPLOYMENT PRE-FLIGHT ===" -ForegroundColor Cyan

    # Load configuration
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        throw "Configuration file not found: $ConfigPath"
    }

    $Config = Get-Content -LiteralPath $ConfigPath -Raw |
        ConvertFrom-Json

    if (-not $Config.virtualMachines -or
        @($Config.virtualMachines).Count -eq 0) {
        throw "No virtual machines defined."
    }

    # Restrict values used in remote shell commands
    foreach ($value in @(
        $Config.esxiHost,
        $Config.datastore,
        $Config.network,
        $Config.iso
    )) {
        if ($value -notmatch '^[a-zA-Z0-9._ /-]+$') {
            throw "Unsupported configuration characters: $value"
        }
    }

    # SSH and ESXi
    $version = Invoke-ReadOnlySSH "vmware -v"
    Write-Check "SSH and ESXi" ($version -match 'VMware ESXi 8\.') $version

    # Datastore existence and mount status
    $filesystems = Invoke-ReadOnlySSH "esxcli storage filesystem list"
    $datastoreLine = @(
        $filesystems -split "`n" |
        Where-Object {
            $_ -match "\s$([regex]::Escape($Config.datastore))\s"
        }
    )

    $mounted = $datastoreLine.Count -eq 1 -and
        $datastoreLine[0] -match '\s+true\s+VMFS-6\s+'

    Write-Check "Datastore" $mounted $Config.datastore

    # ISO file
    $isoPath = "/vmfs/volumes/$($Config.datastore)/$($Config.iso)"

    $isoCheck = Invoke-ReadOnlySSH "test -f '$isoPath' && echo ISO_FOUND"

    Write-Check "Ubuntu ISO" ($isoCheck -eq "ISO_FOUND") $isoPath

    # Network
    $networks = Invoke-ReadOnlySSH `
        "esxcli network vswitch standard portgroup list"

    $networkExists = @(
        $networks -split "`n" |
        Where-Object {
            $_ -match "^\s*$([regex]::Escape($Config.network))\s+"
        }
    ).Count -eq 1

    Write-Check "VM Network" $networkExists $Config.network

    # Existing VM inventory
    $inventory = Invoke-ReadOnlySSH "vim-cmd vmsvc/getallvms"

    foreach ($vm in $Config.virtualMachines) {
        if ($vm.name -notmatch '^[a-zA-Z0-9_-]+$') {
            throw "Invalid VM name: $($vm.name)"
        }

        $exists = $inventory -match (
            "(?m)^\s*\d+\s+" +
            [regex]::Escape($vm.name) +
            "\s+"
        )

        Write-Check "VM name available" (-not $exists) $vm.name

        $resourcesValid = (
            $vm.cpu -ge 1 -and
            $vm.cpu -le 2 -and
            $vm.memoryMB -ge 1024 -and
            $vm.memoryMB -le 4096 -and
            $vm.diskGB -ge 8 -and
            $vm.diskGB -le 20
        )

        Write-Check "VM resource limits" $resourcesValid $vm.name

        # Check VM directory does not already exist.
        $vmPath = "/vmfs/volumes/$($Config.datastore)/$($vm.name)"

        $directoryCheck = Invoke-ReadOnlySSH `
            "if test -e '$vmPath'; then echo EXISTS; else echo ABSENT; fi"

        Write-Check "VM directory available" `
            ($directoryCheck -eq "ABSENT") $vmPath
    }

    Write-Host ""
    Write-Host "Failures: $Failures" -ForegroundColor Yellow

    if ($Failures -gt 0) {
        exit 1
    }

    Write-Host "PRE-FLIGHT PASSED" -ForegroundColor Green
    exit 0
}
catch {
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

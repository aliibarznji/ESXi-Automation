
#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$Deploy,
    [string]$ConfigPath = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$ProjectRoot = Split-Path $PSScriptRoot -Parent

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $ProjectRoot 'config\vm-definitions.json'
}

function Invoke-ESXi {
    param([Parameter(Mandatory=$true)][string]$Command)

    $result = & ssh.exe -o BatchMode=yes -o ConnectTimeout=10 `
        $script:HostAlias $Command 2>&1

    if ($LASTEXITCODE -ne 0) {
        throw "ESXi command failed: $Command`n$($result -join "`n")"
    }

    return ($result -join "`n")
}

function Get-RegisteredVMs {
    return (Invoke-ESXi 'vim-cmd vmsvc/getallvms')
}

function Get-VMId {
    param([Parameter(Mandatory=$true)][string]$Name)

    $rows = (Get-RegisteredVMs) -split "`n"

    $pattern = '^\s*(\d+)\s+' + [regex]::Escape($Name) + '\s+'

    $matches = @($rows | Where-Object { $_ -match $pattern })

    if ($matches.Count -gt 1) {
        throw "Duplicate registered VM name: $Name"
    }

    if ($matches.Count -eq 0) {
        return $null
    }

    return [int]([regex]::Match($matches[0], $pattern).Groups[1].Value)
}

function Assert-RemoteFile {
    param([Parameter(Mandatory=$true)][string]$Path)

    [void](Invoke-ESXi "test -f '$Path'")
}

function Make-VMX {
    param(
        [Parameter(Mandatory=$true)]$VM,
        [Parameter(Mandatory=$true)][string]$ISOPath,
        [Parameter(Mandatory=$true)][string]$SeedPath
    )

    $name = [string]$VM.name
    $mem = [int]$VM.memoryMB
    $cpu = [int]$VM.cpu
    $network = [string]$script:Config.network

    return @"
.encoding = "UTF-8"
config.version = "8"
virtualHW.version = "20"
displayName = "$name"
guestOS = "ubuntu-64"
firmware = "efi"
efi.secureBoot.enabled = "FALSE"
numvcpus = "$cpu"
memsize = "$mem"
pciBridge0.present = "TRUE"
pciBridge4.present = "TRUE"
pciBridge4.virtualDev = "pcieRootPort"
pciBridge4.functions = "8"
pciBridge5.present = "TRUE"
pciBridge5.virtualDev = "pcieRootPort"
pciBridge5.functions = "8"
pciBridge6.present = "TRUE"
pciBridge6.virtualDev = "pcieRootPort"
pciBridge6.functions = "8"
pciBridge7.present = "TRUE"
pciBridge7.virtualDev = "pcieRootPort"
pciBridge7.functions = "8"
scsi0.present = "TRUE"
scsi0.virtualDev = "lsilogic"
scsi0:0.present = "TRUE"
scsi0:0.fileName = "$name.vmdk"
scsi0:0.deviceType = "scsi-hardDisk"
ethernet0.present = "TRUE"
ethernet0.virtualDev = "e1000e"
ethernet0.networkName = "$network"
ethernet0.addressType = "generated"
ethernet0.startConnected = "TRUE"
sata0.present = "TRUE"
sata0:0.present = "TRUE"
sata0:0.deviceType = "cdrom-image"
sata0:0.fileName = "$ISOPath"
sata0:0.startConnected = "TRUE"
sata0:1.present = "TRUE"
sata0:1.deviceType = "cdrom-image"
sata0:1.fileName = "$SeedPath"
sata0:1.startConnected = "TRUE"
tools.syncTime = "TRUE"
"@
}

try {
    # --------------------------------------------------
    # STEP 1: Load upload helper and configuration
    # --------------------------------------------------

    $HelperPath = Join-Path $PSScriptRoot 'Upload-ESXiFile.ps1'

    if (-not (Test-Path -LiteralPath $HelperPath -PathType Leaf)) {
        throw "Missing upload helper: $HelperPath"
    }

    . $HelperPath

    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        throw "Missing configuration: $ConfigPath"
    }

    $script:Config = Get-Content -LiteralPath $ConfigPath -Raw |
        ConvertFrom-Json

    $script:HostAlias = [string]$Config.esxiHost
    $ds = [string]$Config.datastore
    $network = [string]$Config.network
    $vms = @($Config.virtualMachines)

    if ($script:HostAlias -notmatch '^[a-zA-Z0-9._-]+$' -or
        $script:HostAlias.Contains('..')) {
        throw 'Invalid ESXi host alias.'
    }

    if ($ds -notmatch '^[a-zA-Z0-9._-]+$' -or $ds.Contains('..')) {
        throw 'Invalid datastore name.'
    }

    if ([string]::IsNullOrWhiteSpace($network) -or
        $network -match '[\r\n"]') {
        throw 'Invalid network name.'
    }

    if ($vms.Count -ne 3) {
        throw 'Exactly three VMs required.'
    }

    if (@($vms.name | Select-Object -Unique).Count -ne 3) {
        throw 'Duplicate VM names.'
    }

    foreach ($vm in $vms) {
        if ([string]$vm.name -notmatch '^ubuntu-0[1-3]$') {
            throw "Invalid VM name: $($vm.name)"
        }

        if ([int]$vm.cpu -lt 1 -or
            [int]$vm.memoryMB -lt 1024 -or
            [int]$vm.diskGB -lt 8) {
            throw "Invalid resources: $($vm.name)"
        }
    }

    $root = "/vmfs/volumes/$ds"
    $installer = "$root/ISO/ubuntu-autoinstall-amd64.iso"

    # --------------------------------------------------
    # STEP 2: Validate ESXi and installation media
    # --------------------------------------------------

    Write-Host "`n=== THREE-VM ESXi DEPLOYMENT ===" -ForegroundColor Cyan

    Write-Host (Invoke-ESXi 'vmware -v')

    Assert-RemoteFile $installer

    $pg = Invoke-ESXi 'esxcli network vswitch standard portgroup list'

    if ($pg -notmatch [regex]::Escape($network)) {
        throw "Missing port group: $network"
    }

    foreach ($vm in $vms) {
        Assert-RemoteFile "$root/$($vm.name)/seed.iso"
    }

    Write-Host '[PASS] ESXi, installer, network and seed ISOs validated.' `
        -ForegroundColor Green

    if (-not $Deploy) {
        Write-Host 'Validation only. Add -Deploy to provision.'
        return
    }

    # --------------------------------------------------
    # STEP 3: Check all VM names before creating anything
    # --------------------------------------------------

    $registered = Get-RegisteredVMs

    foreach ($vm in $vms) {
        $name = [string]$vm.name
        $id = Get-VMId $name

        if ($null -ne $id) {
            Write-Host "[EXISTS] $name registered as VM ID $id" `
                -ForegroundColor Yellow

            $state = Invoke-ESXi "vim-cmd vmsvc/power.getstate $id"
            Write-Host "         $($state -replace "`n", ' | ')"
            continue
        }

        $dir = "$root/$name"
        $vmxRemote = "$dir/$name.vmx"
        $diskRemote = "$dir/$name.vmdk"

        # A missing VM may only be created in its existing seed folder
        # when no VMX or disk is present.
        & ssh.exe -o BatchMode=yes $script:HostAlias `
            "test -d '$dir' && test ! -e '$vmxRemote' && test ! -e '$diskRemote'"

        if ($LASTEXITCODE -ne 0) {
            throw "Unsafe VM folder or existing files for $name. Refusing deployment."
        }
    }

    # --------------------------------------------------
    # STEP 4: Create only missing VMs
    # --------------------------------------------------

    foreach ($vm in $vms) {
        $name = [string]$vm.name
        $id = Get-VMId $name

        if ($null -ne $id) {
            Write-Host "[SKIP] Preserving existing VM: $name" `
                -ForegroundColor Green
            continue
        }

        $dir = "$root/$name"
        $vmxRemote = "$dir/$name.vmx"
        $diskRemote = "$dir/$name.vmdk"

        $localDir = Join-Path $ProjectRoot 'build\vmx'

        if (-not (Test-Path -LiteralPath $localDir)) {
            New-Item -ItemType Directory -Path $localDir -Force |
                Out-Null
        }

        $local = Join-Path $localDir "$name.deploy.vmx"

        $content = Make-VMX `
            -VM $vm `
            -ISOPath $installer `
            -SeedPath "$dir/seed.iso"

        [System.IO.File]::WriteAllText(
            $local,
            $content,
            [System.Text.Encoding]::ASCII
        )

        Write-Host "[CREATE] $name" -ForegroundColor Cyan

        # Recheck before creating a disk.
        & ssh.exe -o BatchMode=yes $script:HostAlias `
            "test -d '$dir' && test ! -e '$vmxRemote' && test ! -e '$diskRemote'"

        if ($LASTEXITCODE -ne 0) {
            throw "VM files appeared before creation: $name"
        }

        [void](Invoke-ESXi `
            "vmkfstools -c $([int]$vm.diskGB)G -d thin '$diskRemote'")

        # Upload the VMX through our shared helper.
        Send-ESXiFileIfMissing `
            -HostAlias $script:HostAlias `
            -LocalPath $local `
            -RemotePath $vmxRemote

        # Register only the newly created VM.
        $id = Get-VMId $name

        if ($null -eq $id) {
            [void](Invoke-ESXi "vim-cmd solo/registervm '$vmxRemote'")
            $id = Get-VMId $name
        }

        if ($null -eq $id) {
            throw "VM registration failed: $name"
        }

        Write-Host "[REGISTERED] $name -> VM ID $id" `
            -ForegroundColor Green

        # Only newly created VMs are powered on.
        [void](Invoke-ESXi "vim-cmd vmsvc/power.on $id")

        Write-Host "[POWER] $name powered on" -ForegroundColor Green
    }

    Write-Host "`n=== DEPLOYMENT PASS COMPLETE ===" `
        -ForegroundColor Cyan

    Write-Host 'Verify Ubuntu installation and SSH separately.' `
        -ForegroundColor Yellow
}
catch {
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

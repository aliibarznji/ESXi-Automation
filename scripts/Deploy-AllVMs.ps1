#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$Deploy,
    [string]$ConfigPath = 'C:\ESXi-Automation\config\vm-definitions.json'
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Invoke-ESXi([string]$Command) {
    $result = & ssh.exe -o BatchMode=yes -o ConnectTimeout=10 $script:HostAlias $Command 2>&1
    if ($LASTEXITCODE -ne 0) { throw "ESXi command failed: $Command`n$($result -join "`n")" }
    return ($result -join "`n")
}
function Upload-VMX([string]$LocalFile, [string]$RemoteFile) {
    & scp.exe -o BatchMode=yes $LocalFile "${script:HostAlias}:$RemoteFile"
    if ($LASTEXITCODE -ne 0) { throw "SCP failed: $RemoteFile" }
}
function Get-RegisteredVMs {
    return (Invoke-ESXi 'vim-cmd vmsvc/getallvms')
}
function Get-VMId([string]$Name) {
    $rows = (Get-RegisteredVMs) -split "`n"
    $matches = @($rows | Where-Object { $_ -match ('^\s*\d+\s+' + [regex]::Escape($Name) + '\s+') })
    if ($matches.Count -gt 1) { throw "Duplicate registered VM name: $Name" }
    if ($matches.Count -eq 0) { return $null }
    return [int]([regex]::Match($matches[0], '^\s*(\d+)')).Groups[1].Value
}
function Assert-RemoteFile([string]$Path) {
    [void](Invoke-ESXi "test -f '$Path'")
}
function Make-VMX($VM, [string]$ISOPath, [string]$SeedPath) {
    $name = [string]$VM.name
    $mem = [int]$VM.memoryMB
    $cpu = [int]$VM.cpu
    $network = [string]$script:Config.network
    # Root ports are required for PCIe devices on VMX hardware version 20.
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
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) { throw "Missing config: $ConfigPath" }
    $script:Config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
    $script:HostAlias = [string]$Config.esxiHost
    $ds = [string]$Config.datastore
    $vms = @($Config.virtualMachines)
    if ($vms.Count -ne 3) { throw 'Exactly three VMs required.' }
    if (@($vms.name | Select-Object -Unique).Count -ne 3) { throw 'Duplicate VM names.' }
    foreach ($vm in $vms) {
        if ($vm.name -notmatch '^ubuntu-0[1-3]$') { throw "Invalid VM name: $($vm.name)" }
        if ([int]$vm.cpu -lt 1 -or [int]$vm.memoryMB -lt 1024 -or [int]$vm.diskGB -lt 8) { throw "Invalid resources: $($vm.name)" }
    }
    $root = "/vmfs/volumes/$ds"
    $installer = "$root/ISO/ubuntu-autoinstall-amd64.iso"
    Write-Host '=== THREE-VM ESXi DEPLOYMENT ===' -ForegroundColor Cyan
    Write-Host (Invoke-ESXi 'vmware -v')
    Assert-RemoteFile $installer
    $pg = Invoke-ESXi 'esxcli network vswitch standard portgroup list'
    if ($pg -notmatch [regex]::Escape([string]$Config.network)) { throw "Missing port group: $($Config.network)" }
    foreach ($vm in $vms) { Assert-RemoteFile "$root/$($vm.name)/seed.iso" }
    Write-Host '[PASS] ESXi, installer, network and three seed ISOs validated.' -ForegroundColor Green
    if (-not $Deploy) { Write-Host 'Validation only. Add -Deploy to provision.'; return }

    foreach ($vm in $vms) {
        $name = [string]$vm.name
        $dir = "$root/$name"
        $vmxRemote = "$dir/$name.vmx"
        $diskRemote = "$dir/$name.vmdk"
        $id = Get-VMId $name
        if ($null -ne $id) {
            Write-Host "[EXISTS] $name is registered as VM ID $id. Preserving VMX and disk." -ForegroundColor Yellow
            $state = Invoke-ESXi "vim-cmd vmsvc/power.getstate $id"
            Write-Host "         $($state -replace "`n", ' | ')"
            # Do not auto-start an existing VM with unverified hardware/installation state.
            continue
        }
        # Never adopt or overwrite an unregistered VMX or existing disk automatically.
        & ssh.exe -o BatchMode=yes $script:HostAlias "test ! -e '$vmxRemote' && test ! -e '$diskRemote' && test -d '$dir'"
        if ($LASTEXITCODE -ne 0) { throw "Existing files or missing VM folder for $name. Refusing to overwrite." }
        $localDir = 'C:\ESXi-Automation\build\vmx'
        if (-not (Test-Path $localDir)) { New-Item -ItemType Directory -Path $localDir -Force | Out-Null }
        $local = Join-Path $localDir "$name.deploy.vmx"
        $content = Make-VMX $vm $installer "$dir/seed.iso"
        [System.IO.File]::WriteAllText($local, $content, [System.Text.Encoding]::ASCII)
        Write-Host "[CREATE] ${name}: disk $($vm.diskGB)G (thin), RAM $($vm.memoryMB) MB" -ForegroundColor Cyan
        [void](Invoke-ESXi "vmkfstools -c $([int]$vm.diskGB)G -d thin '$diskRemote'")
        Upload-VMX $local $vmxRemote
        $id = Get-VMId $name
        if ($null -eq $id) {
            $reg = Invoke-ESXi "vim-cmd solo/registervm '$vmxRemote'"
            $id = Get-VMId $name
            if ($null -eq $id) { throw "Registration failed for $name. Output: $reg" }
        }
        Write-Host "[REGISTERED] $name -> VM ID $id" -ForegroundColor Green
        # Start only newly created VMs. A power-on failure is not an installation failure.
        $on = Invoke-ESXi "vim-cmd vmsvc/power.on $id"
        Write-Host "[POWER] $name -> $on" -ForegroundColor Green
    }
    Write-Host '=== VM DEPLOYMENT PASS COMPLETE ===' -ForegroundColor Cyan
    Write-Host 'Registration/power-on does not prove Ubuntu autoinstall finished. Verify guest console and SSH.' -ForegroundColor Yellow
}
catch {
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}


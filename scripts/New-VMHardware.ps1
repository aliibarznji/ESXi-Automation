#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$ConfigPath = "C:\ESXi-Automation\config\vm-definitions.json",
    [string]$OutputDirectory = "C:\ESXi-Automation\build\vmx"
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$Config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json

if (@($Config.virtualMachines).Count -ne 3) {
    throw "Expected exactly three VM definitions."
}

$Names = @($Config.virtualMachines | ForEach-Object { $_.name })
if (@($Names | Select-Object -Unique).Count -ne 3) {
    throw "Duplicate VM names."
}

New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null

foreach ($VM in $Config.virtualMachines) {
    if ($VM.name -notmatch '^ubuntu-0[1-3]$') {
        throw "Invalid VM name."
    }

    if ($VM.cpu -ne 1 -or $VM.memoryMB -ne 1536 -or $VM.diskGB -ne 8) {
        throw "Unexpected resources for $($VM.name)."
    }

    $Name = $VM.name
    $Network = $Config.network
    $Datastore = $Config.datastore

    foreach ($Value in @($Name, $Network, $Datastore)) {
        if ($Value -notmatch '^[A-Za-z0-9 _.-]+$') {
            throw "Unsafe configuration value."
        }
    }

    $SeedPath = "/vmfs/volumes/$Datastore/$Name/seed.iso"
    $InstallerPath = "/vmfs/volumes/$Datastore/$($Config.iso)"

    $VMX = @"
.encoding = "UTF-8"
config.version = "8"
virtualHW.version = "20"
displayName = "$Name"
guestOS = "ubuntu-64"

firmware = "efi"

numvcpus = "$($VM.cpu)"
memsize = "$($VM.memoryMB)"

scsi0.present = "TRUE"
scsi0.virtualDev = "lsilogic"
scsi0:0.present = "TRUE"
scsi0:0.fileName = "$Name.vmdk"
scsi0:0.deviceType = "scsi-hardDisk"

ethernet0.present = "TRUE"
ethernet0.virtualDev = "vmxnet3"
ethernet0.networkName = "$Network"
ethernet0.connectionType = "bridged"
ethernet0.addressType = "generated"
ethernet0.startConnected = "TRUE"

sata0.present = "TRUE"
sata0:0.present = "TRUE"
sata0:0.deviceType = "cdrom-image"
sata0:0.fileName = "$InstallerPath"
sata0:0.startConnected = "TRUE"

sata0:1.present = "TRUE"
sata0:1.deviceType = "cdrom-image"
sata0:1.fileName = "$SeedPath"
sata0:1.startConnected = "TRUE"

tools.syncTime = "TRUE"
"@

    $Path = Join-Path $OutputDirectory "$Name.vmx"
    Set-Content -LiteralPath $Path -Value $VMX -Encoding ASCII

    Write-Host "[CREATED] $Path" -ForegroundColor Green
}

Write-Host "`nAll three VMX hardware configurations generated." -ForegroundColor Cyan
Write-Host "No changes were made to ESXi." -ForegroundColor Yellow

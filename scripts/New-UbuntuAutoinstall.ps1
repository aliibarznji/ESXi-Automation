#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Root = 'C:\ESXi-Automation',
    [string]$AdminUser = 'ubuntuadmin'
)
$ErrorActionPreference = 'Stop'

$configPath = Join-Path $Root 'config\vm-definitions.json'
$keyPath = Join-Path $Root 'secrets\ubuntu_admin_ed25519.pub'
if (-not (Test-Path -LiteralPath $configPath)) { throw "Missing configuration: $configPath" }
if (-not (Test-Path -LiteralPath $keyPath)) { throw "Missing SSH public key: $keyPath" }
if ($AdminUser -cnotmatch '^[a-z_][a-z0-9_-]*$') { throw 'AdminUser must be a simple lowercase Linux username.' }

$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
$vms = @($config.virtualMachines)
if ($vms.Count -ne 3) { throw "Expected exactly three VMs; found $($vms.Count)." }
$names = @($vms | ForEach-Object { $_.name })
if (@($names | Select-Object -Unique).Count -ne $names.Count) { throw 'Duplicate VM names in configuration.' }
foreach ($vm in $vms) {
    if ($vm.name -cnotmatch '^[a-z][a-z0-9-]{0,62}$') { throw "Invalid VM name: $($vm.name)" }
}

$publicKey = (Get-Content -LiteralPath $keyPath -Raw).Trim()
if ($publicKey -notmatch '^ssh-ed25519 [A-Za-z0-9+/=]+(?:\s+[^\r\n]+)?$') { throw 'SSH public key is not a valid single-line Ed25519 public key.' }

# A random, unrecoverable password is required by the autoinstall identity schema.
# SSH password login is disabled. The random password is never printed or saved.
# Windows Python lacks the Unix crypt module. Use OpenSSL, if available, to hash
# an unpredictable password without ever writing its plaintext to disk.
$openssl = Get-Command openssl.exe -ErrorAction SilentlyContinue
if (-not $openssl) {
    throw 'OpenSSL CLI is required for SHA-512 password hashing. Install OpenSSL or use a trusted Linux crypt hash generator. No files were changed.'
}
$randomBytes = New-Object byte[] 48
$rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
try { $rng.GetBytes($randomBytes) } finally { $rng.Dispose() }
$randomPassword = [Convert]::ToBase64String($randomBytes)
try {
    $passwordHash = $randomPassword | & $openssl.Source passwd -6 -stdin
} finally {
    $randomPassword = $null
    [Array]::Clear($randomBytes, 0, $randomBytes.Length)
}
if ($LASTEXITCODE -ne 0 -or $passwordHash -notmatch '^\$6\$') { throw 'Failed to generate SHA-512 password hash.' }

foreach ($vm in $vms) {
    $folder = Join-Path (Join-Path $Root 'autoinstall') $vm.name
    if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
    $userDataPath = Join-Path $folder 'user-data'
    $metaDataPath = Join-Path $folder 'meta-data'
    $HasUserData = Test-Path -LiteralPath $userDataPath -PathType Leaf
$HasMetaData = Test-Path -LiteralPath $metaDataPath -PathType Leaf

if ($HasUserData -and $HasMetaData) {
    Write-Host "[SKIP] $($vm.name): configuration already exists" -ForegroundColor Green
    continue
}

if ($HasUserData -or $HasMetaData) {
    throw "Incomplete configuration for $($vm.name). Manual review required."
}

    foreach ($path in @($userDataPath, $metaDataPath)) {
        if (Test-Path -LiteralPath $path) {
            Copy-Item -LiteralPath $path -Destination ($path + '.backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) -ErrorAction Stop
        }
    }
    $userData = @"
#cloud-config
autoinstall:
  version: 1
  identity:
    hostname: $($vm.name)
    username: $AdminUser
    password: '$passwordHash'
  ssh:
    install-server: true
    allow-pw: false
    authorized-keys:
      - '$publicKey'
  network:
    version: 2
    ethernets:
      all-en:
        match:
          name: 'en*'
        dhcp4: true
  storage:
    layout:
      name: direct
  user-data:
    ssh_pwauth: false
    disable_root: true
"@
    $metaData = "instance-id: $($vm.name)`nlocal-hostname: $($vm.name)`n"
    # ASCII ensures LF-only files on Windows PowerShell 5.1.
    [System.IO.File]::WriteAllText($userDataPath, ($userData.TrimEnd() + "`n"), [System.Text.Encoding]::ASCII)
    [System.IO.File]::WriteAllText($metaDataPath, $metaData, [System.Text.Encoding]::ASCII)
    Write-Host "[CREATED] $($vm.name): user-data, meta-data" -ForegroundColor Green
}
Write-Host 'Autoinstall YAML prepared. Seed ISOs and bootable installer ISO still need building.' -ForegroundColor Cyan

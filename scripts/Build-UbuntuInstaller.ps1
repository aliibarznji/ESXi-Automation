#Requires -Version 5.1
[CmdletBinding()]
param([string]$Root = 'C:\ESXi-Automation')
$ErrorActionPreference = 'Stop'
$source = Join-Path $Root 'ISO\ubuntu-26.04.1-live-server-amd64.iso'
$grub = Join-Path $Root 'build\installer\grub.cfg'
$outDir = Join-Path $Root 'build\installer'
$output = Join-Path $outDir 'ubuntu-autoinstall-amd64.iso'
$bash = 'C:\msys64\usr\bin\bash.exe'
foreach ($file in @($source,$grub,$bash)) { if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing required file: $file" } }
if (Test-Path -LiteralPath $output) { throw "Output already exists: $output. Move it away first to prevent accidental overwrite." }
$grubText = [IO.File]::ReadAllText($grub)
if ($grubText -notmatch 'linux\s+/casper/vmlinuz\s+autoinstall\s+ds=nocloud\s+---') { throw 'GRUB configuration does not contain expected unattended kernel parameters.' }
# xorriso is run directly, avoiding MSYS2 shell quoting and path conversion issues.
$xorriso = 'C:\msys64\usr\bin\xorriso.exe'
if (-not (Test-Path -LiteralPath $xorriso)) { throw "Missing xorriso: $xorriso" }
function Convert-ToMsysPath([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path)
    if ($full -notmatch '^([A-Za-z]):\\(.*)$') { throw "Expected a Windows drive path: $full" }
    return ('/' + $matches[1].ToLowerInvariant() + '/' + $matches[2].Replace('\','/'))
}
$srcUnix = Convert-ToMsysPath $source
$grubUnix = Convert-ToMsysPath $grub
$outUnix = Convert-ToMsysPath $output
Write-Host '[1/3] Inspecting original ISO boot configuration...'
& $xorriso -indev $srcUnix -report_el_torito plain
if ($LASTEXITCODE -ne 0) { throw 'Could not inspect original ISO boot records.' }
Write-Host '[2/3] Creating modified ISO and replaying original boot equipment...'
# -boot_image any replay regenerates boot structures based on original ISO metadata.
& $xorriso -indev $srcUnix -outdev $outUnix -overwrite on -map $grubUnix /boot/grub/grub.cfg -boot_image any replay -commit -end
if ($LASTEXITCODE -ne 0) { throw 'ISO build failed. Do not deploy this installer.' }
if (-not (Test-Path -LiteralPath $output)) { throw 'ISO build returned success but output file is missing.' }
Write-Host '[3/3] Inspecting new ISO boot configuration...'
& $xorriso -indev $outUnix -report_el_torito plain
if ($LASTEXITCODE -ne 0) { throw 'Generated ISO boot records could not be inspected.' }
# Verify the replacement GRUB file exists in the ISO, without dumping credentials.
& $xorriso -indev $outUnix -find /boot/grub/grub.cfg -exec report_lba --
if ($LASTEXITCODE -ne 0) { throw 'Unable to verify GRUB file in generated ISO.' }
Write-Host "[CREATED] $output" -ForegroundColor Green
Write-Warning 'Boot records were inspected, but successful UEFI boot and unattended installation must still be tested in a disposable VM. Do not deploy against existing disks.'

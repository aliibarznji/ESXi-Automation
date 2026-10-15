
#Requires -Version 5.1
# ============================================================
# ESXi COMMON AUTOMATION MODULE
# Version: 1.1.0
# Windows PowerShell: 5.1
# VMware ESXi: 8.x
#
# PURPOSE:
# - Execute remote ESXi commands using SSH keys
# - Detect command failures
# - Apply execution timeouts
# - Record automation logs
# - Test ESXi connectivity
#
# IMPORTANT:
# This module does not change ESXi infrastructure itself.
# Remote commands supplied by callers may make changes.
# ============================================================

Set-StrictMode -Version Latest

$script:LogDirectory = "C:\ESXi-Automation\logs"
$script:LogFile = Join-Path $script:LogDirectory "automation.log"

# ------------------------------------------------------------
# FUNCTION 1: Write automation logs
# ------------------------------------------------------------

function Write-ESXiLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Message,

        [ValidateSet("INFO", "WARN", "ERROR")]
        [string]$Level = "INFO"
    )

    if (-not (Test-Path -LiteralPath $script:LogDirectory)) {
        New-Item -ItemType Directory `
            -Path $script:LogDirectory `
            -Force -ErrorAction Stop | Out-Null
    }

    $timestamp = Get-Date -Format "yyyy-MM-ddTHH:mm:ss.fffK"
    $safeMessage = $Message -replace '[\r\n]+', ' '
    $entry = "[$timestamp] [$Level] $safeMessage"

    Add-Content -LiteralPath $script:LogFile `
        -Value $entry -Encoding UTF8 -ErrorAction Stop
}

# ------------------------------------------------------------
# FUNCTION 2: Execute an ESXi command
# ------------------------------------------------------------

function Invoke-ESXiCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Command,

        [ValidatePattern('^[a-zA-Z0-9._-]+$')]
        [string]$HostAlias = "esxi",

        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )

    $sshPath = (Get-Command ssh.exe -ErrorAction Stop).Source

    # Construct SSH arguments as one Windows command line.
    # The host alias and command are passed to ssh.exe.
    # Only use trusted, reviewed remote commands.
    $sshArguments = @(
        "-o BatchMode=yes",
        "-o ConnectTimeout=10",
        "-o ConnectionAttempts=1",
        "-o StrictHostKeyChecking=yes",
        $HostAlias,
        $Command
    ) -join " "

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $sshPath
    $startInfo.Arguments = $sshArguments
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo

    try {
        Write-ESXiLog -Message "Starting SSH command on $HostAlias"

        if (-not $process.Start()) {
            throw "Could not start SSH process."
        }

        # Read stdout/stderr concurrently to avoid pipe deadlocks.
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()

        $completed = $process.WaitForExit($TimeoutSeconds * 1000)

        if (-not $completed) {
            try {
                $process.Kill()
                $process.WaitForExit()
            }
            catch {
                # Preserve the original timeout failure.
            }

            throw "SSH command timed out after $TimeoutSeconds seconds."
        }

        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()

        $exitCode = $process.ExitCode

        if ($exitCode -ne 0) {
            $details = $stderr.Trim()

            if ([string]::IsNullOrWhiteSpace($details)) {
                $details = $stdout.Trim()
            }

            throw "SSH command failed (exit code $exitCode): $details"
        }

        Write-ESXiLog -Message "SSH command succeeded on $HostAlias"

        return $stdout.TrimEnd()
    }
    catch {
        $errorMessage = $_.Exception.Message

        try {
            Write-ESXiLog -Level ERROR `
                -Message "SSH operation failed on ${HostAlias}: $errorMessage"
        }
        catch {
            Write-Warning "Unable to write ESXi error log."
        }

        throw
    }
    finally {
        $process.Dispose()
    }
}

# ------------------------------------------------------------
# FUNCTION 3: Test ESXi connectivity
# ------------------------------------------------------------

function Test-ESXiConnection {
    [CmdletBinding()]
    param(
        [string]$HostAlias = "esxi"
    )

    try {
        $hostname = Invoke-ESXiCommand `
            -Command "hostname" `
            -HostAlias $HostAlias `
            -TimeoutSeconds 20

        if ([string]::IsNullOrWhiteSpace($hostname)) {
            throw "ESXi returned an empty hostname."
        }

        Write-ESXiLog -Message "Connection test passed on $HostAlias"

        [pscustomobject]@{
            HostAlias = $HostAlias
            Hostname  = $hostname.Trim()
            Connected = $true
            CheckedAt = Get-Date
        }
    }
    catch {
        Write-Warning "ESXi connection test failed: $($_.Exception.Message)"

        [pscustomobject]@{
            HostAlias = $HostAlias
            Hostname  = $null
            Connected = $false
            CheckedAt = Get-Date
        }
    }
}

# ------------------------------------------------------------
# Export functions
# ------------------------------------------------------------

Export-ModuleMember -Function @(
    "Write-ESXiLog",
    "Invoke-ESXiCommand",
    "Test-ESXiConnection"
)

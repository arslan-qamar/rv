param(
    [ValidateSet('Check', 'Register', 'Unregister')]
    [string] $Mode = 'Check'
)

$ErrorActionPreference = 'Stop'
$TaskName = 'RVHost Update'
$Repository = 'arslan-qamar/rv'
$AssetName = 'RVHost-Windows-x64-Service.exe'
$ServicePath = Join-Path $PSScriptRoot 'RVHost.exe'
$BackupPath = Join-Path $PSScriptRoot 'RVHost.previous.exe'
$DownloadPath = Join-Path $PSScriptRoot 'RVHost.download.exe'
$LogPath = Join-Path $PSScriptRoot 'update.log'
$PowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Write-UpdateLog([string] $Message) {
    if ((Test-Path -LiteralPath $LogPath) -and (Get-Item -LiteralPath $LogPath).Length -ge 1MB) {
        Move-Item -LiteralPath $LogPath -Destination "$LogPath.old" -Force
    }
    Add-Content -LiteralPath $LogPath -Value "$(Get-Date -Format o) $Message"
}

function Get-BinaryVersion([string] $Path) {
    $Tag = & $Path --version
    if ($LASTEXITCODE -ne 0 -or $Tag -notmatch '^v[0-9]+\.[0-9]+\.[0-9]+$') {
        throw "Could not read the release version from $Path"
    }
    return [version]$Tag.Substring(1)
}

function Stop-HostService {
    $Service = Get-Service -Name RVHost
    $ProcessId = (Get-CimInstance Win32_Service -Filter "Name = 'RVHost'").ProcessId
    $Process = if ($ProcessId) { Get-Process -Id $ProcessId -ErrorAction SilentlyContinue }
    if ($Service.Status -notin @('Stopped', 'StopPending')) {
        Stop-Service -InputObject $Service -NoWait
    }
    $Service.WaitForStatus('Stopped', [timespan]::FromSeconds(30))
    if ($Process -and !$Process.WaitForExit(5000)) {
        throw 'RVHost did not exit after stopping.'
    }
}

function Start-HostService {
    Start-Service -Name RVHost
    (Get-Service -Name RVHost).WaitForStatus('Running', [timespan]::FromSeconds(30))
}

function Restore-HostService {
    Stop-HostService
    if (Test-Path -LiteralPath $ServicePath) {
        [IO.File]::Replace($BackupPath, $ServicePath, [NullString]::Value)
    } else {
        [IO.File]::Move($BackupPath, $ServicePath)
    }
    Start-HostService
}

if ($Mode -eq 'Register') {
    $Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}"' -f $PSCommandPath
    $Action = New-ScheduledTaskAction -Execute $PowerShell -Argument $Arguments -WorkingDirectory $PSScriptRoot
    # An interval without a duration repeats indefinitely.
    $Trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Hours 1)
    $Settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
    Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger -Settings $Settings `
        -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
    return
}

# Serialize the task with installer maintenance. A task already queued before
# unregistering checks its registration again after acquiring the lock.
$LockPath = Join-Path $PSScriptRoot 'update.lock'
if ($Mode -eq 'Unregister') {
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    }
    $Deadline = (Get-Date).AddMinutes(3)
    do {
        try {
            $Lock = [IO.File]::Open($LockPath, 'OpenOrCreate', 'Write', 'None')
            $Lock.Dispose()
            return
        } catch [IO.IOException] {
            if ((Get-Date) -ge $Deadline) { throw }
            Start-Sleep -Seconds 1
        }
    } while ($true)
}

try {
    $Lock = [IO.File]::Open($LockPath, 'OpenOrCreate', 'Write', 'None')
} catch [IO.IOException] {
    return
}

try {
    $Task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if (!$Task -or $Task.State -eq 'Disabled') { return }

    if (Test-Path -LiteralPath $BackupPath) {
        Restore-HostService
        Write-UpdateLog 'Restored service after an interrupted update.'
    }
    if ((Get-Service -Name RVHost).Status -ne 'Running') { return }

    $InstalledVersion = Get-BinaryVersion $ServicePath
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $Release = Invoke-RestMethod -UseBasicParsing -TimeoutSec 30 `
        -Uri "https://api.github.com/repos/$Repository/releases/latest"
    if ($Release.draft -or $Release.prerelease -or $Release.tag_name -notmatch '^v[0-9]+\.[0-9]+\.[0-9]+$') {
        return
    }
    $Tag = $Release.tag_name
    $Version = [version]$Tag.Substring(1)
    if ($Version -le $InstalledVersion) { return }

    $Asset = $Release.assets | Where-Object { $_.name -eq $AssetName -and $_.state -eq 'uploaded' } | Select-Object -First 1
    if (!$Asset -or $Asset.digest -notmatch '^sha256:([a-fA-F0-9]{64})$') {
        throw "Release $Tag is missing $AssetName or its SHA-256 digest."
    }
    $ExpectedHash = $Matches[1]
    $DownloadUrl = "https://github.com/$Repository/releases/download/$Tag/$AssetName"
    Invoke-WebRequest -UseBasicParsing -TimeoutSec 90 -Uri $DownloadUrl -OutFile $DownloadPath
    if ((Get-FileHash -LiteralPath $DownloadPath -Algorithm SHA256).Hash -ne $ExpectedHash) {
        throw "SHA-256 verification failed for $Tag."
    }
    if ((Get-BinaryVersion $DownloadPath) -ne $Version) {
        throw "Downloaded service version does not match $Tag."
    }

    # Stage the backup before stopping the service so a later run can recover
    # even if the task is interrupted before it replaces the binary.
    Copy-Item -LiteralPath $ServicePath -Destination "$DownloadPath.backup"
    [IO.File]::Move("$DownloadPath.backup", $BackupPath)
    try {
        Stop-HostService
        [IO.File]::Replace($DownloadPath, $ServicePath, [NullString]::Value)
        Start-HostService
        Remove-Item -LiteralPath $BackupPath
    } catch {
        $Failure = $_
        Restore-HostService
        throw $Failure
    }
    Write-UpdateLog "Updated service to $Tag."
} catch {
    Write-UpdateLog "Update failed. $_"
    throw
} finally {
    Remove-Item -LiteralPath $DownloadPath, "$DownloadPath.backup" -ErrorAction SilentlyContinue
    $Lock.Dispose()
}

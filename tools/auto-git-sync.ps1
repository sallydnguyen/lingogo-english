param(
    [string]$Repository = (Split-Path -Parent $PSScriptRoot),
    [int]$DebounceSeconds = 15
)

$ErrorActionPreference = 'Stop'
# PowerShell 7 can turn benign Git warnings on stderr into terminating errors.
if ($PSVersionTable.PSVersion.Major -ge 7) {
    $PSNativeCommandUseErrorActionPreference = $false
}
$logPath = Join-Path $env:LOCALAPPDATA 'lingogo-english-git-sync.log'

function Write-Log([string]$Message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $Message" | Add-Content -LiteralPath $logPath
}

function Invoke-Git([string[]]$Arguments) {
    $previousPreference = $ErrorActionPreference
    try {
        # Git writes harmless progress messages to stderr; do not let PowerShell
        # turn those messages into exceptions before the process exit code is read.
        $ErrorActionPreference = 'Continue'
        & git -C $Repository @Arguments 2>$null | Out-Null
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }
    if ($exitCode -ne 0) {
        throw "git $($Arguments -join ' ') failed with exit code $exitCode."
    }
}

function Sync-Changes {
    try {
        $status = (& git -C $Repository status --porcelain 2>&1)
        if ($LASTEXITCODE -ne 0) { throw "git status failed: $($status -join ' ')" }
        if (-not $status) { return }

        Invoke-Git @('add', '-A') | Out-Null
        $staged = (& git -C $Repository diff --cached --quiet)
        if ($LASTEXITCODE -eq 0) { return }
        if ($LASTEXITCODE -ne 1) { throw 'Unable to inspect staged changes.' }

        Invoke-Git @('commit', '-m', 'chore: auto-sync local changes') | Out-Null
        Invoke-Git @('pull', '--rebase', 'origin', 'main') | Out-Null
        Invoke-Git @('push', 'origin', 'main') | Out-Null
        Write-Log 'Committed and pushed local changes.'
    }
    catch {
        Write-Log "Sync failed: $($_.Exception.Message)"
    }
}

$watcher = New-Object System.IO.FileSystemWatcher $Repository, '*'
$watcher.IncludeSubdirectories = $true
$watcher.NotifyFilter = [IO.NotifyFilters]'FileName, DirectoryName, LastWrite, Size'
$lastChange = [datetime]::MinValue
$subscriptions = @(
    (Register-ObjectEvent -InputObject $watcher -EventName Changed)
    (Register-ObjectEvent -InputObject $watcher -EventName Created)
    (Register-ObjectEvent -InputObject $watcher -EventName Deleted)
    (Register-ObjectEvent -InputObject $watcher -EventName Renamed)
)
$watcher.EnableRaisingEvents = $true
Write-Log "Watching $Repository for changes."

try {
    while ($true) {
        $event = Wait-Event -Timeout 3
        if ($event) {
            if ($event.SourceEventArgs.FullPath -notmatch '[\\/]\.git([\\/]|$)') {
                $lastChange = Get-Date
            }
            Remove-Event -EventIdentifier $event.EventIdentifier -ErrorAction SilentlyContinue
        }
        if ($lastChange -ne [datetime]::MinValue -and ((Get-Date) - $lastChange).TotalSeconds -ge $DebounceSeconds) {
            $lastChange = [datetime]::MinValue
            Sync-Changes
        }
    }
}
finally {
    $watcher.Dispose()
    $subscriptions | ForEach-Object { Unregister-Event -SubscriptionId $_.Id -ErrorAction SilentlyContinue }
}

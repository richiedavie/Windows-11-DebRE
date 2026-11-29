$script:LogDir = $null
$script:LogFilePath = $null
$script:ErrorsJsonlPath = $null
$script:CrashReportPath = $null
$script:TranscriptActive = $false
$script:Stats = @{
    SuccessCount = 0
    WarnCount    = 0
    ErrorCount   = 0
    DryRunCount  = 0
}

function Initialize-Logger {
    [CmdletBinding()]
    param(
        [string]$LogDir,
        [string]$LogFile,
        [switch]$EnableTranscript
    )

    $script:Stats = @{
        SuccessCount = 0
        WarnCount    = 0
        ErrorCount   = 0
        DryRunCount  = 0
    }

    if ([string]::IsNullOrWhiteSpace($LogDir)) {
        if (-not [string]::IsNullOrWhiteSpace($LogFile)) {
            $LogDir = Split-Path -Path $LogFile -Parent
        }
        else {
            $repoRoot = Split-Path -Path $PSScriptRoot -Parent
            $ts = (Get-Date).ToString('yyyyMMdd-HHmmss')
            $LogDir = Join-Path $repoRoot "logs/$ts"
        }
    }

    if (-not (Test-Path -Path $LogDir)) {
        New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    }

    $script:LogDir = $LogDir
    $script:LogFilePath = if ($LogFile) { $LogFile } else { Join-Path $LogDir 'debloat.log' }
    $script:ErrorsJsonlPath = Join-Path $LogDir 'errors.jsonl'
    $script:CrashReportPath = Join-Path $LogDir 'crash-report.json'

    if ($EnableTranscript) {
        try {
            Start-Transcript -Path (Join-Path $LogDir 'transcript.log') -Append -ErrorAction Stop | Out-Null
            $script:TranscriptActive = $true
        }
        catch {
            Write-Warning "Could not start transcript: $($_.Exception.Message)"
        }
    }

    return [PSCustomObject]@{
        LogDir          = $script:LogDir
        LogFilePath     = $script:LogFilePath
        ErrorsJsonlPath = $script:ErrorsJsonlPath
        CrashReportPath = $script:CrashReportPath
    }
}

function Stop-LoggerTranscript {
    [CmdletBinding()]
    param()
    if ($script:TranscriptActive) {
        try { Stop-Transcript -ErrorAction SilentlyContinue | Out-Null } catch {}
        $script:TranscriptActive = $false
    }
}

function Get-LogStats {
    [CmdletBinding()]
    param()
    return [PSCustomObject]@{
        SuccessCount    = $script:Stats.SuccessCount
        WarnCount       = $script:Stats.WarnCount
        ErrorCount      = $script:Stats.ErrorCount
        DryRunCount     = $script:Stats.DryRunCount
        LogDir          = $script:LogDir
        LogFilePath     = $script:LogFilePath
        ErrorsJsonlPath = $script:ErrorsJsonlPath
        CrashReportPath = $script:CrashReportPath
    }
}

function Write-Log {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Message,

        [ValidateSet('INFO', 'WARN', 'ERROR', 'DRY-RUN')]
        [string]$Level = 'INFO',

        [string]$Module = 'Core',

        [string]$Target = '',

        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    $isoTimestamp = (Get-Date).ToString('o')
    $line = "[$isoTimestamp] [$Level] $Message"

    switch ($Level) {
        'ERROR' {
            $script:Stats.ErrorCount++
            Write-Host $line -ForegroundColor Red
        }
        'WARN' {
            $script:Stats.WarnCount++
            Write-Host $line -ForegroundColor Yellow
        }
        'DRY-RUN' {
            $script:Stats.DryRunCount++
            Write-Host $line -ForegroundColor Cyan
        }
        default {
            $script:Stats.SuccessCount++
            Write-Host $line
        }
    }

    if ($script:LogFilePath) {
        Add-Content -Path $script:LogFilePath -Value $line -Encoding UTF8
    }

    if ($Level -eq 'ERROR' -and $script:ErrorsJsonlPath) {
        $errEntry = [ordered]@{
            timestamp         = $isoTimestamp
            level             = $Level
            module            = $Module
            target            = $Target
            message           = $Message
            exceptionType     = if ($ErrorRecord -and $ErrorRecord.Exception) { $ErrorRecord.Exception.GetType().FullName } else { $null }
            scriptStackTrace  = if ($ErrorRecord) { $ErrorRecord.ScriptStackTrace } else { $null }
            powershellVersion = $PSVersionTable.PSVersion.ToString()
        }
        $jsonLine = $errEntry | ConvertTo-Json -Compress -Depth 5
        Add-Content -Path $script:ErrorsJsonlPath -Value $jsonLine -Encoding UTF8
    }
}

function Write-CrashReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord,

        [string]$Mode = 'Live',

        [string]$Preset = 'Balanced',

        [hashtable]$Arguments = @{},

        [string]$OutputPath
    )

    if ([string]::IsNullOrWhiteSpace($OutputPath)) {
        if (-not $script:CrashReportPath) {
            Initialize-Logger | Out-Null
        }
        $OutputPath = $script:CrashReportPath
    }
    else {
        $dir = Split-Path -Path $OutputPath -Parent
        if ($dir -and -not (Test-Path -Path $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }

    $innerExceptions = @()
    $curr = if ($ErrorRecord.Exception) { $ErrorRecord.Exception.InnerException } else { $null }
    while ($curr) {
        $innerExceptions += [ordered]@{
            type    = $curr.GetType().FullName
            message = $curr.Message
        }
        $curr = $curr.InnerException
    }

    $report = [ordered]@{
        timestamp         = (Get-Date).ToString('o')
        osVersion         = [System.Environment]::OSVersion.VersionString
        osPlatform        = [System.Environment]::OSVersion.Platform.ToString()
        powershellEdition = $PSVersionTable.PSEdition
        powershellVersion = $PSVersionTable.PSVersion.ToString()
        mode              = $Mode
        preset            = $Preset
        arguments         = $Arguments
        exceptionType     = if ($ErrorRecord.Exception) { $ErrorRecord.Exception.GetType().FullName } else { $null }
        message           = if ($ErrorRecord.Exception) { $ErrorRecord.Exception.Message } else { $ErrorRecord.ToString() }
        innerExceptions   = $innerExceptions
        scriptStackTrace  = $ErrorRecord.ScriptStackTrace
        stackTrace        = if ($ErrorRecord.Exception) { $ErrorRecord.Exception.StackTrace } else { $null }
        errorsJsonlPath   = $script:ErrorsJsonlPath
        logFilePath       = $script:LogFilePath
    }

    $report | ConvertTo-Json -Depth 6 | Set-Content -Path $OutputPath -Encoding UTF8
    return $OutputPath
}

Set-Alias -Name Write-DebloatLog -Value Write-Log

Export-ModuleMember -Function Initialize-Logger, Stop-LoggerTranscript, Get-LogStats, Write-Log, Write-CrashReport -Alias Write-DebloatLog

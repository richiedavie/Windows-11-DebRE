$script:LogFilePath = $null

function Initialize-Logger {
    [CmdletBinding()]
    param(
        [string]$LogFile
    )
    if ($LogFile) {
        $dir = Split-Path -Path $LogFile -Parent
        if ($dir -and -not (Test-Path -Path $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $script:LogFilePath = $LogFile
    }
}

function Write-DebloatLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Message,

        [ValidateSet('INFO', 'WARN', 'ERROR', 'DRY-RUN')]
        [string]$Level = 'INFO'
    )

    $timestamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $line = "[$timestamp] [$Level] $Message"

    switch ($Level) {
        'ERROR'   { Write-Host $line -ForegroundColor Red }
        'WARN'    { Write-Host $line -ForegroundColor Yellow }
        'DRY-RUN' { Write-Host $line -ForegroundColor Cyan }
        default   { Write-Host $line }
    }

    if ($script:LogFilePath) {
        Add-Content -Path $script:LogFilePath -Value $line -Encoding UTF8
    }
}

Export-ModuleMember -Function Initialize-Logger, Write-DebloatLog

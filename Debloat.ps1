[CmdletBinding()]
param(
    [ValidateSet('Live', 'Offline')]
    [string]$Mode = 'Live',

    [ValidateSet('Safe', 'Balanced', 'Aggressive', 'All')]
    [string]$Preset = 'Balanced',

    [string]$WimPath,
    [int]$ImageIndex = 1,
    [string]$MountPath,

    [switch]$DryRun,
    [switch]$SkipRestorePoint,

    [string]$Rollback,
    [string]$TweakId,

    [string]$LogDir,
    [switch]$EnableTranscript,

    [switch]$SkipApps,
    [switch]$SkipTweaks,
    [switch]$SkipServices,
    [switch]$RemoveEdge,
    [switch]$SkipEdge,
    [switch]$GUI
)

$ErrorActionPreference = 'Stop'
$rootDir = $PSScriptRoot

Import-Module (Join-Path $rootDir 'modules/Logger.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/ConfigLoader.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/OfflineImage.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/AppRemover.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/RegistryTweaker.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/ServiceManager.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/EdgeRemover.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/GuiController.psm1') -Force -DisableNameChecking

$isWindowsHost = ($PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows)
if ($GUI -or ($PSBoundParameters.Count -eq 0 -and $isWindowsHost)) {
    Show-DebloatGui -RootDir $rootDir
    return
}

$timestamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
$backupDir = Join-Path $rootDir "backups/$timestamp"
$resolvedLogDir = if ($LogDir) { $LogDir } else { Join-Path $rootDir "logs/$timestamp" }
Initialize-Logger -LogDir $resolvedLogDir -EnableTranscript:$EnableTranscript | Out-Null

$mounted = $false
$hadError = $false
$controlSet = 'ControlSet001'
$boundArgsCopy = @{} + $PSBoundParameters

trap {
    $errRecord = $_
    Write-Log -Level 'ERROR' -Module 'Debloat' -Target $Mode -Message "Unhandled script error: $($errRecord.Exception.Message)" -ErrorRecord $errRecord
    $crashPath = Write-CrashReport -ErrorRecord $errRecord -Mode $Mode -Preset $Preset -Arguments $boundArgsCopy
    $stats = Get-LogStats
    Write-Host "FATAL: Crash report written to: $crashPath" -ForegroundColor Red
    Write-Host "FATAL: Structured error log: $($stats.ErrorsJsonlPath)" -ForegroundColor Red
    Stop-LoggerTranscript
    exit 1
}

try {
    if ($Rollback) {
        Write-Log -Level 'INFO' -Module 'Debloat' -Target $Rollback -Message "Starting rollback from '$Rollback' (Mode: $Mode)..."
        if (-not $SkipTweaks) {
            Restore-RegistryTweak -BackupDir $Rollback -TweakId $TweakId -DryRun:$DryRun
        }
        if (-not $SkipServices -and -not $TweakId) {
            Restore-ServiceState -BackupDir $Rollback -Mode $Mode -DryRun:$DryRun
        }
        Write-Log -Level 'INFO' -Module 'Debloat' -Target $Rollback -Message 'Rollback complete.'
    }
    else {
        if ($Mode -eq 'Offline') {
            if ([string]::IsNullOrWhiteSpace($WimPath) -or [string]::IsNullOrWhiteSpace($MountPath)) {
                throw "WimPath and MountPath are required when -Mode Offline is specified."
            }
            Mount-OfflineWindowsImage -WimPath $WimPath -ImageIndex $ImageIndex -MountPath $MountPath -DryRun:$DryRun
            $mounted = $true
            if (-not $DryRun) {
                $controlSet = Get-OfflineControlSet
                Write-Log -Level 'INFO' -Module 'Debloat' -Target $controlSet -Message "Detected offline ControlSet: $controlSet"
            }
        }
        elseif (-not $SkipRestorePoint) {
            if ($DryRun) {
                Write-Log -Level 'DRY-RUN' -Module 'Debloat' -Target 'Checkpoint-Computer' -Message "Would create System Restore Point 'Windows11-debre'."
            }
            else {
                try {
                    Checkpoint-Computer -Description 'Windows11-debre' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
                    Write-Log -Level 'INFO' -Module 'Debloat' -Target 'Checkpoint-Computer' -Message "Created System Restore Point 'Windows11-debre'."
                }
                catch {
                    Write-Log -Level 'WARN' -Module 'Debloat' -Target 'Checkpoint-Computer' -Message "Could not create System Restore Point (System Protection may be disabled): $($_.Exception.Message)"
                }
            }
        }

        if (-not $SkipApps) {
            $apps = Select-ByPreset -Items (Get-AppConfig -Path (Join-Path $rootDir 'config/apps.json')) -Preset $Preset
            Remove-DebloatApps -Apps $apps -Mode $Mode -MountPath $MountPath -DryRun:$DryRun
        }

        if (-not $SkipTweaks) {
            $tweaks = Select-ByPreset -Items (Get-TweakConfig -Path (Join-Path $rootDir 'config/tweaks.json')) -Preset $Preset
            Invoke-RegistryTweaks -Tweaks $tweaks -BackupDir $backupDir -Mode $Mode -ControlSet $controlSet -DryRun:$DryRun
        }

        if (-not $SkipServices) {
            $services = Select-ByPreset -Items (Get-ServiceConfig -Path (Join-Path $rootDir 'config/services.json')) -Preset $Preset
            Set-DebloatServices -Services $services -BackupDir $backupDir -Mode $Mode -ControlSet $controlSet -DryRun:$DryRun
        }

        if ((-not $SkipEdge) -and ($RemoveEdge -or $Preset -in @('Aggressive', 'All'))) {
            Remove-MicrosoftEdge -Mode $Mode -MountPath $MountPath -DryRun:$DryRun
        }

        Write-Log -Level 'INFO' -Module 'Debloat' -Target $Preset -Message "Debloat run completed successfully (Preset: $Preset)."
    }
}
catch {
    $hadError = $true
    $errRecord = $_
    Write-Log -Level 'ERROR' -Module 'Debloat' -Target $Mode -Message $errRecord.Exception.Message -ErrorRecord $errRecord
    $crashPath = Write-CrashReport -ErrorRecord $errRecord -Mode $Mode -Preset $Preset -Arguments $boundArgsCopy
    $stats = Get-LogStats
    Write-Host "FATAL: Crash report written to: $crashPath" -ForegroundColor Red
    Write-Host "FATAL: Structured error log: $($stats.ErrorsJsonlPath)" -ForegroundColor Red
    exit 1
}
finally {
    if ($mounted) {
        try {
            Dismount-OfflineWindowsImage -MountPath $MountPath -Discard:$hadError -DryRun:$DryRun
        }
        catch {
            Write-Log -Level 'ERROR' -Module 'OfflineImage' -Target $MountPath -Message "Dismount cleanup failed: $($_.Exception.Message)" -ErrorRecord $_
        }
    }

    Stop-LoggerTranscript
    $stats = Get-LogStats
    Write-Host "=== Debloat Summary (Preset: $Preset | Mode: $Mode) ===" -ForegroundColor Cyan
    Write-Host "  Successes : $($stats.SuccessCount)"
    Write-Host "  Warnings  : $($stats.WarnCount)" -ForegroundColor Yellow
    Write-Host "  Errors    : $($stats.ErrorCount)" -ForegroundColor $(if ($stats.ErrorCount -gt 0) { 'Red' } else { 'Green' })
    Write-Host "  Log File  : $($stats.LogFilePath)"
    if ($stats.ErrorCount -gt 0) {
        Write-Host "  Errors Log: $($stats.ErrorsJsonlPath)" -ForegroundColor Red
    }
}

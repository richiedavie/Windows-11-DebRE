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
    [string]$ProfilePath,

    [string]$LogDir,
    [switch]$EnableTranscript,

    [switch]$SkipApps,
    [switch]$SkipTweaks,
    [switch]$SkipServices,
    [switch]$SkipTasks,
    [switch]$RemoveEdge,
    [switch]$SkipEdge,
    [switch]$RemoveOneDrive,
    [switch]$SkipOneDrive,
    [switch]$DisableWindowsUpdate,
    [switch]$KeepStoreWorking = $true,
    [switch]$EnableWindowsUpdate,
    [switch]$GUI,
    [switch]$NoElevate
)

$ErrorActionPreference = 'Stop'
$rootDir = $PSScriptRoot
$isWindowsHost = ($PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows)

if ($isWindowsHost -and -not $NoElevate -and -not $DryRun) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        $psExe = if ($PSVersionTable.PSVersion.Major -ge 6) { 'pwsh.exe' } else { 'powershell.exe' }
        $argList = @('-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
        foreach ($kv in $PSBoundParameters.GetEnumerator()) {
            if ($kv.Value -is [switch]) {
                if ($kv.Value.IsPresent) { $argList += "-$($kv.Key)" }
            }
            else {
                $argList += @("-$($kv.Key)", "`"$($kv.Value)`"")
            }
        }
        Write-Host '[INFO] Administrator privileges required. Requesting UAC elevation...' -ForegroundColor Cyan
        Start-Process -FilePath $psExe -ArgumentList $argList -WorkingDirectory $rootDir -Verb RunAs
        return
    }
}

Import-Module (Join-Path $rootDir 'modules/Logger.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/ConfigLoader.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/OfflineImage.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/AppRemover.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/RegistryTweaker.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/ServiceManager.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/TaskManager.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/EdgeRemover.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/OneDriveRemover.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/UpdateBlocker.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $rootDir 'modules/GuiController.psm1') -Force -DisableNameChecking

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
    if ($EnableWindowsUpdate) {
        Restore-WindowsUpdate -Mode $Mode -ControlSet $controlSet -BackupDir $Rollback -DryRun:$DryRun
    }
    elseif ($Rollback) {
        Write-Log -Level 'INFO' -Module 'Debloat' -Target $Rollback -Message "Starting rollback from '$Rollback' (Mode: $Mode)..."
        if (-not $SkipTweaks) {
            Restore-RegistryTweak -BackupDir $Rollback -TweakId $TweakId -DryRun:$DryRun
        }
        if (-not $SkipServices -and -not $TweakId) {
            Restore-ServiceState -BackupDir $Rollback -Mode $Mode -DryRun:$DryRun
        }
        if (-not $SkipTasks -and -not $TweakId) {
            Restore-TaskState -BackupDir $Rollback -DryRun:$DryRun
        }
        if (-not $TweakId -and (Test-Path -Path (Join-Path $Rollback 'update-blocker.json') -PathType Leaf)) {
            Restore-WindowsUpdate -Mode $Mode -ControlSet $controlSet -BackupDir $Rollback -DryRun:$DryRun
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
            Invoke-SystemRestoreCheckpoint -Description 'Windows11-debre' -DryRun:$DryRun
        }

        if ($ProfilePath) {
            $vm = New-DebloatViewModel -RootDir $rootDir -Preset $Preset -SkipLiveScan
            Import-DebloatProfile -ViewModel $vm -Path $ProfilePath | Out-Null
            $plan = Build-ExecutionPlan -ViewModel $vm
            if (-not $SkipApps)     { Remove-DebloatApps -Apps $plan.Apps -Mode $Mode -MountPath $MountPath -DryRun:$DryRun }
            if (-not $SkipTweaks)   { Invoke-RegistryTweaks -Tweaks $plan.Tweaks -BackupDir $backupDir -Mode $Mode -ControlSet $controlSet -DryRun:$DryRun }
            if (-not $SkipServices) { Set-DebloatServices -Services $plan.Services -BackupDir $backupDir -Mode $Mode -ControlSet $controlSet -DryRun:$DryRun }
            if (-not $SkipTasks)    { Disable-DebloatTasks -Tasks $plan.Tasks -BackupDir $backupDir -Mode $Mode -DryRun:$DryRun }
            if ((-not $SkipEdge) -and ($RemoveEdge -or $plan.RemoveEdge))         { Remove-MicrosoftEdge -Mode $Mode -MountPath $MountPath -DryRun:$DryRun }
            if ((-not $SkipOneDrive) -and ($RemoveOneDrive -or $plan.RemoveOneDrive)) { Remove-OneDrive -Mode $Mode -MountPath $MountPath -DryRun:$DryRun }
        }
        else {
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

            if (-not $SkipTasks) {
                $tasks = Select-ByPreset -Items (Get-TaskConfig -Path (Join-Path $rootDir 'config/tasks.json')) -Preset $Preset
                Disable-DebloatTasks -Tasks $tasks -BackupDir $backupDir -Mode $Mode -DryRun:$DryRun
            }

            if ((-not $SkipEdge) -and ($RemoveEdge -or $Preset -in @('Aggressive', 'All'))) {
                Remove-MicrosoftEdge -Mode $Mode -MountPath $MountPath -DryRun:$DryRun
            }

            if ((-not $SkipOneDrive) -and ($RemoveOneDrive -or $Preset -in @('Aggressive', 'All'))) {
                Remove-OneDrive -Mode $Mode -MountPath $MountPath -DryRun:$DryRun
            }

            if ($DisableWindowsUpdate) {
                Disable-WindowsUpdate -Mode $Mode -ControlSet $controlSet -BackupDir $backupDir -KeepStoreWorking:$KeepStoreWorking -DryRun:$DryRun
            }
        }

        if ($Mode -eq 'Live' -and -not $DryRun) {
            Stop-Process -Name 'StartMenuExperienceHost' -Force -ErrorAction SilentlyContinue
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

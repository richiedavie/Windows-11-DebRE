function Invoke-UpdateNative {
    param([scriptblock]$Cmd)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $Cmd 2>$null | Out-Null } catch {} finally { $ErrorActionPreference = $prev }
}

function Set-UpdateRegistryDword {
    param([string]$Path, [string]$Name, [int]$Value)
    Set-ItemProperty -Path $Path -Name $Name -Value $Value -Type DWord -Force -ErrorAction Stop
}

function Disable-WindowsUpdate {
    [CmdletBinding()]
    param(
        [ValidateSet('Live', 'Offline')]
        [string]$Mode = 'Live',

        [string]$ControlSet = 'ControlSet001',

        [string]$BackupDir,

        [switch]$KeepStoreWorking = $true,

        [switch]$DryRun
    )

    $allWuServices = @('wuauserv', 'UsoSvc', 'WaaSMedicSvc', 'DoSvc')
    $targetServices = if ($KeepStoreWorking) { @('wuauserv', 'UsoSvc', 'WaaSMedicSvc') } else { $allWuServices }
    $wuTaskPaths = @(
        '\Microsoft\Windows\WindowsUpdate\',
        '\Microsoft\Windows\UpdateOrchestrator\',
        '\Microsoft\Windows\WaaSMedic\'
    )

    if ($DryRun) {
        $storeMsg = if ($KeepStoreWorking) {
            'DODownloadMode=99 (KeepStoreWorking=True, preserving manual Store/Xbox downloads)'
        }
        else {
            'DoNotConnectToWindowsUpdateInternetLocations=1 and DoSvc=4 (Full lockdown)'
        }
        Write-Log -Level 'DRY-RUN' -Module 'UpdateBlocker' -Target 'WindowsUpdate' -Message "Would enforce NoAutoUpdate=1, DisableWindowsUpdateAccess=1, and $storeMsg ($Mode)."
        Write-Log -Level 'DRY-RUN' -Module 'UpdateBlocker' -Target 'Services' -Message "Would snapshot, clear sc.exe failure actions, and disable services ($Mode): $($targetServices -join ', ')."
        if ($Mode -eq 'Live') {
            Write-Log -Level 'DRY-RUN' -Module 'UpdateBlocker' -Target 'ScheduledTasks' -Message "Would disable tasks under: $($wuTaskPaths -join ', ')."
        }
        return
    }

    if ($Mode -eq 'Offline') {
        $offWu = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
        $offAu = "$offWu\AU"
        $offDo = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization'

        Invoke-UpdateNative { & reg.exe add $offWu /v DisableWindowsUpdateAccess /t REG_DWORD /d 1 /f }
        Invoke-UpdateNative { & reg.exe add $offAu /v NoAutoUpdate /t REG_DWORD /d 1 /f }
        Invoke-UpdateNative { & reg.exe add $offAu /v AUOptions /t REG_DWORD /d 1 /f }

        if ($KeepStoreWorking) {
            Invoke-UpdateNative { & reg.exe add $offDo /v DODownloadMode /t REG_DWORD /d 99 /f }
        }
        else {
            Invoke-UpdateNative { & reg.exe add $offWu /v DoNotConnectToWindowsUpdateInternetLocations /t REG_DWORD /d 1 /f }
        }

        foreach ($svc in $targetServices) {
            $svcKey = "HKLM\OFFLINE_SYSTEM\$ControlSet\Services\$svc"
            Invoke-UpdateNative { & reg.exe add $svcKey /v Start /t REG_DWORD /d 4 /f }
            Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target $svc -Message "Disabled offline Windows Update service '$svc' (Start = 4)."
        }
        return
    }

    # 1. Snapshot pre-change service Start & DelayedAutostart values
    $snapshotServices = @()
    foreach ($svcName in $allWuServices) {
        $regSvcPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$svcName"
        if (Test-Path -Path $regSvcPath) {
            $props = Get-ItemProperty -Path $regSvcPath -ErrorAction SilentlyContinue
            $snapshotServices += [PSCustomObject]@{
                name             = $svcName
                start            = if ($null -ne $props.Start) { [int]$props.Start } else { 3 }
                delayedAutostart = if ($null -ne $props.DelayedAutostart) { [int]$props.DelayedAutostart } else { 0 }
            }
        }
    }

    if ($BackupDir) {
        if (-not (Test-Path -Path $BackupDir)) {
            New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
        }
        $snapshotObj = [PSCustomObject]@{
            keepStoreWorking = [bool]$KeepStoreWorking
            services         = $snapshotServices
        }
        $snapFile = Join-Path $BackupDir 'update-blocker.json'
        $snapshotObj | ConvertTo-Json -Depth 4 | Set-Content -Path $snapFile -Encoding UTF8
        Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target $snapFile -Message "Saved Windows Update state snapshot to '$snapFile'."
    }

    # 2. Registry Policies
    $wuKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    $auKey = "$wuKey\AU"
    $doKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization'
    foreach ($k in @($wuKey, $auKey, $doKey)) {
        if (-not (Test-Path -Path $k)) {
            New-Item -Path $k -Force | Out-Null
        }
    }

    Set-UpdateRegistryDword -Path $wuKey -Name 'DisableWindowsUpdateAccess' -Value 1
    Set-UpdateRegistryDword -Path $auKey -Name 'NoAutoUpdate' -Value 1
    Set-UpdateRegistryDword -Path $auKey -Name 'AUOptions' -Value 1

    if ($KeepStoreWorking) {
        Remove-ItemProperty -Path $wuKey -Name 'DoNotConnectToWindowsUpdateInternetLocations' -Force -ErrorAction SilentlyContinue
        Set-UpdateRegistryDword -Path $doKey -Name 'DODownloadMode' -Value 99
        Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target $doKey -Message 'Applied Windows Update policies with KeepStoreWorking=True (DODownloadMode = 99).'
    }
    else {
        Set-UpdateRegistryDword -Path $wuKey -Name 'DoNotConnectToWindowsUpdateInternetLocations' -Value 1
        Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target $wuKey -Message 'Applied full Windows Update & FoD lockout policies.'
    }

    # 3. Clear failure recovery actions & stop/disable targeted services
    foreach ($svcName in $allWuServices) {
        Invoke-UpdateNative { & sc.exe failure $svcName reset= 0 actions= "" }
    }

    foreach ($svcName in $targetServices) {
        try {
            $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -eq 'Running') {
                try {
                    Stop-Service -Name $svcName -Force -ErrorAction Stop
                }
                catch {
                    Write-Log -Level 'WARN' -Module 'UpdateBlocker' -Target $svcName -Message "Protected service '$svcName' could not be stopped live ($($_.Exception.Message)). Will remain stopped after next reboot via Start=4."
                }
            }
            if ($svcName -ne 'WaaSMedicSvc') {
                Set-Service -Name $svcName -StartupType Disabled -ErrorAction SilentlyContinue
            }
            $regSvcPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$svcName"
            if (Test-Path -Path $regSvcPath) {
                Set-UpdateRegistryDword -Path $regSvcPath -Name 'Start' -Value 4
            }
            Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target $svcName -Message "Disabled service '$svcName' (Start = 4)."
        }
        catch {
            Write-Log -Level 'ERROR' -Module 'UpdateBlocker' -Target $svcName -Message "Failed disabling '$svcName': $($_.Exception.Message)" -ErrorRecord $_
        }
    }

    # 4. Disable WindowsUpdate, UpdateOrchestrator, and WaaSMedic Scheduled Tasks (per-task try/catch for TrustedInstaller)
    foreach ($tPath in $wuTaskPaths) {
        $tasks = @()
        try {
            $tasks = @(Get-ScheduledTask -TaskPath $tPath -ErrorAction SilentlyContinue)
        }
        catch {
            Write-Log -Level 'WARN' -Module 'UpdateBlocker' -Target $tPath -Message "Could not enumerate tasks at '$tPath': $($_.Exception.Message)"
            continue
        }

        foreach ($t in $tasks) {
            if (-not $t) { continue }
            $fullTask = "$($t.TaskPath)$($t.TaskName)"
            try {
                Disable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction Stop | Out-Null
                Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target $fullTask -Message "Disabled update task: $fullTask"
            }
            catch {
                Write-Log -Level 'WARN' -Module 'UpdateBlocker' -Target $fullTask -Message "Skipping TrustedInstaller-protected task '$fullTask': $($_.Exception.Message)"
            }
        }
    }
}

function Restore-WindowsUpdate {
    [CmdletBinding()]
    param(
        [ValidateSet('Live', 'Offline')]
        [string]$Mode = 'Live',

        [string]$ControlSet = 'ControlSet001',

        [string]$BackupDir,

        [switch]$DryRun
    )

    $defaultStates = @(
        @{ name = 'wuauserv';     start = 3; delayedAutostart = 0 },
        @{ name = 'UsoSvc';       start = 3; delayedAutostart = 0 },
        @{ name = 'WaaSMedicSvc'; start = 3; delayedAutostart = 0 },
        @{ name = 'DoSvc';        start = 2; delayedAutostart = 1 }
    )
    $wuTaskPaths = @(
        '\Microsoft\Windows\WindowsUpdate\',
        '\Microsoft\Windows\UpdateOrchestrator\',
        '\Microsoft\Windows\WaaSMedic\'
    )

    if ($DryRun) {
        Write-Log -Level 'DRY-RUN' -Module 'UpdateBlocker' -Target 'WindowsUpdate' -Message "Would restore Windows Update policies, services, recovery actions, and scheduled tasks ($Mode)."
        return
    }

    $servicesToRestore = $defaultStates
    if ($BackupDir) {
        $snapFile = Join-Path $BackupDir 'update-blocker.json'
        if (Test-Path -Path $snapFile -PathType Leaf) {
            try {
                $snap = Get-Content -Path $snapFile -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($snap.services) {
                    $servicesToRestore = @($snap.services)
                    Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target $snapFile -Message "Restoring Windows Update services from snapshot '$snapFile'."
                }
            }
            catch {
                Write-Log -Level 'WARN' -Module 'UpdateBlocker' -Target $snapFile -Message "Failed reading '$snapFile'; falling back to 25H2 defaults."
            }
        }
    }

    if ($Mode -eq 'Offline') {
        $offWu = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
        $offAu = "$offWu\AU"
        $offDo = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization'
        Invoke-UpdateNative { & reg.exe delete $offWu /v DisableWindowsUpdateAccess /f }
        Invoke-UpdateNative { & reg.exe delete $offWu /v DoNotConnectToWindowsUpdateInternetLocations /f }
        Invoke-UpdateNative { & reg.exe delete $offAu /v NoAutoUpdate /f }
        Invoke-UpdateNative { & reg.exe delete $offAu /v AUOptions /f }
        Invoke-UpdateNative { & reg.exe delete $offDo /v DODownloadMode /f }

        foreach ($svc in $servicesToRestore) {
            $svcKey = "HKLM\OFFLINE_SYSTEM\$ControlSet\Services\$($svc.name)"
            Invoke-UpdateNative { & reg.exe add $svcKey /v Start /t REG_DWORD /d "$($svc.start)" /f }
            if ($null -ne $svc.delayedAutostart -and [int]$svc.delayedAutostart -gt 0) {
                Invoke-UpdateNative { & reg.exe add $svcKey /v DelayedAutostart /t REG_DWORD /d "$($svc.delayedAutostart)" /f }
            }
        }
        Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target 'Offline' -Message 'Restored offline Windows Update services and policies.'
        return
    }

    $wuKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    $auKey = "$wuKey\AU"
    $doKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization'
    if (Test-Path -Path $wuKey) {
        Remove-ItemProperty -Path $wuKey -Name 'DisableWindowsUpdateAccess' -Force -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path $wuKey -Name 'DoNotConnectToWindowsUpdateInternetLocations' -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -Path $auKey) {
        Remove-ItemProperty -Path $auKey -Name 'NoAutoUpdate' -Force -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path $auKey -Name 'AUOptions' -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -Path $doKey) {
        Remove-ItemProperty -Path $doKey -Name 'DODownloadMode' -Force -ErrorAction SilentlyContinue
    }

    foreach ($svc in $servicesToRestore) {
        $svcName = $svc.name
        $regSvcPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$svcName"
        if (Test-Path -Path $regSvcPath) {
            Set-UpdateRegistryDword -Path $regSvcPath -Name 'Start' -Value ([int]$svc.start)
            if ($null -ne $svc.delayedAutostart) {
                Set-UpdateRegistryDword -Path $regSvcPath -Name 'DelayedAutostart' -Value ([int]$svc.delayedAutostart)
            }
        }
        if ($svcName -ne 'WaaSMedicSvc') {
            $startup = switch ([int]$svc.start) {
                2 { 'Automatic' }
                3 { 'Manual' }
                4 { 'Disabled' }
                default { 'Manual' }
            }
            Set-Service -Name $svcName -StartupType $startup -ErrorAction SilentlyContinue
        }
        Invoke-UpdateNative { & sc.exe failure $svcName reset= 86400 actions= restart/60000/restart/60000/restart/60000 }
        Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target $svcName -Message "Restored service '$svcName' (Start = $($svc.start))."
    }

    foreach ($tPath in $wuTaskPaths) {
        $tasks = @(Get-ScheduledTask -TaskPath $tPath -ErrorAction SilentlyContinue)
        foreach ($t in $tasks) {
            if (-not $t) { continue }
            try {
                Enable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction Stop | Out-Null
            }
            catch {
                Write-Log -Level 'WARN' -Module 'UpdateBlocker' -Target "$($t.TaskPath)$($t.TaskName)" -Message "Could not re-enable task '$($t.TaskName)': $($_.Exception.Message)"
            }
        }
    }
    Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target 'WindowsUpdate' -Message 'Re-enabled Windows Update services, recovery actions, policies, and scheduled tasks.'
}

Export-ModuleMember -Function Disable-WindowsUpdate, Restore-WindowsUpdate

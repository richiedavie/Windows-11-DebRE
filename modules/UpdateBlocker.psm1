function Invoke-UpdateNative {
    param([scriptblock]$Cmd)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $Cmd 2>$null | Out-Null } catch {} finally { $ErrorActionPreference = $prev }
}

function Disable-WindowsUpdate {
    [CmdletBinding()]
    param(
        [ValidateSet('Live', 'Offline')]
        [string]$Mode = 'Live',

        [string]$ControlSet = 'ControlSet001',

        [switch]$DryRun
    )

    $wuServices = @('wuauserv', 'UsoSvc', 'WaaSMedicSvc', 'DoSvc')
    $wuTaskPaths = @(
        '\Microsoft\Windows\WindowsUpdate\',
        '\Microsoft\Windows\UpdateOrchestrator\',
        '\Microsoft\Windows\WaaSMedic\'
    )

    if ($DryRun) {
        Write-Log -Level 'DRY-RUN' -Module 'UpdateBlocker' -Target 'WindowsUpdate' -Message "Would enforce NoAutoUpdate=1, DisableWindowsUpdateAccess=1, and DoNotConnectToWindowsUpdateInternetLocations=1 ($Mode)."
        Write-Log -Level 'DRY-RUN' -Module 'UpdateBlocker' -Target 'Services' -Message "Would stop and permanently disable services ($Mode): $($wuServices -join ', ')."
        if ($Mode -eq 'Live') {
            Write-Log -Level 'DRY-RUN' -Module 'UpdateBlocker' -Target 'ScheduledTasks' -Message "Would disable all tasks under: $($wuTaskPaths -join ', ')."
        }
        return
    }

    if ($Mode -eq 'Offline') {
        $offWu = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
        $offAu = "$offWu\AU"
        Invoke-UpdateNative { & reg.exe add $offWu /v DisableWindowsUpdateAccess /t REG_DWORD /d 1 /f }
        Invoke-UpdateNative { & reg.exe add $offWu /v DoNotConnectToWindowsUpdateInternetLocations /t REG_DWORD /d 1 /f }
        Invoke-UpdateNative { & reg.exe add $offAu /v NoAutoUpdate /t REG_DWORD /d 1 /f }
        Invoke-UpdateNative { & reg.exe add $offAu /v AUOptions /t REG_DWORD /d 1 /f }

        foreach ($svc in $wuServices) {
            $svcKey = "HKLM\OFFLINE_SYSTEM\$ControlSet\Services\$svc"
            Invoke-UpdateNative { & reg.exe add $svcKey /v Start /t REG_DWORD /d 4 /f }
            Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target $svc -Message "Disabled offline Windows Update service '$svc' (Start = 4)."
        }
        return
    }

    # 1. Registry Policies locking out Windows Update & Features on Demand
    $wuKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    $auKey = "$wuKey\AU"
    foreach ($k in @($wuKey, $auKey)) {
        if (-not (Test-Path -Path $k)) {
            New-Item -Path $k -Force | Out-Null
        }
    }
    Set-ItemProperty -Path $wuKey -Name 'DisableWindowsUpdateAccess' -Value 1 -Type DWord -Force
    Set-ItemProperty -Path $wuKey -Name 'DoNotConnectToWindowsUpdateInternetLocations' -Value 1 -Type DWord -Force
    Set-ItemProperty -Path $auKey -Name 'NoAutoUpdate' -Value 1 -Type DWord -Force
    Set-ItemProperty -Path $auKey -Name 'AUOptions' -Value 1 -Type DWord -Force
    Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target $wuKey -Message 'Applied permanent Windows Update & FoD lockout policies.'

    # 2. Stop & Disable Windows Update + Medic Services (registry Start=4 handles protected WaaSMedicSvc)
    foreach ($svcName in $wuServices) {
        try {
            $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -eq 'Running') {
                Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
            }
            if ($svcName -ne 'WaaSMedicSvc') {
                Set-Service -Name $svcName -StartupType Disabled -ErrorAction SilentlyContinue
            }
            $regSvcPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$svcName"
            if (Test-Path -Path $regSvcPath) {
                Set-ItemProperty -Path $regSvcPath -Name 'Start' -Value 4 -Type DWord -Force -ErrorAction Stop
            }
            Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target $svcName -Message "Disabled service '$svcName' (Start = 4)."
        }
        catch {
            Write-Log -Level 'ERROR' -Module 'UpdateBlocker' -Target $svcName -Message "Failed disabling '$svcName': $($_.Exception.Message)" -ErrorRecord $_
        }
    }

    # 3. Disable WindowsUpdate, UpdateOrchestrator, and WaaSMedic Scheduled Tasks
    foreach ($tPath in $wuTaskPaths) {
        try {
            $tasks = Get-ScheduledTask -TaskPath $tPath -ErrorAction SilentlyContinue
            foreach ($t in @($tasks)) {
                if (-not $t) { continue }
                Disable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction SilentlyContinue | Out-Null
                Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target "$($t.TaskPath)$($t.TaskName)" -Message "Disabled update task: $($t.TaskPath)$($t.TaskName)"
            }
        }
        catch {
            Write-Log -Level 'WARN' -Module 'UpdateBlocker' -Target $tPath -Message "Could not enumerate tasks at '$tPath': $($_.Exception.Message)"
        }
    }
}

function Restore-WindowsUpdate {
    [CmdletBinding()]
    param(
        [ValidateSet('Live', 'Offline')]
        [string]$Mode = 'Live',

        [string]$ControlSet = 'ControlSet001',

        [switch]$DryRun
    )

    $wuServices = @('wuauserv', 'UsoSvc', 'WaaSMedicSvc', 'DoSvc')
    $wuTaskPaths = @(
        '\Microsoft\Windows\WindowsUpdate\',
        '\Microsoft\Windows\UpdateOrchestrator\',
        '\Microsoft\Windows\WaaSMedic\'
    )

    if ($DryRun) {
        Write-Log -Level 'DRY-RUN' -Module 'UpdateBlocker' -Target 'WindowsUpdate' -Message "Would restore Windows Update policies, services ($($wuServices -join ', ')), and scheduled tasks ($Mode)."
        return
    }

    if ($Mode -eq 'Offline') {
        $offWu = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
        $offAu = "$offWu\AU"
        Invoke-UpdateNative { & reg.exe delete $offWu /v DisableWindowsUpdateAccess /f }
        Invoke-UpdateNative { & reg.exe delete $offWu /v DoNotConnectToWindowsUpdateInternetLocations /f }
        Invoke-UpdateNative { & reg.exe delete $offAu /v NoAutoUpdate /f }
        Invoke-UpdateNative { & reg.exe delete $offAu /v AUOptions /f }
        foreach ($svc in $wuServices) {
            Invoke-UpdateNative { & reg.exe add "HKLM\OFFLINE_SYSTEM\$ControlSet\Services\$svc" /v Start /t REG_DWORD /d 3 /f }
        }
        Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target 'Offline' -Message 'Restored offline Windows Update services and policies.'
        return
    }

    $wuKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    $auKey = "$wuKey\AU"
    if (Test-Path -Path $wuKey) {
        Remove-ItemProperty -Path $wuKey -Name 'DisableWindowsUpdateAccess' -Force -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path $wuKey -Name 'DoNotConnectToWindowsUpdateInternetLocations' -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -Path $auKey) {
        Remove-ItemProperty -Path $auKey -Name 'NoAutoUpdate' -Force -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path $auKey -Name 'AUOptions' -Force -ErrorAction SilentlyContinue
    }

    foreach ($svcName in $wuServices) {
        $regSvcPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$svcName"
        if (Test-Path -Path $regSvcPath) {
            Set-ItemProperty -Path $regSvcPath -Name 'Start' -Value 3 -Type DWord -Force -ErrorAction SilentlyContinue
        }
        if ($svcName -ne 'WaaSMedicSvc') {
            Set-Service -Name $svcName -StartupType Manual -ErrorAction SilentlyContinue
        }
        Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target $svcName -Message "Restored service '$svcName' to Manual (Start = 3)."
    }

    foreach ($tPath in $wuTaskPaths) {
        $tasks = Get-ScheduledTask -TaskPath $tPath -ErrorAction SilentlyContinue
        foreach ($t in @($tasks)) {
            if (-not $t) { continue }
            Enable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction SilentlyContinue | Out-Null
        }
    }
    Write-Log -Level 'INFO' -Module 'UpdateBlocker' -Target 'WindowsUpdate' -Message 'Re-enabled Windows Update services, policies, and scheduled tasks.'
}

Export-ModuleMember -Function Disable-WindowsUpdate, Restore-WindowsUpdate

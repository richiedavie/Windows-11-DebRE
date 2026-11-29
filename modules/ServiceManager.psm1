function Set-DebloatServices {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Services,

        [Parameter(Mandatory)]
        [string]$BackupDir,

        [ValidateSet('Live', 'Offline')]
        [string]$Mode = 'Live',

        [string]$ControlSet = 'ControlSet001',

        [switch]$DryRun
    )

    if ($DryRun) {
        foreach ($svc in $Services) {
            Write-DebloatLog -Level 'DRY-RUN' -Message "Would backup service state and set '$($svc.name)' ($Mode) -> $($svc.targetStartType)"
        }
        return
    }

    if (-not (Test-Path -Path $BackupDir)) {
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    }

    $stateBackup = @()

    if ($Mode -eq 'Live') {
        foreach ($svc in $Services) {
            try {
                $existing = Get-Service -Name $svc.name -ErrorAction SilentlyContinue
                if (-not $existing) {
                    Write-Log -Level 'WARN' -Module 'ServiceManager' -Target $svc.name -Message "Service not found: $($svc.name)"
                    continue
                }

                $stateBackup += [PSCustomObject]@{
                    name      = $existing.Name
                    startType = $existing.StartType.ToString()
                    status    = $existing.Status.ToString()
                }

                if ($svc.targetStartType -eq 'Disabled' -and $existing.Status -eq 'Running') {
                    Stop-Service -Name $existing.Name -Force -ErrorAction Stop
                }
                Set-Service -Name $existing.Name -StartupType $svc.targetStartType -ErrorAction Stop
                Write-Log -Level 'INFO' -Module 'ServiceManager' -Target $existing.Name -Message "Set service '$($existing.Name)' StartupType to $($svc.targetStartType)"
            }
            catch {
                Write-Log -Level 'ERROR' -Module 'ServiceManager' -Target $svc.name -Message "Failed configuring service '$($svc.name)': $($_.Exception.Message)" -ErrorRecord $_
            }
        }
    }
    else {
        foreach ($svc in $Services) {
            try {
                $svcKey = "HKLM\OFFLINE_SYSTEM\$ControlSet\Services\$($svc.name)"
                $prevEap = $ErrorActionPreference
                $ErrorActionPreference = 'Continue'
                try { $queryOut = & reg.exe query $svcKey /v Start 2>$null } finally { $ErrorActionPreference = $prevEap }
                if ($LASTEXITCODE -ne 0) {
                    Write-Log -Level 'WARN' -Module 'ServiceManager' -Target $svc.name -Message "Offline service key not found: $svcKey"
                    continue
                }

                $currentStart = $null
                foreach ($line in $queryOut) {
                    if ($line -match 'Start\s+REG_DWORD\s+0x([0-9a-fA-F]+)') {
                        $currentStart = [Convert]::ToInt32($Matches[1], 16)
                    }
                }

                $stateBackup += [PSCustomObject]@{
                    name         = $svc.name
                    controlSet   = $ControlSet
                    offlineStart = $currentStart
                }

                & reg.exe add $svcKey /v Start /t REG_DWORD /d "$($svc.offlineStartValue)" /f | Out-Null
                if ($LASTEXITCODE -ne 0) {
                    throw "Failed to set offline service '$($svc.name)' Start value"
                }
                Write-Log -Level 'INFO' -Module 'ServiceManager' -Target $svc.name -Message "Set offline service '$($svc.name)' Start = $($svc.offlineStartValue)"
            }
            catch {
                Write-Log -Level 'ERROR' -Module 'ServiceManager' -Target $svc.name -Message "Failed configuring offline service '$($svc.name)': $($_.Exception.Message)" -ErrorRecord $_
            }
        }
    }

    $backupFile = Join-Path $BackupDir 'services.json'
    $stateBackup | ConvertTo-Json -Depth 4 | Set-Content -Path $backupFile -Encoding UTF8
    Write-DebloatLog -Level 'INFO' -Message "Saved service state backup to '$backupFile'"
}

function Restore-ServiceState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$BackupDir,

        [ValidateSet('Live', 'Offline')]
        [string]$Mode = 'Live',

        [string]$ControlSet = 'ControlSet001',

        [switch]$DryRun
    )

    $backupFile = Join-Path $BackupDir 'services.json'
    if (-not (Test-Path -Path $backupFile -PathType Leaf)) {
        throw "Service backup file not found: $backupFile"
    }

    $entries = @(Get-Content -Path $backupFile -Raw -Encoding UTF8 | ConvertFrom-Json)
    foreach ($entry in $entries) {
        if ($DryRun) {
            Write-DebloatLog -Level 'DRY-RUN' -Message "Would restore service '$($entry.name)'"
            continue
        }

        try {
            if ($Mode -eq 'Live') {
                Set-Service -Name $entry.name -StartupType $entry.startType -ErrorAction Stop
                if ($entry.status -eq 'Running') {
                    Start-Service -Name $entry.name -ErrorAction SilentlyContinue
                }
                Write-Log -Level 'INFO' -Module 'ServiceManager' -Target $entry.name -Message "Restored service '$($entry.name)' to $($entry.startType) ($($entry.status))"
            }
            else {
                $cs = if ($entry.controlSet) { $entry.controlSet } else { $ControlSet }
                $svcKey = "HKLM\OFFLINE_SYSTEM\$cs\Services\$($entry.name)"
                if ($null -ne $entry.offlineStart) {
                    & reg.exe add $svcKey /v Start /t REG_DWORD /d "$($entry.offlineStart)" /f | Out-Null
                    Write-Log -Level 'INFO' -Module 'ServiceManager' -Target $entry.name -Message "Restored offline service '$($entry.name)' Start = $($entry.offlineStart)"
                }
            }
        }
        catch {
            Write-Log -Level 'ERROR' -Module 'ServiceManager' -Target $entry.name -Message "Failed restoring service '$($entry.name)': $($_.Exception.Message)" -ErrorRecord $_
        }
    }
}

function Invoke-SystemRestoreCheckpoint {
    [CmdletBinding()]
    param(
        [string]$Description = 'Windows11-debre',
        [switch]$DryRun
    )

    if ($DryRun) {
        Write-Log -Level 'DRY-RUN' -Module 'SystemRestore' -Target $Description -Message "Would auto-enable System Protection (VSS/swprv + Enable-ComputerRestore) and create Restore Point '$Description'."
        return
    }

    try {
        $sysDrive = if ($env:SystemDrive) { $env:SystemDrive } else { 'C:' }

        # 1. Ensure VSS and swprv services are not Disabled
        foreach ($svcName in @('VSS', 'swprv', 'SDRSVC')) {
            $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
            if ($svc -and $svc.StartType -eq 'Disabled') {
                Set-Service -Name $svcName -StartupType Manual -ErrorAction SilentlyContinue
                Write-Log -Level 'INFO' -Module 'SystemRestore' -Target $svcName -Message "Enabled required restore service '$svcName' (StartupType -> Manual)."
            }
        }
        Start-Service -Name 'VSS' -ErrorAction SilentlyContinue

        # 2. Remove Group Policy System Restore blocks if present
        $srPolicyKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore'
        if (Test-Path -Path $srPolicyKey) {
            Remove-ItemProperty -Path $srPolicyKey -Name 'DisableSR' -Force -ErrorAction SilentlyContinue
            Remove-ItemProperty -Path $srPolicyKey -Name 'DisableConfig' -Force -ErrorAction SilentlyContinue
        }

        # 3. Automatically enable System Protection on the OS drive
        Enable-ComputerRestore -Drive "$sysDrive\" -ErrorAction Stop
        Write-Log -Level 'INFO' -Module 'SystemRestore' -Target "$sysDrive\" -Message "Verified/enabled System Protection on $sysDrive\."

        # 4. Allow multiple restore points within 24 hours (bypass 1440-minute default throttle)
        $srKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
        if (Test-Path -Path $srKey) {
            Set-ItemProperty -Path $srKey -Name 'SystemRestorePointCreationFrequency' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        }

        # 5. Create the System Restore Point
        Checkpoint-Computer -Description $Description -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
        Write-Log -Level 'INFO' -Module 'SystemRestore' -Target $Description -Message "Created System Restore Point '$Description'."
    }
    catch {
        Write-Log -Level 'WARN' -Module 'SystemRestore' -Target $Description -Message "Could not create System Restore Point: $($_.Exception.Message)"
    }
}

Export-ModuleMember -Function Set-DebloatServices, Restore-ServiceState, Invoke-SystemRestoreCheckpoint

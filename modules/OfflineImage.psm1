function Get-OfflineControlSet {
    [CmdletBinding()]
    param()

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $output = & reg.exe query 'HKLM\OFFLINE_SYSTEM\Select' /v Current 2>$null } finally { $ErrorActionPreference = $prevEap }
    if ($LASTEXITCODE -eq 0 -and $output) {
        foreach ($line in $output) {
            if ($line -match 'Current\s+REG_DWORD\s+0x([0-9a-fA-F]+)') {
                $num = [Convert]::ToInt32($Matches[1], 16)
                return ('ControlSet{0:D3}' -f $num)
            }
        }
    }
    Write-DebloatLog -Level 'WARN' -Message "Could not query HKLM\OFFLINE_SYSTEM\Select\Current; defaulting to ControlSet001."
    return 'ControlSet001'
}

function Mount-OfflineWindowsImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$WimPath,

        [Parameter(Mandatory)]
        [int]$ImageIndex,

        [Parameter(Mandatory)]
        [string]$MountPath,

        [switch]$DryRun
    )

    if (-not (Test-Path -Path $WimPath -PathType Leaf)) {
        throw "WIM file not found: $WimPath"
    }

    if ($DryRun) {
        Write-DebloatLog -Level 'DRY-RUN' -Message "Would mount '$WimPath' (Index $ImageIndex) to '$MountPath' and load offline registry hives."
        return
    }

    if (-not (Test-Path -Path $MountPath)) {
        New-Item -ItemType Directory -Path $MountPath -Force | Out-Null
    }

    try {
        Write-Log -Level 'INFO' -Module 'OfflineImage' -Target $WimPath -Message "Mounting '$WimPath' (Index $ImageIndex) to '$MountPath'..."
        Mount-WindowsImage -ImagePath $WimPath -Index $ImageIndex -Path $MountPath -ErrorAction Stop | Out-Null

        $hives = @(
            @{ Name = 'HKLM\OFFLINE_SOFTWARE'; File = (Join-Path $MountPath 'Windows\System32\config\SOFTWARE') },
            @{ Name = 'HKLM\OFFLINE_SYSTEM';   File = (Join-Path $MountPath 'Windows\System32\config\SYSTEM') },
            @{ Name = 'HKU\OFFLINE_DEFAULT';   File = (Join-Path $MountPath 'Users\Default\NTUSER.DAT') }
        )

        foreach ($hive in $hives) {
            Write-Log -Level 'INFO' -Module 'OfflineImage' -Target $hive.Name -Message "Loading offline hive $($hive.Name)..."
            & reg.exe load $hive.Name $hive.File | Out-Null
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to load offline hive $($hive.Name) from $($hive.File)"
            }
        }
    }
    catch {
        Write-Log -Level 'ERROR' -Module 'OfflineImage' -Target $WimPath -Message "Offline image mount failed: $($_.Exception.Message)" -ErrorRecord $_
        throw
    }
}

function Dismount-OfflineWindowsImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$MountPath,

        [switch]$Discard,

        [switch]$DryRun
    )

    if ($DryRun) {
        Write-DebloatLog -Level 'DRY-RUN' -Message "Would unload offline registry hives and dismount '$MountPath'."
        return
    }

    [gc]::Collect()
    [gc]::WaitForPendingFinalizers()

    foreach ($hiveName in @('HKLM\OFFLINE_SOFTWARE', 'HKLM\OFFLINE_SYSTEM', 'HKU\OFFLINE_DEFAULT')) {
        $unloaded = $false
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try { & reg.exe unload $hiveName 2>$null | Out-Null } finally { $ErrorActionPreference = $prevEap }
            if ($LASTEXITCODE -eq 0) {
                $unloaded = $true
                break
            }
            [gc]::Collect()
            [gc]::WaitForPendingFinalizers()
            Start-Sleep -Milliseconds 500
        }
        if (-not $unloaded) {
            Write-DebloatLog -Level 'WARN' -Message "Failed to unload offline hive '$hiveName' after 3 attempts."
        }
    }

    try {
        if ($Discard) {
            Write-Log -Level 'WARN' -Module 'OfflineImage' -Target $MountPath -Message "Dismounting '$MountPath' with -Discard..."
            Dismount-WindowsImage -Path $MountPath -Discard -ErrorAction Stop | Out-Null
        }
        else {
            Write-Log -Level 'INFO' -Module 'OfflineImage' -Target $MountPath -Message "Saving and dismounting '$MountPath'..."
            Dismount-WindowsImage -Path $MountPath -Save -ErrorAction Stop | Out-Null
        }
    }
    catch {
        Write-Log -Level 'ERROR' -Module 'OfflineImage' -Target $MountPath -Message "Offline image dismount failed: $($_.Exception.Message)" -ErrorRecord $_
        throw
    }
}

Export-ModuleMember -Function Get-OfflineControlSet, Mount-OfflineWindowsImage, Dismount-OfflineWindowsImage

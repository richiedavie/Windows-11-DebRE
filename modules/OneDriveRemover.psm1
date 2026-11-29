function Remove-OneDrive {
    [CmdletBinding()]
    param(
        [ValidateSet('Live', 'Offline')]
        [string]$Mode = 'Live',

        [string]$MountPath,

        [switch]$DryRun
    )

    if ($Mode -eq 'Offline' -and [string]::IsNullOrWhiteSpace($MountPath)) {
        throw "MountPath is required when Mode is 'Offline'."
    }

    if ($Mode -eq 'Offline') {
        $offlineSetup64 = Join-Path $MountPath 'Windows\SysWOW64\OneDriveSetup.exe'
        $offlineSetup32 = Join-Path $MountPath 'Windows\System32\OneDriveSetup.exe'
        $offlineShortcut = Join-Path $MountPath 'Users\Default\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\OneDrive.lnk'

        if ($DryRun) {
            Write-Log -Level 'DRY-RUN' -Module 'OneDriveRemover' -Target $MountPath -Message "Would remove OneDriveSetup from HKU\OFFLINE_DEFAULT\...\Run and delete offline OneDrive binaries/shortcuts under '$MountPath'."
            return
        }

        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            & reg.exe delete 'HKU\OFFLINE_DEFAULT\Software\Microsoft\Windows\CurrentVersion\Run' /v 'OneDriveSetup' /f 2>$null | Out-Null
            & reg.exe delete 'HKU\OFFLINE_DEFAULT\Software\Microsoft\Windows\CurrentVersion\Run' /v 'OneDrive' /f 2>$null | Out-Null
        }
        finally {
            $ErrorActionPreference = $prevEap
        }

        foreach ($item in @($offlineSetup64, $offlineSetup32, $offlineShortcut)) {
            if (Test-Path -Path $item) {
                Remove-Item -Path $item -Force -ErrorAction SilentlyContinue
                Write-Log -Level 'INFO' -Module 'OneDriveRemover' -Target $item -Message "Deleted offline OneDrive artifact: $item"
            }
        }
        return
    }

    $sysRoot = if ($env:SystemRoot) { $env:SystemRoot } else { 'C:\Windows' }
    $localAppData = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { 'C:\Users\Default\AppData\Local' }
    $programData = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    $appData = if ($env:APPDATA) { $env:APPDATA } else { 'C:\Users\Default\AppData\Roaming' }

    $setupCandidates = @(
        "$sysRoot\SysWOW64\OneDriveSetup.exe",
        "$sysRoot\System32\OneDriveSetup.exe"
    )
    $clsidKeys = @(
        'HKCU:\Software\Classes\CLSID\{018D5C66-4533-4307-9B53-224DE2ED1FE6}',
        'HKCU:\Software\Classes\Wow6432Node\CLSID\{018D5C66-4533-4307-9B53-224DE2ED1FE6}'
    )
    $residualFolders = @(
        "$localAppData\Microsoft\OneDrive",
        "$programData\Microsoft OneDrive"
    )

    if ($DryRun) {
        Write-Log -Level 'DRY-RUN' -Module 'OneDriveRemover' -Target 'OneDrive.exe' -Message 'Would terminate OneDrive.exe and run OneDriveSetup.exe /uninstall.'
        Write-Log -Level 'DRY-RUN' -Module 'OneDriveRemover' -Target 'ExplorerSidebar' -Message 'Would unpin OneDrive from File Explorer sidebar (System.IsPinnedToNameSpaceTree = 0) and clear Run startup key.'
        foreach ($f in $residualFolders) {
            Write-Log -Level 'DRY-RUN' -Module 'OneDriveRemover' -Target $f -Message "Would delete residual OneDrive folder: $f"
        }
        return
    }

    # 1. Stop running OneDrive processes
    $odProcs = Get-Process -Name 'OneDrive' -ErrorAction SilentlyContinue
    if ($odProcs) {
        $odProcs | Stop-Process -Force -ErrorAction SilentlyContinue
        Write-Log -Level 'INFO' -Module 'OneDriveRemover' -Target 'OneDrive' -Message 'Stopped OneDrive.exe process(es).'
    }

    # 2. Execute OneDriveSetup.exe /uninstall
    foreach ($setupExe in $setupCandidates) {
        if (Test-Path -Path $setupExe -PathType Leaf) {
            try {
                Write-Log -Level 'INFO' -Module 'OneDriveRemover' -Target $setupExe -Message "Running OneDrive uninstaller: $setupExe /uninstall"
                Start-Process -FilePath $setupExe -ArgumentList '/uninstall' -Wait -NoNewWindow -ErrorAction Stop | Out-Null
            }
            catch {
                Write-Log -Level 'ERROR' -Module 'OneDriveRemover' -Target $setupExe -Message "Failed running OneDrive uninstaller '$setupExe': $($_.Exception.Message)" -ErrorRecord $_
            }
        }
    }

    # 3. Unpin OneDrive from File Explorer navigation pane & remove Run keys
    foreach ($key in $clsidKeys) {
        try {
            if (-not (Test-Path -Path $key)) {
                New-Item -Path $key -Force | Out-Null
            }
            Set-ItemProperty -Path $key -Name 'System.IsPinnedToNameSpaceTree' -Value 0 -Type DWord -Force -ErrorAction Stop
            Write-Log -Level 'INFO' -Module 'OneDriveRemover' -Target $key -Message "Unpinned OneDrive sidebar CLSID: $key"
        }
        catch {
            Write-Log -Level 'ERROR' -Module 'OneDriveRemover' -Target $key -Message "Failed unpinning OneDrive CLSID '$key': $($_.Exception.Message)" -ErrorRecord $_
        }
    }

    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    if (Test-Path -Path $runKey) {
        Remove-ItemProperty -Path $runKey -Name 'OneDrive' -Force -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path $runKey -Name 'OneDriveSetup' -Force -ErrorAction SilentlyContinue
    }

    # 4. Delete residual OneDrive folders and Start Menu shortcuts
    foreach ($folder in $residualFolders) {
        if (Test-Path -Path $folder) {
            try {
                Remove-Item -Path $folder -Recurse -Force -ErrorAction Stop
                Write-Log -Level 'INFO' -Module 'OneDriveRemover' -Target $folder -Message "Deleted OneDrive folder: $folder"
            }
            catch {
                Write-Log -Level 'WARN' -Module 'OneDriveRemover' -Target $folder -Message "Could not fully remove '$folder' (may clear after reboot): $($_.Exception.Message)"
            }
        }
    }

    $odShortcut = "$appData\Microsoft\Windows\Start Menu\Programs\OneDrive.lnk"
    if (Test-Path -Path $odShortcut) {
        Remove-Item -Path $odShortcut -Force -ErrorAction SilentlyContinue
        Write-Log -Level 'INFO' -Module 'OneDriveRemover' -Target $odShortcut -Message "Removed OneDrive shortcut: $odShortcut"
    }
}

Export-ModuleMember -Function Remove-OneDrive

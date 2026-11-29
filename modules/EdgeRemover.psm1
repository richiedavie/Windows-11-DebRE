function Test-IsWebViewComponent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    return ($Name -like '*WebView*' -or $Name -like 'Microsoft.Win32WebViewHost*' -or $Name -like 'MicrosoftEdgeWebView2*')
}

function Invoke-EdgeNative {
    param([scriptblock]$Cmd)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $Cmd 2>$null | Out-Null
    }
    catch {}
    finally {
        $ErrorActionPreference = $prev
    }
}

function Stop-EdgeProcesses {
    [CmdletBinding()]
    param(
        [switch]$IncludeLockingWebView,
        [switch]$DryRun
    )

    if ($DryRun) {
        Write-Log -Level 'DRY-RUN' -Module 'EdgeRemover' -Target 'Processes' -Message 'Would stop Edge services/tasks and terminate msedge.exe, MicrosoftEdgeUpdate.exe, elevation_service.exe, and locking msedgewebview2.exe processes.'
        return
    }

    foreach ($svcName in @('edgeupdate', 'edgeupdatem', 'MicrosoftEdgeElevationService')) {
        $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if ($svc) {
            Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
            Invoke-EdgeNative { & sc.exe delete $svcName }
            Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $svcName -Message "Stopped and removed Edge service: $svcName"
        }
    }

    try {
        $tasks = Get-ScheduledTask -TaskName 'MicrosoftEdgeUpdate*' -ErrorAction SilentlyContinue
        foreach ($t in @($tasks)) {
            if (-not $t) { continue }
            Unregister-ScheduledTask -TaskName $t.TaskName -Confirm:$false -ErrorAction SilentlyContinue
            Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $t.TaskName -Message "Unregistered scheduled task: $($t.TaskName)"
        }
    }
    catch {}

    foreach ($procName in @('msedge', 'MicrosoftEdgeUpdate', 'elevation_service', 'identity_helper', 'msedge_pwa_launcher')) {
        $procs = Get-Process -Name $procName -ErrorAction SilentlyContinue
        if ($procs) {
            $procs | Stop-Process -Force -ErrorAction SilentlyContinue
            Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $procName -Message "Stopped process(es): $procName"
        }
        Invoke-EdgeNative { & taskkill.exe /F /IM "$procName.exe" /T }
    }

    $webViewProcs = Get-Process -Name 'msedgewebview2' -ErrorAction SilentlyContinue
    foreach ($wv in @($webViewProcs)) {
        if (-not $wv) { continue }
        $isEdgeBrowserPath = ($wv.Path -and $wv.Path -like '*\Microsoft\Edge\Application\*' -and $wv.Path -notlike '*EdgeWebView*')
        if ($IncludeLockingWebView -or $isEdgeBrowserPath) {
            $wv | Stop-Process -Force -ErrorAction SilentlyContinue
            Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target 'msedgewebview2' -Message "Stopped locking msedgewebview2.exe process (PID $($wv.Id))."
        }
    }
}

function Remove-EdgeAppxPackages {
    [CmdletBinding()]
    param(
        [ValidateSet('Live', 'Offline')]
        [string]$Mode = 'Live',

        [string]$MountPath,

        [switch]$DryRun
    )

    if ($DryRun) {
        if ($Mode -eq 'Live') {
            Write-Log -Level 'DRY-RUN' -Module 'EdgeRemover' -Target 'Microsoft.MicrosoftEdge*' -Message 'Would mark EndOfLife/Deprovisioned and remove Microsoft.MicrosoftEdge* and Microsoft.Edge.GameAssist* packages (preserving all *WebView* packages).'
        }
        else {
            Write-Log -Level 'DRY-RUN' -Module 'EdgeRemover' -Target 'Microsoft.MicrosoftEdge*' -Message "Would remove offline Microsoft.MicrosoftEdge* provisioned packages from '$MountPath' (preserving all *WebView* packages)."
        }
        return
    }

    try {
        if ($Mode -eq 'Live') {
            $prov = Get-AppxProvisionedPackage -Online | Where-Object {
                $_.DisplayName -like 'Microsoft.MicrosoftEdge*' -or $_.DisplayName -like 'Microsoft.Edge.GameAssist*'
            }
            foreach ($pkg in @($prov)) {
                if (-not $pkg) { continue }
                if (Test-IsWebViewComponent -Name $pkg.DisplayName) {
                    Write-Log -Level 'WARN' -Module 'EdgeRemover' -Target $pkg.DisplayName -Message "Skipping protected WebView2 provisioned package: $($pkg.DisplayName)"
                    continue
                }
                $pkg | Remove-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Out-Null
                Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $pkg.DisplayName -Message "Removed Edge provisioned package: $($pkg.DisplayName)"
            }

            $userSid = $null
            try { $userSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value } catch {}

            $installed = Get-AppxPackage -AllUsers | Where-Object {
                $_.Name -like 'Microsoft.MicrosoftEdge*' -or $_.Name -like 'Microsoft.Edge.GameAssist*'
            }
            foreach ($pkg in @($installed)) {
                if (-not $pkg) { continue }
                if (Test-IsWebViewComponent -Name $pkg.Name) {
                    Write-Log -Level 'WARN' -Module 'EdgeRemover' -Target $pkg.Name -Message "Skipping protected WebView2 installed package: $($pkg.Name)"
                    continue
                }

                # Register EndOfLife & Deprovisioned keys so Windows 11 24H2 (Build 26100/26200) unlocks NonRemovable Appx removal
                if ($pkg.PackageFullName) {
                    $eolKeys = @("HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\EndOfLife\S-1-5-18\$($pkg.PackageFullName)")
                    if ($userSid) {
                        $eolKeys += "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\EndOfLife\$userSid\$($pkg.PackageFullName)"
                    }
                    foreach ($eol in $eolKeys) {
                        New-Item -Path $eol -Force -ErrorAction SilentlyContinue | Out-Null
                    }
                }
                if ($pkg.PackageFamilyName) {
                    New-Item -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\Deprovisioned\$($pkg.PackageFamilyName)" -Force -ErrorAction SilentlyContinue | Out-Null
                }

                # Trigger per-user EndOfLife removal first (clears Start Menu entry), then AllUsers removal
                if ($pkg.PackageFullName) {
                    Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction SilentlyContinue | Out-Null
                    Remove-AppxPackage -Package $pkg.PackageFullName -AllUsers -ErrorAction SilentlyContinue | Out-Null
                }
                else {
                    $pkg | Remove-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Out-Null
                }
                Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $pkg.Name -Message "Removed Edge Appx package: $($pkg.Name)"
            }
        }
        else {
            $prov = Get-AppxProvisionedPackage -Path $MountPath | Where-Object {
                $_.DisplayName -like 'Microsoft.MicrosoftEdge*' -or $_.DisplayName -like 'Microsoft.Edge.GameAssist*'
            }
            foreach ($pkg in @($prov)) {
                if (-not $pkg) { continue }
                if (Test-IsWebViewComponent -Name $pkg.DisplayName) {
                    Write-Log -Level 'WARN' -Module 'EdgeRemover' -Target $pkg.DisplayName -Message "Skipping protected offline WebView2 provisioned package: $($pkg.DisplayName)"
                    continue
                }
                $pkg | Remove-AppxProvisionedPackage -Path $MountPath -ErrorAction Stop | Out-Null
                Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $pkg.DisplayName -Message "Removed offline Edge provisioned package: $($pkg.DisplayName)"
            }
        }
    }
    catch {
        Write-Log -Level 'ERROR' -Module 'EdgeRemover' -Target 'Microsoft.MicrosoftEdge*' -Message "Failed removing Edge Appx package: $($_.Exception.Message)" -ErrorRecord $_
    }
}

function Remove-MicrosoftEdge {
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
        Remove-EdgeAppxPackages -Mode 'Offline' -MountPath $MountPath -DryRun:$DryRun

        $offlineMsDir = Join-Path $MountPath 'Program Files (x86)\Microsoft'
        if ($DryRun) {
            Write-Log -Level 'DRY-RUN' -Module 'EdgeRemover' -Target $offlineMsDir -Message "Would delete offline Edge directories under '$offlineMsDir\Edge*' (excluding *WebView*)."
            return
        }

        if (Test-Path -Path $offlineMsDir) {
            $edgeDirs = Get-ChildItem -Path $offlineMsDir -Directory -Filter 'Edge*' -ErrorAction SilentlyContinue
            foreach ($dir in @($edgeDirs)) {
                if (-not $dir) { continue }
                if (Test-IsWebViewComponent -Name $dir.Name) {
                    Write-Log -Level 'WARN' -Module 'EdgeRemover' -Target $dir.FullName -Message "Preserving offline WebView2 directory: $($dir.FullName)"
                    continue
                }
                Remove-Item -Path $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
                Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $dir.FullName -Message "Deleted offline Edge directory: $($dir.FullName)"
            }
        }
        return
    }

    # Live OS Edge removal workflow
    $programFilesX86 = if (-not [string]::IsNullOrWhiteSpace(${env:ProgramFiles(x86)})) { ${env:ProgramFiles(x86)} } else { 'C:\Program Files (x86)' }
    $localAppData = if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) { $env:LOCALAPPDATA } else { 'C:\Users\Default\AppData\Local' }
    $publicDir = if (-not [string]::IsNullOrWhiteSpace($env:PUBLIC)) { $env:PUBLIC } else { 'C:\Users\Public' }
    $userProfile = if (-not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) { $env:USERPROFILE } else { 'C:\Users\Default' }
    $programData = if (-not [string]::IsNullOrWhiteSpace($env:ProgramData)) { $env:ProgramData } else { 'C:\ProgramData' }
    $appData = if (-not [string]::IsNullOrWhiteSpace($env:APPDATA)) { $env:APPDATA } else { 'C:\Users\Default\AppData\Roaming' }
    $realDesktop = try { [Environment]::GetFolderPath('Desktop') } catch { "$userProfile\Desktop" }

    $edgeDevKey = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdateDev'
    $edgeUninstallKey = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge'
    $edgeUpdateUninstallKey = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge Update'
    $edgeAppPathsKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\msedge.exe'
    $edgeClientStateKey = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\ClientState\{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}'
    $edgeClientsKey = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}'

    $residualFolders = @(
        "$programFilesX86\Microsoft\Edge",
        "$programFilesX86\Microsoft\EdgeCore",
        "$programFilesX86\Microsoft\EdgeUpdate",
        "$programFilesX86\Microsoft\Temp",
        "$programData\Microsoft\EdgeUpdate",
        "$localAppData\Microsoft\Edge"
    )
    $shortcutPatterns = @(
        "$publicDir\Desktop\*Edge*.lnk",
        "$userProfile\Desktop\*Edge*.lnk",
        "$userProfile\OneDrive\Desktop\*Edge*.lnk",
        "$realDesktop\*Edge*.lnk",
        "$programData\Microsoft\Windows\Start Menu\Programs\*Edge*.lnk",
        "$appData\Microsoft\Windows\Start Menu\Programs\*Edge*.lnk",
        "$appData\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar\*Edge*.lnk"
    ) | Select-Object -Unique

    if ($DryRun) {
        Stop-EdgeProcesses -DryRun
        Write-Log -Level 'DRY-RUN' -Module 'EdgeRemover' -Target $edgeDevKey -Message "Would set '$edgeDevKey\AllowUninstall' = 1 and clear '$edgeUninstallKey\NoRemove'."
        Write-Log -Level 'DRY-RUN' -Module 'EdgeRemover' -Target 'setup.exe' -Message "Would locate '$programFilesX86\Microsoft\Edge\Application\*\Installer\setup.exe' and run '--uninstall --system-level --verbose-logging --force-uninstall'."
        Remove-EdgeAppxPackages -Mode 'Live' -DryRun
        foreach ($folder in $residualFolders) {
            Write-Log -Level 'DRY-RUN' -Module 'EdgeRemover' -Target $folder -Message "Would unlock ACLs and delete residual Edge folder: $folder"
        }
        foreach ($pattern in $shortcutPatterns) {
            Write-Log -Level 'DRY-RUN' -Module 'EdgeRemover' -Target $pattern -Message "Would delete Edge shortcuts matching: $pattern"
        }
        return
    }

    # 1. Stop Edge services, scheduled tasks, and processes
    Stop-EdgeProcesses

    # 2. Unlock Edge uninstallation flags in registry
    try {
        if (-not (Test-Path -Path $edgeDevKey)) {
            New-Item -Path $edgeDevKey -Force | Out-Null
        }
        Set-ItemProperty -Path $edgeDevKey -Name 'AllowUninstall' -Value 1 -Type DWord -Force -ErrorAction Stop

        if (Test-Path -Path $edgeUninstallKey) {
            Set-ItemProperty -Path $edgeUninstallKey -Name 'NoRemove' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -Path $edgeClientStateKey) {
            Remove-ItemProperty -Path $edgeClientStateKey -Name 'experiment_control_labels' -Force -ErrorAction SilentlyContinue
            Set-ItemProperty -Path $edgeClientStateKey -Name 'AllowUninstall' -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        }
        Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $edgeDevKey -Message 'Unlocked Edge uninstall flags in registry.'
    }
    catch {
        Write-Log -Level 'ERROR' -Module 'EdgeRemover' -Target $edgeDevKey -Message "Failed unlocking Edge registry flags: $($_.Exception.Message)" -ErrorRecord $_
    }

    # 3. Dynamically locate and invoke setup.exe --force-uninstall
    $setupCandidates = @(
        "$programFilesX86\Microsoft\Edge\Application\*\Installer\setup.exe",
        "$programFilesX86\Microsoft\EdgeCore\*\Installer\setup.exe"
    )
    $setupExe = foreach ($pat in $setupCandidates) {
        Get-ChildItem -Path $pat -ErrorAction SilentlyContinue
    }
    $setupExe = $setupExe | Sort-Object FullName -Descending | Select-Object -First 1

    if ($setupExe) {
        try {
            $uninstallArgs = @('--uninstall', '--system-level', '--verbose-logging', '--force-uninstall')
            Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $setupExe.FullName -Message "Executing Edge uninstaller: $($setupExe.FullName) $($uninstallArgs -join ' ')"
            $proc = Start-Process -FilePath $setupExe.FullName -ArgumentList $uninstallArgs -Wait -PassThru -NoNewWindow -ErrorAction Stop
            if ($proc -and $proc.ExitCode -ne 0) {
                Write-Log -Level 'WARN' -Module 'EdgeRemover' -Target $setupExe.FullName -Message "Edge setup.exe returned exit code $($proc.ExitCode); enforcing direct Appx + ACL directory purge..."
                Stop-EdgeProcesses -IncludeLockingWebView
            }
        }
        catch {
            Write-Log -Level 'WARN' -Module 'EdgeRemover' -Target $setupExe.FullName -Message "Edge setup.exe skipped/blocked ($($_.Exception.Message)); enforcing direct Appx + ACL directory purge..."
        }
    }
    else {
        Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target 'setup.exe' -Message 'Edge setup.exe not present; proceeding with direct Appx and directory cleanup.'
    }

    # 4. Deprovision & remove Microsoft.MicrosoftEdge* Appx packages (strictly preserving WebView2)
    Remove-EdgeAppxPackages -Mode 'Live'

    # 5. Force-delete residual Edge folders (granting Admin ownership if locked on 24H2; never touching EdgeWebView)
    Stop-EdgeProcesses -IncludeLockingWebView
    foreach ($folder in $residualFolders) {
        if ([string]::IsNullOrWhiteSpace($folder) -or (Test-IsWebViewComponent -Name $folder)) {
            continue
        }
        if (Test-Path -Path $folder) {
            Invoke-EdgeNative { & takeown.exe /F "$folder" /R /A /D Y }
            Invoke-EdgeNative { & icacls.exe "$folder" /grant "*S-1-5-32-544:F" /T /C /Q }
            Remove-Item -Path $folder -Recurse -Force -ErrorAction SilentlyContinue
            if (Test-Path -Path $folder) {
                Invoke-EdgeNative { & cmd.exe /c "rd /s /q `"$folder`"" }
            }
            if (-not (Test-Path -Path $folder)) {
                Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $folder -Message "Deleted Edge folder: $folder"
            }
            else {
                Write-Log -Level 'WARN' -Module 'EdgeRemover' -Target $folder -Message "Some locked files in '$folder' will be cleared after reboot."
            }
        }
    }

    # Clean Edge registration keys (never touching WebView2 {F3017226-FE2A-4295-8BDF-00C3A9A7E4C5})
    foreach ($regKey in @($edgeUninstallKey, $edgeUpdateUninstallKey, $edgeAppPathsKey, $edgeClientsKey, $edgeClientStateKey)) {
        if (Test-Path -Path $regKey) {
            try {
                Remove-Item -Path $regKey -Recurse -Force -ErrorAction Stop
                Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $regKey -Message "Removed Edge registry key: $regKey"
            }
            catch {
                Write-Log -Level 'ERROR' -Module 'EdgeRemover' -Target $regKey -Message "Failed removing Edge registry key '$regKey': $($_.Exception.Message)" -ErrorRecord $_
            }
        }
    }

    foreach ($pattern in $shortcutPatterns) {
        if ([string]::IsNullOrWhiteSpace($pattern)) { continue }
        $shortcuts = Get-ChildItem -Path $pattern -Force -ErrorAction SilentlyContinue
        foreach ($lnk in @($shortcuts)) {
            if (-not $lnk) { continue }
            Remove-Item -Path $lnk.FullName -Force -ErrorAction SilentlyContinue
            Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $lnk.FullName -Message "Removed Edge shortcut: $($lnk.FullName)"
        }
    }

    # Refresh Start Menu & Shell icons so Edge disappears immediately
    Invoke-EdgeNative { & ie4uinit.exe -show }
    Stop-Process -Name 'StartMenuExperienceHost' -Force -ErrorAction SilentlyContinue
    Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target 'StartMenu' -Message 'Refreshed Windows 11 Start Menu & shell icon cache.'
}

Export-ModuleMember -Function Test-IsWebViewComponent, Stop-EdgeProcesses, Remove-EdgeAppxPackages, Remove-MicrosoftEdge

function Test-IsWebViewComponent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    return ($Name -like '*WebView*' -or $Name -like 'Microsoft.Win32WebViewHost*' -or $Name -like 'MicrosoftEdgeWebView2*')
}

function Stop-EdgeProcesses {
    [CmdletBinding()]
    param(
        [switch]$IncludeLockingWebView,
        [switch]$DryRun
    )

    if ($DryRun) {
        Write-DebloatLog -Level 'DRY-RUN' -Message 'Would terminate running msedge.exe, MicrosoftEdgeUpdate.exe, and msedgewebview2.exe (only if locking Edge installer) processes.'
        return
    }

    foreach ($procName in @('msedge', 'MicrosoftEdgeUpdate')) {
        $procs = Get-Process -Name $procName -ErrorAction SilentlyContinue
        if ($procs) {
            $procs | Stop-Process -Force -ErrorAction SilentlyContinue
            Write-DebloatLog -Level 'INFO' -Message "Stopped process(es): $procName"
        }
        & taskkill.exe /F /IM "$procName.exe" /T 2>$null | Out-Null
    }

    $webViewProcs = Get-Process -Name 'msedgewebview2' -ErrorAction SilentlyContinue
    foreach ($wv in @($webViewProcs)) {
        if (-not $wv) { continue }
        $isEdgeBrowserPath = ($wv.Path -and $wv.Path -like '*\Microsoft\Edge\Application\*' -and $wv.Path -notlike '*EdgeWebView*')
        if ($IncludeLockingWebView -or $isEdgeBrowserPath) {
            $wv | Stop-Process -Force -ErrorAction SilentlyContinue
            Write-DebloatLog -Level 'INFO' -Message "Stopped locking msedgewebview2.exe process (PID $($wv.Id))."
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
            Write-DebloatLog -Level 'DRY-RUN' -Message 'Would remove Microsoft.MicrosoftEdge.Stable* provisioned and AllUsers Appx packages (preserving all *WebView* packages).'
        }
        else {
            Write-DebloatLog -Level 'DRY-RUN' -Message "Would remove offline Microsoft.MicrosoftEdge.Stable* provisioned packages from '$MountPath' (preserving all *WebView* packages)."
        }
        return
    }

    try {
        if ($Mode -eq 'Live') {
            $prov = Get-AppxProvisionedPackage -Online | Where-Object { $_.DisplayName -like 'Microsoft.MicrosoftEdge.Stable*' }
            foreach ($pkg in @($prov)) {
                if (-not $pkg) { continue }
                if (Test-IsWebViewComponent -Name $pkg.DisplayName) {
                    Write-Log -Level 'WARN' -Module 'EdgeRemover' -Target $pkg.DisplayName -Message "Skipping protected WebView2 provisioned package: $($pkg.DisplayName)"
                    continue
                }
                $pkg | Remove-AppxProvisionedPackage -Online -ErrorAction Stop | Out-Null
                Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $pkg.DisplayName -Message "Removed Edge provisioned package: $($pkg.DisplayName)"
            }

            $installed = Get-AppxPackage -AllUsers | Where-Object { $_.Name -like 'Microsoft.MicrosoftEdge.Stable*' }
            foreach ($pkg in @($installed)) {
                if (-not $pkg) { continue }
                if (Test-IsWebViewComponent -Name $pkg.Name) {
                    Write-Log -Level 'WARN' -Module 'EdgeRemover' -Target $pkg.Name -Message "Skipping protected WebView2 installed package: $($pkg.Name)"
                    continue
                }
                $pkg | Remove-AppxPackage -AllUsers -ErrorAction Stop | Out-Null
                Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $pkg.Name -Message "Removed Edge AllUsers package: $($pkg.Name)"
            }
        }
        else {
            $prov = Get-AppxProvisionedPackage -Path $MountPath | Where-Object { $_.DisplayName -like 'Microsoft.MicrosoftEdge.Stable*' }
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
        Write-Log -Level 'ERROR' -Module 'EdgeRemover' -Target 'Microsoft.MicrosoftEdge.Stable*' -Message "Failed removing Edge Appx package: $($_.Exception.Message)" -ErrorRecord $_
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
            Write-DebloatLog -Level 'DRY-RUN' -Message "Would delete offline Edge directories under '$offlineMsDir\Edge*' (excluding *WebView*)."
            return
        }

        if (Test-Path -Path $offlineMsDir) {
            $edgeDirs = Get-ChildItem -Path $offlineMsDir -Directory -Filter 'Edge*' -ErrorAction SilentlyContinue
            foreach ($dir in @($edgeDirs)) {
                if (-not $dir) { continue }
                if (Test-IsWebViewComponent -Name $dir.Name) {
                    Write-DebloatLog -Level 'WARN' -Message "Preserving offline WebView2 directory: $($dir.FullName)"
                    continue
                }
                Remove-Item -Path $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
                Write-DebloatLog -Level 'INFO' -Message "Deleted offline Edge directory: $($dir.FullName)"
            }
        }
        return
    }

    # Live OS Edge removal workflow
    $programFilesX86 = if (-not [string]::IsNullOrWhiteSpace(${env:ProgramFiles(x86)})) { ${env:ProgramFiles(x86)} } else { 'C:\Program Files (x86)' }
    $localAppData = if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) { $env:LOCALAPPDATA } else { 'C:\Users\Default\AppData\Local' }
    $publicDir = if (-not [string]::IsNullOrWhiteSpace($env:PUBLIC)) { $env:PUBLIC } else { 'C:\Users\Public' }
    $programData = if (-not [string]::IsNullOrWhiteSpace($env:ProgramData)) { $env:ProgramData } else { 'C:\ProgramData' }
    $appData = if (-not [string]::IsNullOrWhiteSpace($env:APPDATA)) { $env:APPDATA } else { 'C:\Users\Default\AppData\Roaming' }

    $edgeDevKey = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdateDev'
    $residualFolders = @(
        "$programFilesX86\Microsoft\Edge",
        "$programFilesX86\Microsoft\EdgeCore",
        "$programFilesX86\Microsoft\EdgeUpdate",
        "$localAppData\Microsoft\Edge"
    )
    $shortcutPatterns = @(
        "$publicDir\Desktop\*Edge*.lnk",
        "$programData\Microsoft\Windows\Start Menu\Programs\*Edge*.lnk",
        "$appData\Microsoft\Windows\Start Menu\Programs\*Edge*.lnk"
    )

    if ($DryRun) {
        Stop-EdgeProcesses -DryRun
        Write-DebloatLog -Level 'DRY-RUN' -Message "Would set registry '$edgeDevKey\AllowUninstall' = 1 (DWord) to allow Edge uninstallation."
        Write-DebloatLog -Level 'DRY-RUN' -Message "Would locate '$programFilesX86\Microsoft\Edge\Application\*\Installer\setup.exe' and run '--uninstall --system-level --verbose-logging --force-uninstall'."
        Remove-EdgeAppxPackages -Mode 'Live' -DryRun
        foreach ($folder in $residualFolders) {
            Write-DebloatLog -Level 'DRY-RUN' -Message "Would delete residual Edge folder: $folder"
        }
        foreach ($pattern in $shortcutPatterns) {
            Write-DebloatLog -Level 'DRY-RUN' -Message "Would delete Edge shortcuts matching: $pattern"
        }
        return
    }

    # 1. Terminate running Edge processes
    Stop-EdgeProcesses

    # 2. Set AllowUninstall = 1
    try {
        if (-not (Test-Path -Path $edgeDevKey)) {
            New-Item -Path $edgeDevKey -Force | Out-Null
        }
        Set-ItemProperty -Path $edgeDevKey -Name 'AllowUninstall' -Value 1 -Type DWord -Force -ErrorAction Stop
        Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $edgeDevKey -Message "Set '$edgeDevKey\AllowUninstall' = 1."
    }
    catch {
        Write-Log -Level 'ERROR' -Module 'EdgeRemover' -Target $edgeDevKey -Message "Failed to set AllowUninstall: $($_.Exception.Message)" -ErrorRecord $_
    }

    # 3. Dynamically locate and invoke setup.exe --force-uninstall
    $installerPattern = "$programFilesX86\Microsoft\Edge\Application\*\Installer\setup.exe"
    $setupExe = Get-ChildItem -Path $installerPattern -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1
    if ($setupExe) {
        try {
            $uninstallArgs = @('--uninstall', '--system-level', '--verbose-logging', '--force-uninstall')
            Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $setupExe.FullName -Message "Executing Edge uninstaller: $($setupExe.FullName) $($uninstallArgs -join ' ')"
            $proc = Start-Process -FilePath $setupExe.FullName -ArgumentList $uninstallArgs -Wait -PassThru -NoNewWindow -ErrorAction Stop
            if ($proc -and $proc.ExitCode -ne 0) {
                Write-Log -Level 'WARN' -Module 'EdgeRemover' -Target $setupExe.FullName -Message "Edge setup.exe exited with code $($proc.ExitCode); retrying after terminating locking msedgewebview2.exe processes..."
                Stop-EdgeProcesses -IncludeLockingWebView
                Start-Process -FilePath $setupExe.FullName -ArgumentList $uninstallArgs -Wait -PassThru -NoNewWindow -ErrorAction Stop | Out-Null
            }
        }
        catch {
            Write-Log -Level 'ERROR' -Module 'EdgeRemover' -Target $setupExe.FullName -Message "Edge setup.exe failed: $($_.Exception.Message)" -ErrorRecord $_
        }
    }
    else {
        Write-Log -Level 'WARN' -Module 'EdgeRemover' -Target $installerPattern -Message "Edge setup.exe not found under '$installerPattern'; proceeding with Appx and folder cleanup."
    }

    # 4. Remove Microsoft.MicrosoftEdge.Stable* Appx & provisioned packages (skipping WebView2)
    Remove-EdgeAppxPackages -Mode 'Live'

    # 5. Delete residual folders and shortcuts (never touching WebView2)
    foreach ($folder in $residualFolders) {
        if ([string]::IsNullOrWhiteSpace($folder) -or (Test-IsWebViewComponent -Name $folder)) {
            continue
        }
        if (Test-Path -Path $folder) {
            try {
                Remove-Item -Path $folder -Recurse -Force -ErrorAction Stop
                Write-Log -Level 'INFO' -Module 'EdgeRemover' -Target $folder -Message "Deleted residual Edge folder: $folder"
            }
            catch {
                Write-Log -Level 'ERROR' -Module 'EdgeRemover' -Target $folder -Message "Failed deleting Edge folder '$folder': $($_.Exception.Message)" -ErrorRecord $_
            }
        }
    }

    foreach ($pattern in $shortcutPatterns) {
        $shortcuts = Get-ChildItem -Path $pattern -ErrorAction SilentlyContinue
        foreach ($lnk in @($shortcuts)) {
            if (-not $lnk) { continue }
            Remove-Item -Path $lnk.FullName -Force -ErrorAction SilentlyContinue
            Write-DebloatLog -Level 'INFO' -Message "Removed Edge shortcut: $($lnk.FullName)"
        }
    }
}

Export-ModuleMember -Function Test-IsWebViewComponent, Stop-EdgeProcesses, Remove-EdgeAppxPackages, Remove-MicrosoftEdge

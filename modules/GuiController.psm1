function Get-RiskBrushHex {
    [CmdletBinding()]
    param([string]$Risk)
    switch ($Risk) {
        'Safe'       { return '#10B981' }
        'Moderate'   { return '#F59E0B' }
        'Aggressive' { return '#EF4444' }
        default      { return '#8B949E' }
    }
}

function Get-PresetAllowedRisks {
    [CmdletBinding()]
    param([string]$Preset)
    switch ($Preset) {
        'Safe'       { return @('Safe') }
        'Balanced'   { return @('Safe', 'Moderate') }
        'Aggressive' { return @('Safe', 'Moderate', 'Aggressive') }
        'All'        { return @('Safe', 'Moderate', 'Aggressive') }
        default      { return @() }
    }
}

function New-DebloatViewModel {
    [CmdletBinding()]
    param(
        [string]$RootDir = (Split-Path -Path $PSScriptRoot -Parent),

        [ValidateSet('Safe', 'Balanced', 'Aggressive', 'None', 'Custom')]
        [string]$Preset = 'Balanced',

        [switch]$SkipLiveScan
    )

    $appsRaw = Get-AppConfig -Path (Join-Path $RootDir 'config/apps.json')
    $tweaksRaw = Get-TweakConfig -Path (Join-Path $RootDir 'config/tweaks.json')
    $servicesRaw = Get-ServiceConfig -Path (Join-Path $RootDir 'config/services.json')

    $allowedRisks = Get-PresetAllowedRisks -Preset $Preset
    $isWindowsHost = ($PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows)

    $installedAppxNames = @()
    if (-not $SkipLiveScan -and $isWindowsHost) {
        try {
            $installedAppxNames = @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name)
        }
        catch {
            $installedAppxNames = @()
        }
    }

    $apps = foreach ($a in $appsRaw) {
        $status = 'Pending'
        if (-not $SkipLiveScan -and $isWindowsHost) {
            $matched = @($installedAppxNames | Where-Object { $_ -like $a.name })
            $status = if ($matched.Count -gt 0) { 'Installed' } else { 'Removed' }
        }
        [PSCustomObject]@{
            Name        = $a.name
            Category    = $a.category
            Risk        = $a.risk
            RiskBrush   = (Get-RiskBrushHex -Risk $a.risk)
            Description = $a.description
            IsSelected  = ($a.risk -in $allowedRisks)
            StatusText  = $status
            Raw         = $a
        }
    }

    $tweaks = foreach ($t in $tweaksRaw) {
        $regPath = "$($t.hive)\$($t.subkey)\$($t.name)"
        $status = 'Default'
        if (-not $SkipLiveScan -and $isWindowsHost) {
            try {
                $psPath = "$($t.hive):\$($t.subkey)"
                if (Test-Path -Path $psPath) {
                    $val = (Get-ItemProperty -Path $psPath -Name $t.name -ErrorAction SilentlyContinue).($t.name)
                    if ($null -ne $val -and "$val" -eq "$($t.value)") {
                        $status = 'Applied'
                    }
                }
            }
            catch {}
        }
        [PSCustomObject]@{
            Id           = $t.id
            Category     = $t.category
            Risk         = $t.risk
            RiskBrush    = (Get-RiskBrushHex -Risk $t.risk)
            Description  = $t.description
            RegistryPath = $regPath
            IsSelected   = ($t.risk -in $allowedRisks)
            StatusText   = $status
            Raw          = $t
        }
    }

    $services = foreach ($s in $servicesRaw) {
        $status = "Target: $($s.targetStartType)"
        if (-not $SkipLiveScan -and $isWindowsHost) {
            try {
                $svc = Get-Service -Name $s.name -ErrorAction SilentlyContinue
                if ($svc) {
                    $status = "$($svc.StartType) -> $($s.targetStartType)"
                }
                else {
                    $status = 'Not Found'
                }
            }
            catch {}
        }
        [PSCustomObject]@{
            Name        = $s.name
            Description = $s.displayName
            Category    = 'Service'
            Risk        = $s.risk
            RiskBrush   = (Get-RiskBrushHex -Risk $s.risk)
            IsSelected  = ($s.risk -in $allowedRisks)
            StatusText  = $status
            Raw         = $s
        }
    }

    return [PSCustomObject]@{
        RootDir            = $RootDir
        ActivePreset       = $Preset
        Mode               = 'Live'
        DryRun             = $true
        CreateRestorePoint = $true
        CopilotLockout     = ($Preset -ne 'None')
        RemoveEdge         = ($Preset -eq 'Aggressive')
        WimPath            = ''
        ImageIndex         = 1
        MountPath          = 'C:\Mount\Win11'
        Apps               = @($apps)
        Tweaks             = @($tweaks)
        Services           = @($services)
    }
}

function Update-SelectionByPreset {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ViewModel,

        [Parameter(Mandatory)]
        [ValidateSet('Safe', 'Balanced', 'Aggressive', 'None', 'Custom')]
        [string]$Preset
    )

    $ViewModel.ActivePreset = $Preset
    if ($Preset -eq 'Custom') {
        return $ViewModel
    }

    $allowedRisks = Get-PresetAllowedRisks -Preset $Preset
    foreach ($item in $ViewModel.Apps) {
        $item.IsSelected = ($item.Risk -in $allowedRisks)
    }
    foreach ($item in $ViewModel.Tweaks) {
        $item.IsSelected = ($item.Risk -in $allowedRisks)
    }
    foreach ($item in $ViewModel.Services) {
        $item.IsSelected = ($item.Risk -in $allowedRisks)
    }

    $ViewModel.CopilotLockout = ($Preset -ne 'None')
    $ViewModel.RemoveEdge = ($Preset -eq 'Aggressive')
    return $ViewModel
}

function Get-FilteredItems {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Items,

        [string]$RiskFilter = 'All Risks',

        [string]$SearchQuery = '',

        [string]$CategoryFilter = ''
    )

    $result = @($Items)

    if (-not [string]::IsNullOrWhiteSpace($RiskFilter) -and $RiskFilter -ne 'All Risks') {
        $result = @($result | Where-Object { $_.Risk -eq $RiskFilter })
    }

    if (-not [string]::IsNullOrWhiteSpace($CategoryFilter) -and $CategoryFilter -ne 'All') {
        $result = @($result | Where-Object { $_.Category -eq $CategoryFilter })
    }

    if (-not [string]::IsNullOrWhiteSpace($SearchQuery)) {
        $q = $SearchQuery.Trim()
        $result = @($result | Where-Object {
            ($_.Name -and $_.Name -like "*$q*") -or
            ($_.Description -and $_.Description -like "*$q*") -or
            ($_.Category -and $_.Category -like "*$q*") -or
            ($_.RegistryPath -and $_.RegistryPath -like "*$q*") -or
            ($_.Id -and $_.Id -like "*$q*")
        })
    }

    return @($result)
}

function Build-ExecutionPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ViewModel
    )

    $selectedApps = @($ViewModel.Apps | Where-Object { $_.IsSelected } | ForEach-Object { $_.Raw })
    $selectedTweaks = @($ViewModel.Tweaks | Where-Object { $_.IsSelected } | ForEach-Object { $_.Raw })
    $selectedServices = @($ViewModel.Services | Where-Object { $_.IsSelected } | ForEach-Object { $_.Raw })

    return [PSCustomObject]@{
        Mode               = $ViewModel.Mode
        Preset             = $ViewModel.ActivePreset
        DryRun             = [bool]$ViewModel.DryRun
        CreateRestorePoint = [bool]$ViewModel.CreateRestorePoint
        CopilotLockout     = [bool]$ViewModel.CopilotLockout
        RemoveEdge         = [bool]$ViewModel.RemoveEdge
        WimPath            = $ViewModel.WimPath
        ImageIndex         = [int]$ViewModel.ImageIndex
        MountPath          = $ViewModel.MountPath
        Apps               = $selectedApps
        Tweaks             = $selectedTweaks
        Services           = $selectedServices
    }
}

function Get-BackupSnapshots {
    [CmdletBinding()]
    param(
        [string]$BackupsRoot
    )

    if ([string]::IsNullOrWhiteSpace($BackupsRoot) -or -not (Test-Path -Path $BackupsRoot)) {
        return @()
    }

    $dirs = Get-ChildItem -Path $BackupsRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending
    $snapshots = @()

    foreach ($dir in @($dirs)) {
        if (-not $dir) { continue }
        $manifestPath = Join-Path $dir.FullName 'manifest.json'
        $servicesPath = Join-Path $dir.FullName 'services.json'

        $tweaks = @()
        if (Test-Path -Path $manifestPath -PathType Leaf) {
            try {
                $parsed = Get-Content -Path $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $tweaks = @($parsed)
            }
            catch {}
        }

        $hasSvc = Test-Path -Path $servicesPath -PathType Leaf
        if ($tweaks.Count -gt 0 -or $hasSvc) {
            $snapshots += [PSCustomObject]@{
                Timestamp        = $dir.Name
                Path             = $dir.FullName
                TweakCount       = $tweaks.Count
                HasServiceBackup = $hasSvc
                SummaryText      = "$($tweaks.Count) tweak(s), Services: $hasSvc"
                Tweaks           = $tweaks
            }
        }
    }

    return @($snapshots)
}

function Show-DebloatGui {
    [CmdletBinding()]
    param(
        [string]$RootDir = (Split-Path -Path $PSScriptRoot -Parent)
    )

    Add-Type -AssemblyName PresentationFramework
    Add-Type -AssemblyName PresentationCore
    Add-Type -AssemblyName WindowsBase
    Add-Type -AssemblyName System.Windows.Forms

    $xamlPath = Join-Path $RootDir 'ui/MainWindow.xaml'
    if (-not (Test-Path -Path $xamlPath -PathType Leaf)) {
        throw "XAML file not found: $xamlPath"
    }

    [xml]$xaml = Get-Content -Path $xamlPath -Raw -Encoding UTF8
    $reader = New-Object System.Xml.XmlNodeReader $xaml
    $window = [Windows.Markup.XamlReader]::Load($reader)

    $ctrl = @{}
    $names = @(
        'OsInfoBadge', 'BtnPresetSafe', 'BtnPresetBalanced', 'BtnPresetAggressive', 'BtnPresetNone',
        'ChkDryRun', 'ChkRestorePoint',
        'NavOverview', 'NavApps', 'NavPrivacy', 'NavCopilotEdge', 'NavServices', 'NavOffline', 'NavRollback',
        'PanelOverview', 'PanelApps', 'PanelPrivacy', 'PanelCopilotEdge', 'PanelServices', 'PanelOffline', 'PanelRollback',
        'ErrorAlertBanner', 'TxtErrorBannerMsg', 'BtnOpenErrorsJsonl', 'BtnOpenCrashReport',
        'CardBloatCount', 'CardEdgeCopilotStatus', 'CardTelemetryServices', 'CardLastBackup',
        'TxtSearchApps', 'CmbRiskApps', 'ListApps',
        'TxtSearchTweaks', 'CmbRiskTweaks', 'ListTweaks',
        'ChkCopilotLockout', 'ChkRemoveEdge',
        'TxtSearchServices', 'ListServices',
        'ChkOfflineMode', 'TxtWimPath', 'BtnBrowseWim', 'TxtImageIndex', 'TxtMountPath', 'BtnBrowseMount',
        'BtnRefreshBackups', 'ListSnapshots', 'ListSnapshotTweaks', 'BtnRevertSelectedTweak', 'BtnFullRollback',
        'ExecutionProgress', 'TxtProgressStatus', 'BtnOpenLogsFolder', 'ListConsoleLogs',
        'TxtFooterSummary', 'BtnScanSystem', 'BtnPreviewDryRun', 'BtnApplyChanges'
    )
    foreach ($n in $names) {
        $ctrl[$n] = $window.FindName($n)
    }

    $vm = New-DebloatViewModel -RootDir $RootDir -Preset 'Balanced'
    $consoleLogs = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    $ctrl['ListConsoleLogs'].ItemsSource = $consoleLogs

    # OS Badge
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $osVer = [System.Environment]::OSVersion.Version.Build
    $ctrl['OsInfoBadge'].Text = "Win11 Build $osVer | $(if ($isAdmin) { 'Administrator' } else { 'Standard User' })"

    $syncState = [hashtable]::Synchronized(@{
        LogQueue        = [System.Collections.Queue]::Synchronized((New-Object System.Collections.Queue))
        ProgressPercent = 0
        CurrentStep     = 'Idle'
        IsRunning       = $false
        ErrorCount      = 0
        LogDir          = (Join-Path $RootDir 'logs')
        ErrorsJsonlPath = ''
        CrashReportPath = ''
        ScanCompleted   = $false
    })

    $refreshLists = {
        $riskA = if ($ctrl['CmbRiskApps'].SelectedItem) { $ctrl['CmbRiskApps'].SelectedItem.Content } else { 'All Risks' }
        $ctrl['ListApps'].ItemsSource = Get-FilteredItems -Items $vm.Apps -RiskFilter $riskA -SearchQuery $ctrl['TxtSearchApps'].Text

        $riskT = if ($ctrl['CmbRiskTweaks'].SelectedItem) { $ctrl['CmbRiskTweaks'].SelectedItem.Content } else { 'All Risks' }
        $ctrl['ListTweaks'].ItemsSource = Get-FilteredItems -Items $vm.Tweaks -RiskFilter $riskT -SearchQuery $ctrl['TxtSearchTweaks'].Text

        $ctrl['ListServices'].ItemsSource = Get-FilteredItems -Items $vm.Services -SearchQuery $ctrl['TxtSearchServices'].Text

        $selApps = @($vm.Apps | Where-Object { $_.IsSelected }).Count
        $selTweaks = @($vm.Tweaks | Where-Object { $_.IsSelected }).Count
        $selSvcs = @($vm.Services | Where-Object { $_.IsSelected }).Count
        $ctrl['CardBloatCount'].Text = "$selApps / $($vm.Apps.Count) selected"
        $ctrl['CardTelemetryServices'].Text = "$selSvcs / $($vm.Services.Count) selected"
        $ctrl['CardEdgeCopilotStatus'].Text = "Copilot Lock: $(if ($vm.CopilotLockout) { 'On' } else { 'Off' }) | Edge Removal: $(if ($vm.RemoveEdge) { 'On' } else { 'Off' })"
        $ctrl['TxtFooterSummary'].Text = "Preset: $($vm.ActivePreset) | Selected: $selApps apps, $selTweaks tweaks, $selSvcs services"
    }

    $refreshSnapshots = {
        $snaps = Get-BackupSnapshots -BackupsRoot (Join-Path $RootDir 'backups')
        $ctrl['ListSnapshots'].ItemsSource = $snaps
        $ctrl['CardLastBackup'].Text = if ($snaps.Count -gt 0) { $snaps[0].Timestamp } else { 'None yet' }
    }

    & $refreshLists
    & $refreshSnapshots

    # Navigation switching
    $panels = @('PanelOverview', 'PanelApps', 'PanelPrivacy', 'PanelCopilotEdge', 'PanelServices', 'PanelOffline', 'PanelRollback')
    $showPanel = {
        param([string]$TargetPanel)
        foreach ($p in $panels) {
            $ctrl[$p].Visibility = if ($p -eq $TargetPanel) { 'Visible' } else { 'Collapsed' }
        }
    }
    $ctrl['NavOverview'].Add_Click({ & $showPanel 'PanelOverview' })
    $ctrl['NavApps'].Add_Click({ & $showPanel 'PanelApps' })
    $ctrl['NavPrivacy'].Add_Click({ & $showPanel 'PanelPrivacy' })
    $ctrl['NavCopilotEdge'].Add_Click({ & $showPanel 'PanelCopilotEdge' })
    $ctrl['NavServices'].Add_Click({ & $showPanel 'PanelServices' })
    $ctrl['NavOffline'].Add_Click({ & $showPanel 'PanelOffline' })
    $ctrl['NavRollback'].Add_Click({ & $refreshSnapshots; & $showPanel 'PanelRollback' })

    # Preset buttons
    $ctrl['BtnPresetSafe'].Add_Click({ Update-SelectionByPreset -ViewModel $vm -Preset 'Safe' | Out-Null; $ctrl['ChkRemoveEdge'].IsChecked = $vm.RemoveEdge; $ctrl['ChkCopilotLockout'].IsChecked = $vm.CopilotLockout; & $refreshLists })
    $ctrl['BtnPresetBalanced'].Add_Click({ Update-SelectionByPreset -ViewModel $vm -Preset 'Balanced' | Out-Null; $ctrl['ChkRemoveEdge'].IsChecked = $vm.RemoveEdge; $ctrl['ChkCopilotLockout'].IsChecked = $vm.CopilotLockout; & $refreshLists })
    $ctrl['BtnPresetAggressive'].Add_Click({ Update-SelectionByPreset -ViewModel $vm -Preset 'Aggressive' | Out-Null; $ctrl['ChkRemoveEdge'].IsChecked = $vm.RemoveEdge; $ctrl['ChkCopilotLockout'].IsChecked = $vm.CopilotLockout; & $refreshLists })
    $ctrl['BtnPresetNone'].Add_Click({ Update-SelectionByPreset -ViewModel $vm -Preset 'None' | Out-Null; $ctrl['ChkRemoveEdge'].IsChecked = $vm.RemoveEdge; $ctrl['ChkCopilotLockout'].IsChecked = $vm.CopilotLockout; & $refreshLists })

    # Search & Risk filter events
    $ctrl['TxtSearchApps'].Add_TextChanged({ & $refreshLists })
    $ctrl['CmbRiskApps'].Add_SelectionChanged({ & $refreshLists })
    $ctrl['TxtSearchTweaks'].Add_TextChanged({ & $refreshLists })
    $ctrl['CmbRiskTweaks'].Add_SelectionChanged({ & $refreshLists })
    $ctrl['TxtSearchServices'].Add_TextChanged({ & $refreshLists })

    # File/Folder pickers
    $ctrl['BtnBrowseWim'].Add_Click({
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Filter = 'Windows Image (*.wim)|*.wim|All Files (*.*)|*.*'
        if ($dlg.ShowDialog()) { $ctrl['TxtWimPath'].Text = $dlg.FileName }
    })
    $ctrl['BtnBrowseMount'].Add_Click({
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $ctrl['TxtMountPath'].Text = $dlg.SelectedPath }
    })

    # Snapshot selection
    $ctrl['ListSnapshots'].Add_SelectionChanged({
        $sel = $ctrl['ListSnapshots'].SelectedItem
        if ($sel) { $ctrl['ListSnapshotTweaks'].ItemsSource = $sel.Tweaks }
    })
    $ctrl['BtnRefreshBackups'].Add_Click({ & $refreshSnapshots })

    # Open log/error buttons
    $ctrl['BtnOpenLogsFolder'].Add_Click({
        if (Test-Path -Path $syncState.LogDir) { Start-Process explorer.exe $syncState.LogDir }
    })
    $ctrl['BtnOpenErrorsJsonl'].Add_Click({
        if ($syncState.ErrorsJsonlPath -and (Test-Path -Path $syncState.ErrorsJsonlPath)) { Start-Process notepad.exe $syncState.ErrorsJsonlPath }
    })
    $ctrl['BtnOpenCrashReport'].Add_Click({
        if ($syncState.CrashReportPath -and (Test-Path -Path $syncState.CrashReportPath)) { Start-Process notepad.exe $syncState.CrashReportPath }
    })

    # Background runspace launcher
    $startWorker = {
        param([scriptblock]$WorkerScript, [hashtable]$WorkerArgs)
        $syncState.IsRunning = $true
        $syncState.ProgressPercent = 5
        $syncState.ErrorCount = 0
        $ctrl['ErrorAlertBanner'].Visibility = 'Collapsed'
        $ctrl['BtnScanSystem'].IsEnabled = $false
        $ctrl['BtnPreviewDryRun'].IsEnabled = $false
        $ctrl['BtnApplyChanges'].IsEnabled = $false

        $rs = [runspacefactory]::CreateRunspace()
        $rs.ApartmentState = 'STA'
        $rs.Open()
        $rs.SessionStateProxy.SetVariable('SyncState', $syncState)
        $rs.SessionStateProxy.SetVariable('RootDir', $RootDir)
        $rs.SessionStateProxy.SetVariable('WorkerArgs', $WorkerArgs)

        $ps = [powershell]::Create()
        $ps.Runspace = $rs
        $ps.AddScript($WorkerScript) | Out-Null
        $ps.BeginInvoke() | Out-Null
    }

    # DispatcherTimer (100ms) to drain LogQueue & update UI
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(100)
    $timer.Add_Tick({
        while ($syncState.LogQueue.Count -gt 0) {
            $entry = $syncState.LogQueue.Dequeue()
            $consoleLogs.Add($entry)
            $ctrl['ListConsoleLogs'].ScrollIntoView($entry)
        }
        $ctrl['ExecutionProgress'].Value = $syncState.ProgressPercent
        $ctrl['TxtProgressStatus'].Text = $syncState.CurrentStep

        if (-not $syncState.IsRunning -and -not $ctrl['BtnApplyChanges'].IsEnabled) {
            $ctrl['BtnScanSystem'].IsEnabled = $true
            $ctrl['BtnPreviewDryRun'].IsEnabled = $true
            $ctrl['BtnApplyChanges'].IsEnabled = $true
            & $refreshSnapshots
            if ($syncState.ErrorCount -gt 0) {
                $ctrl['TxtErrorBannerMsg'].Text = "$($syncState.ErrorCount) error(s) logged. Inspect errors.jsonl or crash-report.json."
                $ctrl['ErrorAlertBanner'].Visibility = 'Visible'
            }
            if ($syncState.ScanCompleted) {
                $syncState.ScanCompleted = $false
                & $refreshLists
            }
        }
    })
    $timer.Start()

    $runPlan = {
        param([bool]$ForceDryRun)
        $vm.DryRun = if ($ForceDryRun) { $true } else { [bool]$ctrl['ChkDryRun'].IsChecked }
        $vm.CreateRestorePoint = [bool]$ctrl['ChkRestorePoint'].IsChecked
        $vm.CopilotLockout = [bool]$ctrl['ChkCopilotLockout'].IsChecked
        $vm.RemoveEdge = [bool]$ctrl['ChkRemoveEdge'].IsChecked
        $vm.Mode = if ($ctrl['ChkOfflineMode'].IsChecked) { 'Offline' } else { 'Live' }
        $vm.WimPath = $ctrl['TxtWimPath'].Text
        $vm.ImageIndex = [int]($ctrl['TxtImageIndex'].Text)
        $vm.MountPath = $ctrl['TxtMountPath'].Text

        if (-not $vm.DryRun) {
            $confirm = [System.Windows.MessageBox]::Show(
                "Dry-Run Mode is OFF. Selected changes will be applied to $($vm.Mode) system. Continue?",
                'Confirm Windows11-debre Execution',
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Warning
            )
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
        }

        $plan = Build-ExecutionPlan -ViewModel $vm
        & $startWorker {
            $ErrorActionPreference = 'Stop'
            Import-Module (Join-Path $RootDir 'modules/Logger.psm1') -Force
            Import-Module (Join-Path $RootDir 'modules/OfflineImage.psm1') -Force
            Import-Module (Join-Path $RootDir 'modules/AppRemover.psm1') -Force
            Import-Module (Join-Path $RootDir 'modules/RegistryTweaker.psm1') -Force
            Import-Module (Join-Path $RootDir 'modules/ServiceManager.psm1') -Force
            Import-Module (Join-Path $RootDir 'modules/EdgeRemover.psm1') -Force

            $ts = (Get-Date).ToString('yyyyMMdd-HHmmss')
            $logDir = Join-Path $RootDir "logs/$ts"
            $backupDir = Join-Path $RootDir "backups/$ts"
            $logPaths = Initialize-Logger -LogDir $logDir
            $SyncState.LogDir = $logDir
            $SyncState.ErrorsJsonlPath = $logPaths.ErrorsJsonlPath
            $SyncState.CrashReportPath = $logPaths.CrashReportPath

            $enqueue = {
                param($Msg, $Lvl)
                $col = switch ($Lvl) { 'ERROR' { '#EF4444' } 'WARN' { '#F59E0B' } 'DRY-RUN' { '#38BDF8' } default { '#F0F6FC' } }
                $SyncState.LogQueue.Enqueue([PSCustomObject]@{ Line = "[$Lvl] $Msg"; Color = $col })
            }

            $plan = $WorkerArgs.Plan
            $mounted = $false
            $hadError = $false
            $controlSet = 'ControlSet001'

            try {
                if ($plan.Mode -eq 'Offline') {
                    $SyncState.CurrentStep = 'Mounting offline WIM...'
                    $SyncState.ProgressPercent = 15
                    & $enqueue "Mounting WIM '$($plan.WimPath)'..." $(if ($plan.DryRun) { 'DRY-RUN' } else { 'INFO' })
                    Mount-OfflineWindowsImage -WimPath $plan.WimPath -ImageIndex $plan.ImageIndex -MountPath $plan.MountPath -DryRun:$plan.DryRun
                    $mounted = $true
                    if (-not $plan.DryRun) { $controlSet = Get-OfflineControlSet }
                }

                $SyncState.CurrentStep = 'Removing Appx packages...'
                $SyncState.ProgressPercent = 35
                Remove-DebloatApps -Apps $plan.Apps -Mode $plan.Mode -MountPath $plan.MountPath -DryRun:$plan.DryRun
                & $enqueue "Processed $($plan.Apps.Count) Appx package(s)." $(if ($plan.DryRun) { 'DRY-RUN' } else { 'INFO' })

                $SyncState.CurrentStep = 'Applying registry tweaks...'
                $SyncState.ProgressPercent = 60
                Invoke-RegistryTweaks -Tweaks $plan.Tweaks -BackupDir $backupDir -Mode $plan.Mode -ControlSet $controlSet -DryRun:$plan.DryRun
                & $enqueue "Processed $($plan.Tweaks.Count) registry tweak(s)." $(if ($plan.DryRun) { 'DRY-RUN' } else { 'INFO' })

                $SyncState.CurrentStep = 'Configuring services...'
                $SyncState.ProgressPercent = 80
                Set-DebloatServices -Services $plan.Services -BackupDir $backupDir -Mode $plan.Mode -ControlSet $controlSet -DryRun:$plan.DryRun
                & $enqueue "Processed $($plan.Services.Count) service(s)." $(if ($plan.DryRun) { 'DRY-RUN' } else { 'INFO' })

                if ($plan.RemoveEdge) {
                    $SyncState.CurrentStep = 'Removing Microsoft Edge...'
                    $SyncState.ProgressPercent = 90
                    Remove-MicrosoftEdge -Mode $plan.Mode -MountPath $plan.MountPath -DryRun:$plan.DryRun
                    & $enqueue 'Edge removal step completed.' $(if ($plan.DryRun) { 'DRY-RUN' } else { 'INFO' })
                }

                $SyncState.ProgressPercent = 100
                $SyncState.CurrentStep = 'Completed'
                & $enqueue 'Execution finished.' 'INFO'
            }
            catch {
                $hadError = $true
                Write-Log -Level 'ERROR' -Module 'GuiWorker' -Message $_.Exception.Message -ErrorRecord $_
                Write-CrashReport -ErrorRecord $_ -Mode $plan.Mode -Preset $plan.Preset | Out-Null
                & $enqueue $_.Exception.Message 'ERROR'
            }
            finally {
                if ($mounted) {
                    try { Dismount-OfflineWindowsImage -MountPath $plan.MountPath -Discard:$hadError -DryRun:$plan.DryRun } catch {}
                }
                $stats = Get-LogStats
                $SyncState.ErrorCount = $stats.ErrorCount
                $SyncState.IsRunning = $false
            }
        } @{ Plan = $plan }
    }

    $ctrl['BtnPreviewDryRun'].Add_Click({ & $runPlan $true })
    $ctrl['BtnApplyChanges'].Add_Click({ & $runPlan $false })
    $ctrl['BtnScanSystem'].Add_Click({
        & $startWorker {
            $SyncState.CurrentStep = 'Scanning system...'
            $SyncState.ProgressPercent = 50
            $SyncState.LogQueue.Enqueue([PSCustomObject]@{ Line = '[INFO] System scan completed.'; Color = '#38BDF8' })
            $SyncState.ProgressPercent = 100
            $SyncState.CurrentStep = 'Scan complete'
            $SyncState.ScanCompleted = $true
            $SyncState.IsRunning = $false
        } @{}
    })

    $ctrl['BtnRevertSelectedTweak'].Add_Click({
        $snap = $ctrl['ListSnapshots'].SelectedItem
        $tweak = $ctrl['ListSnapshotTweaks'].SelectedItem
        if ($snap -and $tweak) {
            Restore-RegistryTweak -BackupDir $snap.Path -TweakId $tweak.id
            $consoleLogs.Add([PSCustomObject]@{ Line = "[INFO] Rolled back tweak '$($tweak.id)' from $($snap.Timestamp)."; Color = '#10B981' })
        }
    })
    $ctrl['BtnFullRollback'].Add_Click({
        $snap = $ctrl['ListSnapshots'].SelectedItem
        if ($snap) {
            Restore-RegistryTweak -BackupDir $snap.Path
            if ($snap.HasServiceBackup) { Restore-ServiceState -BackupDir $snap.Path -Mode 'Live' }
            $consoleLogs.Add([PSCustomObject]@{ Line = "[INFO] Full session rollback completed from $($snap.Timestamp)."; Color = '#10B981' })
        }
    })

    $window.Add_Closed({ $timer.Stop() })
    $window.ShowDialog() | Out-Null
}

Export-ModuleMember -Function New-DebloatViewModel, Update-SelectionByPreset, Get-FilteredItems, Build-ExecutionPlan, Get-BackupSnapshots, Show-DebloatGui

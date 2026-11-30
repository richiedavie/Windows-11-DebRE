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
    $tasksPath = Join-Path $RootDir 'config/tasks.json'
    $tasksRaw = if (Test-Path -Path $tasksPath -PathType Leaf) { Get-TaskConfig -Path $tasksPath } else { @() }
    $essentialsPath = Join-Path $RootDir 'config/essentials.json'
    $essentialsRaw = if (Test-Path -Path $essentialsPath -PathType Leaf) { Get-EssentialConfig -Path $essentialsPath } else { @() }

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

    $tasks = foreach ($tk in $tasksRaw) {
        $fullTask = "$($tk.taskPath)$($tk.taskName)"
        $status = 'Pending'
        if (-not $SkipLiveScan -and $isWindowsHost) {
            try {
                $tObj = Get-ScheduledTask -TaskPath $tk.taskPath -TaskName $tk.taskName -ErrorAction SilentlyContinue
                $status = if ($tObj) { $tObj.State.ToString() } else { 'Not Found' }
            }
            catch {}
        }
        [PSCustomObject]@{
            Name        = $fullTask
            TaskPath    = $tk.taskPath
            TaskName    = $tk.taskName
            Description = $tk.description
            Category    = $tk.category
            Risk        = $tk.risk
            RiskBrush   = (Get-RiskBrushHex -Risk $tk.risk)
            IsSelected  = ($tk.risk -in $allowedRisks)
            StatusText  = $status
            Raw         = $tk
        }
    }

    $essentials = foreach ($e in $essentialsRaw) {
        [PSCustomObject]@{
            Id          = $e.id
            Name        = $e.name
            Category    = $e.category
            Description = $e.description
            IsSelected  = $false
            Raw         = $e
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
        RemoveOneDrive     = ($Preset -eq 'Aggressive')
        DisableWindowsUpdate = $false
        KeepStoreWorking     = $true
        WimPath            = ''
        ImageIndex         = 1
        MountPath          = 'C:\Mount\Win11'
        Apps               = @($apps)
        Tweaks             = @($tweaks)
        Services           = @($services)
        Tasks              = @($tasks)
        Essentials         = @($essentials)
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
    foreach ($item in $ViewModel.Tasks) {
        $item.IsSelected = ($item.Risk -in $allowedRisks)
    }

    $ViewModel.CopilotLockout = ($Preset -ne 'None')
    $ViewModel.RemoveEdge = ($Preset -eq 'Aggressive')
    $ViewModel.RemoveOneDrive = ($Preset -eq 'Aggressive')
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
    $selectedTasks = @($ViewModel.Tasks | Where-Object { $_.IsSelected } | ForEach-Object { $_.Raw })

    return [PSCustomObject]@{
        Mode               = $ViewModel.Mode
        Preset             = $ViewModel.ActivePreset
        DryRun             = [bool]$ViewModel.DryRun
        CreateRestorePoint = [bool]$ViewModel.CreateRestorePoint
        CopilotLockout     = [bool]$ViewModel.CopilotLockout
        RemoveEdge         = [bool]$ViewModel.RemoveEdge
        RemoveOneDrive     = [bool]$ViewModel.RemoveOneDrive
        DisableWindowsUpdate = [bool]$ViewModel.DisableWindowsUpdate
        KeepStoreWorking     = [bool]$ViewModel.KeepStoreWorking
        WimPath            = $ViewModel.WimPath
        ImageIndex         = [int]$ViewModel.ImageIndex
        MountPath          = $ViewModel.MountPath
        Apps               = $selectedApps
        Tweaks             = $selectedTweaks
        Services           = $selectedServices
        Tasks              = $selectedTasks
    }
}

function Export-DebloatProfile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ViewModel,

        [Parameter(Mandatory)]
        [string]$Path
    )

    $dir = Split-Path -Path $Path -Parent
    if ($dir -and -not (Test-Path -Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    $profile = [ordered]@{
        schemaVersion      = 1
        preset             = $ViewModel.ActivePreset
        mode               = $ViewModel.Mode
        createRestorePoint = [bool]$ViewModel.CreateRestorePoint
        copilotLockout     = [bool]$ViewModel.CopilotLockout
        removeEdge         = [bool]$ViewModel.RemoveEdge
        removeOneDrive     = [bool]$ViewModel.RemoveOneDrive
        selectedApps       = @($ViewModel.Apps | Where-Object { $_.IsSelected } | ForEach-Object { $_.Name })
        selectedTweaks     = @($ViewModel.Tweaks | Where-Object { $_.IsSelected } | ForEach-Object { $_.Id })
        selectedServices   = @($ViewModel.Services | Where-Object { $_.IsSelected } | ForEach-Object { $_.Name })
        selectedTasks      = @($ViewModel.Tasks | Where-Object { $_.IsSelected } | ForEach-Object { $_.Name })
    }

    $profile | ConvertTo-Json -Depth 4 | Set-Content -Path $Path -Encoding UTF8
    return $Path
}

function Import-DebloatProfile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ViewModel,

        [Parameter(Mandatory)]
        [string]$Path
    )

    if (-not (Test-Path -Path $Path -PathType Leaf)) {
        throw "Profile file not found: $Path"
    }

    $profile = Get-Content -Path $Path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    $ViewModel.ActivePreset = 'Custom'
    $ViewModel.CreateRestorePoint = [bool]$profile.createRestorePoint
    $ViewModel.CopilotLockout = [bool]$profile.copilotLockout
    $ViewModel.RemoveEdge = [bool]$profile.removeEdge
    $ViewModel.RemoveOneDrive = [bool]$profile.removeOneDrive
    if ($profile.mode -in @('Live', 'Offline')) {
        $ViewModel.Mode = $profile.mode
    }

    $appsSet = @($profile.selectedApps)
    $tweaksSet = @($profile.selectedTweaks)
    $svcsSet = @($profile.selectedServices)
    $tasksSet = @($profile.selectedTasks)

    foreach ($a in $ViewModel.Apps) { $a.IsSelected = ($a.Name -in $appsSet) }
    foreach ($t in $ViewModel.Tweaks) { $t.IsSelected = ($t.Id -in $tweaksSet) }
    foreach ($s in $ViewModel.Services) { $s.IsSelected = ($s.Name -in $svcsSet) }
    foreach ($tk in $ViewModel.Tasks) { $tk.IsSelected = ($tk.Name -in $tasksSet) }

    return $ViewModel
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
        $hasTasks = Test-Path -Path (Join-Path $dir.FullName 'tasks.json') -PathType Leaf
        if ($tweaks.Count -gt 0 -or $hasSvc -or $hasTasks) {
            $snapshots += [PSCustomObject]@{
                Timestamp        = $dir.Name
                Path             = $dir.FullName
                TweakCount       = $tweaks.Count
                HasServiceBackup = $hasSvc
                HasTaskBackup    = $hasTasks
                SummaryText      = "$($tweaks.Count) tweak(s), Services: $hasSvc, Tasks: $hasTasks"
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

    $primaryBtnStyle = $window.FindResource('PrimaryButton')
    $darkBtnStyle = $window.FindResource('DarkButton')
    $navBtnStyle = $window.FindResource('NavButton')
    $activeNavBtnStyle = $window.FindResource('ActiveNavButton')

    $ctrl = @{}
    $names = @(
        'OsInfoBadge', 'BtnPresetSafe', 'BtnPresetBalanced', 'BtnPresetAggressive', 'BtnPresetNone',
        'ChkDryRun', 'ChkRestorePoint',
        'NavOverview', 'NavApps', 'NavPrivacy', 'NavCopilotEdge', 'NavServices', 'NavTasks', 'NavEssentials', 'NavOffline', 'NavRollback',
        'PanelOverview', 'PanelApps', 'PanelPrivacy', 'PanelCopilotEdge', 'PanelServices', 'PanelTasks', 'PanelEssentials', 'PanelOffline', 'PanelRollback',
        'ErrorAlertBanner', 'TxtErrorBannerMsg', 'BtnOpenErrorsJsonl', 'BtnOpenCrashReport',
        'CardBloatCount', 'CardEdgeCopilotStatus', 'CardTelemetryServices', 'CardLastBackup',
        'TxtSearchApps', 'CmbRiskApps', 'ListApps',
        'TxtSearchTweaks', 'CmbRiskTweaks', 'ListTweaks',
        'ChkCopilotLockout', 'ChkRemoveEdge', 'ChkRemoveOneDrive', 'ChkDisableWindowsUpdate', 'ChkKeepStoreWorking', 'BtnReenableWindowsUpdate',
        'TxtSearchServices', 'ListServices',
        'TxtSearchTasks', 'CmbRiskTasks', 'ListTasks',
        'ListEssentials', 'BtnInstallEssentials',
        'ChkOfflineMode', 'TxtWimPath', 'BtnBrowseWim', 'TxtImageIndex', 'TxtMountPath', 'BtnBrowseMount',
        'BtnRefreshBackups', 'ListSnapshots', 'ListSnapshotTweaks', 'BtnRevertSelectedTweak', 'BtnFullRollback',
        'ExecutionProgress', 'TxtProgressStatus', 'BtnOpenLogsFolder', 'ListConsoleLogs',
        'TxtFooterSummary', 'BtnImportProfile', 'BtnExportProfile', 'BtnScanSystem', 'BtnPreviewDryRun', 'BtnApplyChanges'
    )
    foreach ($n in $names) {
        $ctrl[$n] = $window.FindName($n)
    }

    $baseLogsRoot = Join-Path $RootDir 'logs'
    if (-not (Test-Path -Path $baseLogsRoot)) {
        New-Item -ItemType Directory -Path $baseLogsRoot -Force | Out-Null
    }

    $vm = New-DebloatViewModel -RootDir $RootDir -Preset 'Balanced'
    $consoleLogs = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    $ctrl['ListConsoleLogs'].ItemsSource = $consoleLogs

    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $osVer = [System.Environment]::OSVersion.Version.Build
    $winTag = if ($osVer -ge 26200) { "Win11 25H2 (Build $osVer)" } else { "Win11 Build $osVer" }
    $ctrl['OsInfoBadge'].Text = "$winTag | $(if ($isAdmin) { 'Administrator' } else { 'Standard User (Run as Admin!)' })"

    $syncState = [hashtable]::Synchronized(@{
        LogQueue        = [System.Collections.Queue]::Synchronized((New-Object System.Collections.Queue))
        ProgressPercent = 0
        CurrentStep     = 'Idle'
        IsRunning       = $false
        ErrorCount      = 0
        LogDir          = $baseLogsRoot
        ErrorsJsonlPath = ''
        CrashReportPath = ''
        ScanResults     = $null
    })

    $updatePresetButtons = {
        $map = @{
            'Safe'       = 'BtnPresetSafe'
            'Balanced'   = 'BtnPresetBalanced'
            'Aggressive' = 'BtnPresetAggressive'
            'None'       = 'BtnPresetNone'
        }
        foreach ($kv in $map.GetEnumerator()) {
            $ctrl[$kv.Value].Style = if ($vm.ActivePreset -eq $kv.Key) { $primaryBtnStyle } else { $darkBtnStyle }
        }
    }

    $setItemsSource = {
        param($Control, $Items)
        $list = New-Object System.Collections.ArrayList
        foreach ($item in @($Items)) {
            if ($null -ne $item) { [void]$list.Add($item) }
        }
        $Control.ItemsSource = $null
        $Control.ItemsSource = $list
    }

    $refreshLists = {
        $riskA = if ($ctrl['CmbRiskApps'].SelectedItem) { $ctrl['CmbRiskApps'].SelectedItem.Content } else { 'All Risks' }
        & $setItemsSource $ctrl['ListApps'] (Get-FilteredItems -Items $vm.Apps -RiskFilter $riskA -SearchQuery $ctrl['TxtSearchApps'].Text)

        $riskT = if ($ctrl['CmbRiskTweaks'].SelectedItem) { $ctrl['CmbRiskTweaks'].SelectedItem.Content } else { 'All Risks' }
        & $setItemsSource $ctrl['ListTweaks'] (Get-FilteredItems -Items $vm.Tweaks -RiskFilter $riskT -SearchQuery $ctrl['TxtSearchTweaks'].Text)

        & $setItemsSource $ctrl['ListServices'] (Get-FilteredItems -Items $vm.Services -SearchQuery $ctrl['TxtSearchServices'].Text)

        $riskTk = if ($ctrl['CmbRiskTasks'].SelectedItem) { $ctrl['CmbRiskTasks'].SelectedItem.Content } else { 'All Risks' }
        & $setItemsSource $ctrl['ListTasks'] (Get-FilteredItems -Items $vm.Tasks -RiskFilter $riskTk -SearchQuery $ctrl['TxtSearchTasks'].Text)

        & $setItemsSource $ctrl['ListEssentials'] $vm.Essentials

        $selApps = @($vm.Apps | Where-Object { $_.IsSelected }).Count
        $selTweaks = @($vm.Tweaks | Where-Object { $_.IsSelected }).Count
        $selSvcs = @($vm.Services | Where-Object { $_.IsSelected }).Count
        $selTasks = @($vm.Tasks | Where-Object { $_.IsSelected }).Count
        $edgeSelected = [bool]$ctrl['ChkRemoveEdge'].IsChecked
        $odSelected = [bool]$ctrl['ChkRemoveOneDrive'].IsChecked
        $copilotSelected = [bool]$ctrl['ChkCopilotLockout'].IsChecked

        $ctrl['CardBloatCount'].Text = "$selApps / $($vm.Apps.Count) selected"
        $ctrl['CardTelemetryServices'].Text = "$selSvcs svcs / $selTasks tasks"
        $ctrl['CardEdgeCopilotStatus'].Text = "Copilot: $(if ($copilotSelected) { 'Remove' } else { 'Keep' }) | Edge: $(if ($edgeSelected) { 'Remove' } else { 'Keep' }) | OneDrive: $(if ($odSelected) { 'Remove' } else { 'Keep' })"
        $modeLabel = if ($ctrl['ChkDryRun'].IsChecked) { 'DRY-RUN' } else { 'LIVE' }
        $ctrl['TxtFooterSummary'].Text = "[$modeLabel] Preset: $($vm.ActivePreset) | $selApps apps, $selTweaks tweaks, $selSvcs svcs, $selTasks tasks, Edge=$edgeSelected, OneDrive=$odSelected"
    }

    $refreshSnapshots = {
        $snaps = @(Get-BackupSnapshots -BackupsRoot (Join-Path $RootDir 'backups'))
        & $setItemsSource $ctrl['ListSnapshots'] $snaps
        $ctrl['CardLastBackup'].Text = if ($snaps.Count -gt 0) { $snaps[0].Timestamp } else { 'None yet' }
    }

    & $updatePresetButtons
    & $refreshLists
    & $refreshSnapshots

    $consoleLogs.Add([PSCustomObject]@{
        Line  = "[INFO] GUI initialized (Win11 Build $osVer). Dry-Run Mode is ON by default - uncheck 'Dry-Run Mode' at top-right (or confirm when clicking Apply) to execute real system changes."
        Color = '#38BDF8'
    })

    # Navigation switching with active highlight
    $navMap = @{
        'PanelOverview'    = 'NavOverview'
        'PanelApps'        = 'NavApps'
        'PanelPrivacy'     = 'NavPrivacy'
        'PanelCopilotEdge' = 'NavCopilotEdge'
        'PanelServices'    = 'NavServices'
        'PanelTasks'       = 'NavTasks'
        'PanelEssentials'  = 'NavEssentials'
        'PanelOffline'     = 'NavOffline'
        'PanelRollback'    = 'NavRollback'
    }
    $showPanel = {
        param([string]$TargetPanel)
        foreach ($kv in $navMap.GetEnumerator()) {
            $isActive = ($kv.Key -eq $TargetPanel)
            $ctrl[$kv.Key].Visibility = if ($isActive) { 'Visible' } else { 'Collapsed' }
            $ctrl[$kv.Value].Style = if ($isActive) { $activeNavBtnStyle } else { $navBtnStyle }
        }
    }
    & $showPanel 'PanelOverview'

    $ctrl['NavOverview'].Add_Click({ & $showPanel 'PanelOverview' })
    $ctrl['NavApps'].Add_Click({ & $showPanel 'PanelApps' })
    $ctrl['NavPrivacy'].Add_Click({ & $showPanel 'PanelPrivacy' })
    $ctrl['NavCopilotEdge'].Add_Click({ & $showPanel 'PanelCopilotEdge' })
    $ctrl['NavServices'].Add_Click({ & $showPanel 'PanelServices' })
    $ctrl['NavTasks'].Add_Click({ & $showPanel 'PanelTasks' })
    $ctrl['NavEssentials'].Add_Click({ & $showPanel 'PanelEssentials' })
    $ctrl['NavOffline'].Add_Click({ & $showPanel 'PanelOffline' })
    $ctrl['NavRollback'].Add_Click({ & $refreshSnapshots; & $showPanel 'PanelRollback' })

    # Preset buttons
    $applyPresetUi = {
        param([string]$PresetName)
        Update-SelectionByPreset -ViewModel $vm -Preset $PresetName | Out-Null
        $ctrl['ChkRemoveEdge'].IsChecked = $vm.RemoveEdge
        $ctrl['ChkRemoveOneDrive'].IsChecked = $vm.RemoveOneDrive
        $ctrl['ChkCopilotLockout'].IsChecked = $vm.CopilotLockout
        & $updatePresetButtons
        & $refreshLists
    }
    $ctrl['BtnPresetSafe'].Add_Click({ & $applyPresetUi 'Safe' })
    $ctrl['BtnPresetBalanced'].Add_Click({ & $applyPresetUi 'Balanced' })
    $ctrl['BtnPresetAggressive'].Add_Click({ & $applyPresetUi 'Aggressive' })
    $ctrl['BtnPresetNone'].Add_Click({ & $applyPresetUi 'None' })

    $ctrl['ChkDryRun'].Add_Click({ & $refreshLists })
    $ctrl['ChkRemoveEdge'].Add_Click({ $vm.RemoveEdge = [bool]$ctrl['ChkRemoveEdge'].IsChecked; & $refreshLists })
    $ctrl['ChkRemoveOneDrive'].Add_Click({ $vm.RemoveOneDrive = [bool]$ctrl['ChkRemoveOneDrive'].IsChecked; & $refreshLists })
    $ctrl['ChkDisableWindowsUpdate'].Add_Click({ $vm.DisableWindowsUpdate = [bool]$ctrl['ChkDisableWindowsUpdate'].IsChecked; & $refreshLists })
    $ctrl['ChkKeepStoreWorking'].Add_Click({ $vm.KeepStoreWorking = [bool]$ctrl['ChkKeepStoreWorking'].IsChecked; & $refreshLists })
    $ctrl['ChkCopilotLockout'].Add_Click({ $vm.CopilotLockout = [bool]$ctrl['ChkCopilotLockout'].IsChecked; & $refreshLists })

    # Search & Risk filter events
    $ctrl['TxtSearchApps'].Add_TextChanged({ & $refreshLists })
    $ctrl['CmbRiskApps'].Add_SelectionChanged({ & $refreshLists })
    $ctrl['TxtSearchTweaks'].Add_TextChanged({ & $refreshLists })
    $ctrl['CmbRiskTweaks'].Add_SelectionChanged({ & $refreshLists })
    $ctrl['TxtSearchServices'].Add_TextChanged({ & $refreshLists })
    $ctrl['TxtSearchTasks'].Add_TextChanged({ & $refreshLists })
    $ctrl['CmbRiskTasks'].Add_SelectionChanged({ & $refreshLists })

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
        if ($sel) { & $setItemsSource $ctrl['ListSnapshotTweaks'] $sel.Tweaks }
    })
    $ctrl['BtnRefreshBackups'].Add_Click({ & $refreshSnapshots })

    # Open log/error buttons
    $ctrl['BtnOpenLogsFolder'].Add_Click({
        $target = if ($syncState.LogDir -and (Test-Path -Path $syncState.LogDir)) { $syncState.LogDir } else { $baseLogsRoot }
        if (-not (Test-Path -Path $target)) { New-Item -ItemType Directory -Path $target -Force | Out-Null }
        Start-Process explorer.exe $target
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
        try {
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
                    $ctrl['TxtErrorBannerMsg'].Text = "$($syncState.ErrorCount) error(s) logged in $($syncState.LogDir)."
                    $ctrl['ErrorAlertBanner'].Visibility = 'Visible'
                }
                if ($null -ne $syncState.ScanResults) {
                    $res = $syncState.ScanResults
                    $syncState.ScanResults = $null
                    foreach ($a in $vm.Apps) {
                        $matched = @($res.InstalledAppx | Where-Object { $_ -like $a.Name })
                        $a.StatusText = if ($matched.Count -gt 0) { 'Installed' } else { 'Removed' }
                    }
                    foreach ($t in $vm.Tweaks) {
                        if ($res.AppliedTweaks -contains $t.Id) { $t.StatusText = 'Applied' } else { $t.StatusText = 'Default' }
                    }
                    foreach ($s in $vm.Services) {
                        if ($res.Services.ContainsKey($s.Name)) { $s.StatusText = "$($res.Services[$s.Name]) -> $($s.Raw.targetStartType)" }
                    }
                    foreach ($tk in $vm.Tasks) {
                        if ($res.Tasks.ContainsKey($tk.Name)) { $tk.StatusText = $res.Tasks[$tk.Name] }
                    }
                    & $refreshLists
                }
            }
        }
        catch {
            $consoleLogs.Add([PSCustomObject]@{ Line = "[WARN] UI refresh error: $($_.Exception.Message)"; Color = '#F59E0B' })
        }
    })
    $timer.Start()

    $runPlan = {
        param([bool]$IsPreviewButton)
        $vm.CreateRestorePoint = [bool]$ctrl['ChkRestorePoint'].IsChecked
        $vm.CopilotLockout = [bool]$ctrl['ChkCopilotLockout'].IsChecked
        $vm.RemoveEdge = [bool]$ctrl['ChkRemoveEdge'].IsChecked
        $vm.RemoveOneDrive = [bool]$ctrl['ChkRemoveOneDrive'].IsChecked
        $vm.DisableWindowsUpdate = [bool]$ctrl['ChkDisableWindowsUpdate'].IsChecked
        $vm.KeepStoreWorking = [bool]$ctrl['ChkKeepStoreWorking'].IsChecked
        $vm.Mode = if ($ctrl['ChkOfflineMode'].IsChecked) { 'Offline' } else { 'Live' }
        $vm.WimPath = $ctrl['TxtWimPath'].Text
        $vm.ImageIndex = [int]($ctrl['TxtImageIndex'].Text)
        $vm.MountPath = $ctrl['TxtMountPath'].Text

        if ($IsPreviewButton) {
            $vm.DryRun = $true
        }
        elseif ($ctrl['ChkDryRun'].IsChecked) {
            $choice = [System.Windows.MessageBox]::Show(
                "Dry-Run Mode is currently checked (simulation only - no changes would be made to Windows).`n`nClick YES to switch to LIVE mode and apply your selected changes for real.`nClick NO to run a safe Dry-Run simulation instead.`nClick CANCEL to abort.",
                'Dry-Run Mode Active - Switch to Live Execution?',
                [System.Windows.MessageBoxButton]::YesNoCancel,
                [System.Windows.MessageBoxImage]::Question
            )
            if ($choice -eq [System.Windows.MessageBoxResult]::Cancel) { return }
            if ($choice -eq [System.Windows.MessageBoxResult]::Yes) {
                $ctrl['ChkDryRun'].IsChecked = $false
                $vm.DryRun = $false
                & $refreshLists
            }
            else {
                $vm.DryRun = $true
            }
        }
        else {
            $confirm = [System.Windows.MessageBox]::Show(
                "Apply selected LIVE changes to $($vm.Mode) system?`n(Edge Removal: $($vm.RemoveEdge), Preset: $($vm.ActivePreset))",
                'Confirm Live Execution',
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Warning
            )
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            $vm.DryRun = $false
        }

        if (-not $vm.DryRun -and -not $isAdmin) {
            $elev = [System.Windows.MessageBox]::Show(
                "Windows11-debre is running as a Standard User. Removing Appx packages, modifying HKLM policies, and configuring services requires Administrator privileges.`n`nRestart GUI as Administrator now?",
                'Administrator Privileges Required',
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Warning
            )
            if ($elev -eq [System.Windows.MessageBoxResult]::Yes) {
                $psExe = if ($PSVersionTable.PSVersion.Major -ge 6) { 'pwsh.exe' } else { 'powershell.exe' }
                $debloatScript = Join-Path $RootDir 'Debloat.ps1'
                Start-Process -FilePath $psExe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$debloatScript`"", '-GUI') -Verb RunAs
                $window.Close()
            }
            return
        }

        $plan = Build-ExecutionPlan -ViewModel $vm
        & $startWorker {
            $ErrorActionPreference = 'Stop'
            Import-Module (Join-Path $RootDir 'modules/Logger.psm1') -Force -DisableNameChecking
            Import-Module (Join-Path $RootDir 'modules/OfflineImage.psm1') -Force -DisableNameChecking
            Import-Module (Join-Path $RootDir 'modules/AppRemover.psm1') -Force -DisableNameChecking
            Import-Module (Join-Path $RootDir 'modules/RegistryTweaker.psm1') -Force -DisableNameChecking
            Import-Module (Join-Path $RootDir 'modules/ServiceManager.psm1') -Force -DisableNameChecking
            Import-Module (Join-Path $RootDir 'modules/TaskManager.psm1') -Force -DisableNameChecking
            Import-Module (Join-Path $RootDir 'modules/EdgeRemover.psm1') -Force -DisableNameChecking
            Import-Module (Join-Path $RootDir 'modules/OneDriveRemover.psm1') -Force -DisableNameChecking
            Import-Module (Join-Path $RootDir 'modules/UpdateBlocker.psm1') -Force -DisableNameChecking

            $ts = (Get-Date).ToString('yyyyMMdd-HHmmss')
            $logDir = Join-Path $RootDir "logs/$ts"
            $backupDir = Join-Path $RootDir "backups/$ts"
            $logPaths = Initialize-Logger -LogDir $logDir
            Set-LogSink -Queue $SyncState.LogQueue

            $SyncState.LogDir = $logDir
            $SyncState.ErrorsJsonlPath = $logPaths.ErrorsJsonlPath
            $SyncState.CrashReportPath = $logPaths.CrashReportPath

            $plan = $WorkerArgs.Plan
            $mounted = $false
            $hadError = $false
            $controlSet = 'ControlSet001'

            Write-Log -Level 'INFO' -Module 'GUI' -Message "Starting $(if ($plan.DryRun) { 'DRY-RUN' } else { 'LIVE' }) execution (Mode=$($plan.Mode), Preset=$($plan.Preset), EdgeRemoval=$($plan.RemoveEdge)). Logs: $logDir"

            try {
                if ($plan.Mode -eq 'Offline') {
                    $SyncState.CurrentStep = 'Mounting offline WIM...'
                    $SyncState.ProgressPercent = 10
                    Mount-OfflineWindowsImage -WimPath $plan.WimPath -ImageIndex $plan.ImageIndex -MountPath $plan.MountPath -DryRun:$plan.DryRun
                    $mounted = $true
                    if (-not $plan.DryRun) { $controlSet = Get-OfflineControlSet }
                }
                elseif ($plan.CreateRestorePoint) {
                    $SyncState.CurrentStep = 'Enabling System Protection & creating Restore Point...'
                    $SyncState.ProgressPercent = 15
                    Invoke-SystemRestoreCheckpoint -Description 'Windows11-debre' -DryRun:$plan.DryRun
                }

                $SyncState.CurrentStep = "Processing $($plan.Apps.Count) Appx package(s)..."
                $SyncState.ProgressPercent = 35
                Remove-DebloatApps -Apps $plan.Apps -Mode $plan.Mode -MountPath $plan.MountPath -DryRun:$plan.DryRun

                $SyncState.CurrentStep = "Applying $($plan.Tweaks.Count) registry tweak(s)..."
                $SyncState.ProgressPercent = 60
                Invoke-RegistryTweaks -Tweaks $plan.Tweaks -BackupDir $backupDir -Mode $plan.Mode -ControlSet $controlSet -DryRun:$plan.DryRun

                $SyncState.CurrentStep = "Configuring $($plan.Services.Count) service(s)..."
                $SyncState.ProgressPercent = 75
                Set-DebloatServices -Services $plan.Services -BackupDir $backupDir -Mode $plan.Mode -ControlSet $controlSet -DryRun:$plan.DryRun

                $SyncState.CurrentStep = "Disabling $($plan.Tasks.Count) scheduled task(s)..."
                $SyncState.ProgressPercent = 85
                Disable-DebloatTasks -Tasks $plan.Tasks -BackupDir $backupDir -Mode $plan.Mode -DryRun:$plan.DryRun

                if ($plan.RemoveEdge) {
                    $SyncState.CurrentStep = 'Removing Microsoft Edge...'
                    $SyncState.ProgressPercent = 90
                    Remove-MicrosoftEdge -Mode $plan.Mode -MountPath $plan.MountPath -DryRun:$plan.DryRun
                }

                if ($plan.RemoveOneDrive) {
                    $SyncState.CurrentStep = 'Uninstalling OneDrive...'
                    $SyncState.ProgressPercent = 95
                    Remove-OneDrive -Mode $plan.Mode -MountPath $plan.MountPath -DryRun:$plan.DryRun
                }

                if ($plan.DisableWindowsUpdate) {
                    $SyncState.CurrentStep = 'Disabling Windows Update & FoD...'
                    $SyncState.ProgressPercent = 98
                    Disable-WindowsUpdate -Mode $plan.Mode -ControlSet $controlSet -BackupDir $backupDir -KeepStoreWorking:$plan.KeepStoreWorking -DryRun:$plan.DryRun
                }

                if ($plan.Mode -eq 'Live' -and -not $plan.DryRun) {
                    Stop-Process -Name 'StartMenuExperienceHost' -Force -ErrorAction SilentlyContinue
                }

                $SyncState.ProgressPercent = 100
                $SyncState.CurrentStep = "Completed ($(if ($plan.DryRun) { 'Dry-Run' } else { 'Live' }))"
                Write-Log -Level 'INFO' -Module 'GUI' -Message "Execution finished. Log saved to: $($logPaths.LogFilePath)"
            }
            catch {
                $hadError = $true
                Write-Log -Level 'ERROR' -Module 'GUI' -Message $_.Exception.Message -ErrorRecord $_
                $cp = Write-CrashReport -ErrorRecord $_ -Mode $plan.Mode -Preset $plan.Preset
                $SyncState.CrashReportPath = $cp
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
        $tweaksCopy = @($vm.Tweaks | ForEach-Object { $_.Raw })
        $svcsCopy = @($vm.Services | ForEach-Object { $_.Raw })
        $tasksCopy = @($vm.Tasks | ForEach-Object { $_.Raw })
        & $startWorker {
            Import-Module (Join-Path $RootDir 'modules/Logger.psm1') -Force -DisableNameChecking
            Set-LogSink -Queue $SyncState.LogQueue
            $SyncState.CurrentStep = 'Scanning installed Appx packages...'
            $SyncState.ProgressPercent = 25
            $installed = @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name)
            Write-Log -Level 'INFO' -Module 'Scanner' -Message "Found $($installed.Count) total AllUsers Appx packages."

            $SyncState.CurrentStep = 'Scanning registry policies...'
            $SyncState.ProgressPercent = 50
            $appliedTweaks = @()
            foreach ($t in $WorkerArgs.Tweaks) {
                $psPath = "$($t.hive):\$($t.subkey)"
                if (Test-Path -Path $psPath) {
                    $val = (Get-ItemProperty -Path $psPath -Name $t.name -ErrorAction SilentlyContinue).($t.name)
                    if ($null -ne $val -and "$val" -eq "$($t.value)") { $appliedTweaks += $t.id }
                }
            }

            $SyncState.CurrentStep = 'Scanning services & scheduled tasks...'
            $SyncState.ProgressPercent = 80
            $svcMap = @{}
            foreach ($s in $WorkerArgs.Services) {
                $svc = Get-Service -Name $s.name -ErrorAction SilentlyContinue
                $svcMap[$s.name] = if ($svc) { $svc.StartType.ToString() } else { 'Not Found' }
            }
            $taskMap = @{}
            foreach ($tk in $WorkerArgs.Tasks) {
                $tObj = Get-ScheduledTask -TaskPath $tk.taskPath -TaskName $tk.taskName -ErrorAction SilentlyContinue
                $taskMap["$($tk.taskPath)$($tk.taskName)"] = if ($tObj) { $tObj.State.ToString() } else { 'Not Found' }
            }

            $pf86 = if (${env:ProgramFiles(x86)}) { ${env:ProgramFiles(x86)} } else { 'C:\Program Files (x86)' }
            $edgePresent = Test-Path -Path "$pf86\Microsoft\Edge\Application\msedge.exe"
            Write-Log -Level 'INFO' -Module 'Scanner' -Message "Scan complete: $($appliedTweaks.Count) tweak(s) already applied, Edge browser exe present = $edgePresent."

            $SyncState.ScanResults = @{
                InstalledAppx = $installed
                AppliedTweaks = $appliedTweaks
                Services      = $svcMap
                Tasks         = $taskMap
            }
            $SyncState.ProgressPercent = 100
            $SyncState.CurrentStep = 'Scan complete'
            $SyncState.IsRunning = $false
        } @{ Tweaks = $tweaksCopy; Services = $svcsCopy; Tasks = $tasksCopy }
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
            if ($snap.HasTaskBackup) { Restore-TaskState -BackupDir $snap.Path }
            if (Test-Path -Path (Join-Path $snap.Path 'update-blocker.json') -PathType Leaf) { Restore-WindowsUpdate -Mode 'Live' -BackupDir $snap.Path }
            $consoleLogs.Add([PSCustomObject]@{ Line = "[INFO] Full session rollback completed from $($snap.Timestamp)."; Color = '#10B981' })
        }
    })

    $ctrl['BtnExportProfile'].Add_Click({
        $dlg = New-Object Microsoft.Win32.SaveFileDialog
        $dlg.Filter = 'Debloat Profile (*.json)|*.json'
        $dlg.FileName = 'win11-25h2-profile.json'
        if ($dlg.ShowDialog()) {
            $vm.CreateRestorePoint = [bool]$ctrl['ChkRestorePoint'].IsChecked
            $vm.CopilotLockout = [bool]$ctrl['ChkCopilotLockout'].IsChecked
            $vm.RemoveEdge = [bool]$ctrl['ChkRemoveEdge'].IsChecked
            $vm.RemoveOneDrive = [bool]$ctrl['ChkRemoveOneDrive'].IsChecked
            Export-DebloatProfile -ViewModel $vm -Path $dlg.FileName | Out-Null
            $consoleLogs.Add([PSCustomObject]@{ Line = "[INFO] Saved custom profile to '$($dlg.FileName)'."; Color = '#10B981' })
        }
    })
    $ctrl['BtnImportProfile'].Add_Click({
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Filter = 'Debloat Profile (*.json)|*.json|All Files (*.*)|*.*'
        if ($dlg.ShowDialog()) {
            Import-DebloatProfile -ViewModel $vm -Path $dlg.FileName | Out-Null
            $ctrl['ChkRestorePoint'].IsChecked = $vm.CreateRestorePoint
            $ctrl['ChkCopilotLockout'].IsChecked = $vm.CopilotLockout
            $ctrl['ChkRemoveEdge'].IsChecked = $vm.RemoveEdge
            $ctrl['ChkRemoveOneDrive'].IsChecked = $vm.RemoveOneDrive
            & $updatePresetButtons
            & $refreshLists
            $consoleLogs.Add([PSCustomObject]@{ Line = "[INFO] Loaded custom profile from '$($dlg.FileName)'."; Color = '#38BDF8' })
        }
    })
    $ctrl['BtnInstallEssentials'].Add_Click({
        $selectedEss = @($vm.Essentials | Where-Object { $_.IsSelected } | ForEach-Object { $_.Raw })
        $isDry = [bool]$ctrl['ChkDryRun'].IsChecked
        & $startWorker {
            Import-Module (Join-Path $RootDir 'modules/Logger.psm1') -Force -DisableNameChecking
            Import-Module (Join-Path $RootDir 'modules/EssentialsInstaller.psm1') -Force -DisableNameChecking
            $ts = (Get-Date).ToString('yyyyMMdd-HHmmss')
            $logDir = Join-Path $RootDir "logs/$ts"
            Initialize-Logger -LogDir $logDir | Out-Null
            Set-LogSink -Queue $SyncState.LogQueue
            $SyncState.LogDir = $logDir
            $SyncState.CurrentStep = "Installing $($WorkerArgs.Items.Count) essential(s) via winget..."
            $SyncState.ProgressPercent = 40
            Install-Essentials -Items $WorkerArgs.Items -DryRun:$WorkerArgs.DryRun
            $SyncState.ProgressPercent = 100
            $SyncState.CurrentStep = 'Essentials step complete'
            $SyncState.IsRunning = $false
        } @{ Items = $selectedEss; DryRun = $isDry }
    })

    $ctrl['BtnReenableWindowsUpdate'].Add_Click({
        $isDry = [bool]$ctrl['ChkDryRun'].IsChecked
        if (-not $isDry -and -not $isAdmin) {
            [System.Windows.MessageBox]::Show('Re-enabling Windows Update requires Administrator privileges.', 'Admin Required') | Out-Null
            return
        }
        & $startWorker {
            Import-Module (Join-Path $RootDir 'modules/Logger.psm1') -Force -DisableNameChecking
            Import-Module (Join-Path $RootDir 'modules/UpdateBlocker.psm1') -Force -DisableNameChecking
            Set-LogSink -Queue $SyncState.LogQueue
            $SyncState.CurrentStep = 'Re-enabling Windows Update...'
            $SyncState.ProgressPercent = 50
            Restore-WindowsUpdate -Mode 'Live' -DryRun:$WorkerArgs.DryRun
            $SyncState.ProgressPercent = 100
            $SyncState.CurrentStep = 'Windows Update restored'
            $SyncState.IsRunning = $false
        } @{ DryRun = $isDry }
    })

    $window.Add_Closed({ $timer.Stop() })
    $window.ShowDialog() | Out-Null
}

Export-ModuleMember -Function New-DebloatViewModel, Update-SelectionByPreset, Get-FilteredItems, Build-ExecutionPlan, Get-BackupSnapshots, Export-DebloatProfile, Import-DebloatProfile, Show-DebloatGui

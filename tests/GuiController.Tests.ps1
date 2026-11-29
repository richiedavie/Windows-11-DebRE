BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $root 'modules/ConfigLoader.psm1') -Force
    Import-Module (Join-Path $root 'modules/GuiController.psm1') -Force
}

Describe 'GuiController & MainWindow.xaml' {
    It 'parses ui/MainWindow.xaml as valid XML without x:Class, mc:Ignorable, or d: attributes' {
        $root = Split-Path -Path $PSScriptRoot -Parent
        $xamlPath = Join-Path $root 'ui/MainWindow.xaml'
        Test-Path -Path $xamlPath | Should -BeTrue

        $raw = Get-Content -Path $xamlPath -Raw -Encoding UTF8
        { [xml]$raw } | Should -Not -Throw

        $raw | Should -Not -Match 'x:Class'
        $raw | Should -Not -Match 'mc:Ignorable'
        $raw | Should -Not -Match '\sd:'
    }

    It 'builds a ViewModel from configs with Safe/Balanced/Aggressive preset selection' {
        $root = Split-Path -Path $PSScriptRoot -Parent
        $vm = New-DebloatViewModel -RootDir $root -Preset 'Balanced' -SkipLiveScan

        $vm.Apps.Count | Should -BeGreaterThan 0
        $vm.Tweaks.Count | Should -BeGreaterThan 0
        $vm.Services.Count | Should -BeGreaterThan 0
        $vm.DryRun | Should -BeTrue
        $vm.CreateRestorePoint | Should -BeTrue
        $vm.RemoveEdge | Should -BeFalse

        ($vm.Apps | Where-Object { $_.Risk -eq 'Aggressive' -and $_.IsSelected }).Count | Should -Be 0
        ($vm.Apps | Where-Object { $_.Risk -eq 'Safe' -and $_.IsSelected }).Count | Should -BeGreaterThan 0
    }

    It 'updates selections across Safe, Aggressive, None, and Custom presets' {
        $root = Split-Path -Path $PSScriptRoot -Parent
        $vm = New-DebloatViewModel -RootDir $root -Preset 'Balanced' -SkipLiveScan

        Update-SelectionByPreset -ViewModel $vm -Preset 'Safe' | Out-Null
        ($vm.Tweaks | Where-Object { $_.Risk -eq 'Moderate' -and $_.IsSelected }).Count | Should -Be 0
        $vm.RemoveEdge | Should -BeFalse

        Update-SelectionByPreset -ViewModel $vm -Preset 'Aggressive' | Out-Null
        ($vm.Apps | Where-Object { -not $_.IsSelected }).Count | Should -Be 0
        $vm.RemoveEdge | Should -BeTrue

        Update-SelectionByPreset -ViewModel $vm -Preset 'None' | Out-Null
        ($vm.Apps | Where-Object { $_.IsSelected }).Count | Should -Be 0
        ($vm.Tweaks | Where-Object { $_.IsSelected }).Count | Should -Be 0
        ($vm.Services | Where-Object { $_.IsSelected }).Count | Should -Be 0
        $vm.RemoveEdge | Should -BeFalse

        $vm.Apps[0].IsSelected = $true
        Update-SelectionByPreset -ViewModel $vm -Preset 'Custom' | Out-Null
        $vm.Apps[0].IsSelected | Should -BeTrue
    }

    It 'filters items by risk and search query' {
        $root = Split-Path -Path $PSScriptRoot -Parent
        $vm = New-DebloatViewModel -RootDir $root -Preset 'Balanced' -SkipLiveScan

        $copilotTweaks = Get-FilteredItems -Items $vm.Tweaks -SearchQuery 'Copilot'
        $copilotTweaks.Count | Should -BeGreaterThan 0

        $safeOnly = Get-FilteredItems -Items $vm.Apps -RiskFilter 'Safe'
        ($safeOnly | Where-Object { $_.Risk -ne 'Safe' }).Count | Should -Be 0
    }

    It 'builds an accurate ExecutionPlan from ViewModel state' {
        $root = Split-Path -Path $PSScriptRoot -Parent
        $vm = New-DebloatViewModel -RootDir $root -Preset 'Safe' -SkipLiveScan
        $vm.DryRun = $false
        $vm.RemoveEdge = $true

        $plan = Build-ExecutionPlan -ViewModel $vm
        $plan.Preset | Should -Be 'Safe'
        $plan.DryRun | Should -BeFalse
        $plan.RemoveEdge | Should -BeTrue
        $plan.Apps.Count | Should -Be ($vm.Apps | Where-Object { $_.IsSelected }).Count
        $plan.Tweaks.Count | Should -Be ($vm.Tweaks | Where-Object { $_.IsSelected }).Count
        $plan.Services.Count | Should -Be ($vm.Services | Where-Object { $_.IsSelected }).Count
    }

    It 'reads backup snapshots from backups/*/manifest.json' {
        $tmpBackups = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-snaps-$(Get-Random)"
        $snap1 = Join-Path $tmpBackups '20261129-100000'
        $snap2 = Join-Path $tmpBackups '20261129-120000'
        New-Item -ItemType Directory -Path $snap1, $snap2 -Force | Out-Null

        try {
            @([PSCustomObject]@{ id = 't1'; resolvedKey = 'HKLM\SOFTWARE\Test' }) | ConvertTo-Json | Set-Content -Path (Join-Path $snap1 'manifest.json')
            @([PSCustomObject]@{ id = 't2'; resolvedKey = 'HKCU\Software\Test' }) | ConvertTo-Json | Set-Content -Path (Join-Path $snap2 'manifest.json')
            '[]' | Set-Content -Path (Join-Path $snap2 'services.json')

            $snaps = Get-BackupSnapshots -BackupsRoot $tmpBackups
            $snaps.Count | Should -Be 2
            $snaps[0].Timestamp | Should -Be '20261129-120000'
            $snaps[0].HasServiceBackup | Should -BeTrue
            $snaps[1].HasServiceBackup | Should -BeFalse
        }
        finally {
            Remove-Item -Path $tmpBackups -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'exports and imports custom Debloat profiles cleanly' {
        $root = Split-Path -Path $PSScriptRoot -Parent
        $vm = New-DebloatViewModel -RootDir $root -Preset 'None' -SkipLiveScan
        $vm.Apps[0].IsSelected = $true
        $vm.Tweaks[0].IsSelected = $true
        $vm.RemoveOneDrive = $true
        $vm.RemoveEdge = $false

        $tmpProfile = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-prof-$(Get-Random).json"
        try {
            Export-DebloatProfile -ViewModel $vm -Path $tmpProfile | Out-Null
            Test-Path -Path $tmpProfile | Should -BeTrue

            $vm2 = New-DebloatViewModel -RootDir $root -Preset 'Aggressive' -SkipLiveScan
            Import-DebloatProfile -ViewModel $vm2 -Path $tmpProfile | Out-Null

            $vm2.ActivePreset | Should -Be 'Custom'
            $vm2.RemoveOneDrive | Should -BeTrue
            $vm2.RemoveEdge | Should -BeFalse
            ($vm2.Apps | Where-Object { $_.IsSelected }).Count | Should -Be 1
            ($vm2.Tweaks | Where-Object { $_.IsSelected }).Count | Should -Be 1
        }
        finally {
            Remove-Item -Path $tmpProfile -Force -ErrorAction SilentlyContinue
        }
    }
}

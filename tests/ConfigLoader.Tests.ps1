BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $root 'modules/ConfigLoader.psm1') -Force
}

Describe 'ConfigLoader' {
    It 'loads valid apps.json with risk tiers' {
        $root = Split-Path -Path $PSScriptRoot -Parent
        $apps = Get-AppConfig -Path (Join-Path $root 'config/apps.json')
        $apps.Count | Should -BeGreaterThan 0
        $apps[0].name | Should -Not -BeNullOrEmpty
        $apps[0].risk | Should -BeIn @('Safe', 'Moderate', 'Aggressive')
    }

    It 'loads valid tweaks.json with risk tiers' {
        $root = Split-Path -Path $PSScriptRoot -Parent
        $tweaks = Get-TweakConfig -Path (Join-Path $root 'config/tweaks.json')
        $tweaks.Count | Should -BeGreaterThan 0
        $tweaks[0].id | Should -Not -BeNullOrEmpty
        $tweaks[0].risk | Should -BeIn @('Safe', 'Moderate', 'Aggressive')
    }

    It 'loads valid services.json with risk tiers' {
        $root = Split-Path -Path $PSScriptRoot -Parent
        $services = Get-ServiceConfig -Path (Join-Path $root 'config/services.json')
        $services.Count | Should -BeGreaterThan 0
        $services[0].name | Should -Not -BeNullOrEmpty
        $services[0].risk | Should -BeIn @('Safe', 'Moderate', 'Aggressive')
    }

    It 'loads valid tasks.json with risk tiers' {
        $root = Split-Path -Path $PSScriptRoot -Parent
        $tasks = Get-TaskConfig -Path (Join-Path $root 'config/tasks.json')
        $tasks.Count | Should -BeGreaterThan 0
        $tasks[0].taskName | Should -Not -BeNullOrEmpty
        $tasks[0].risk | Should -BeIn @('Safe', 'Moderate', 'Aggressive')
    }

    It 'loads valid essentials.json' {
        $root = Split-Path -Path $PSScriptRoot -Parent
        $ess = Get-EssentialConfig -Path (Join-Path $root 'config/essentials.json')
        $ess.Count | Should -BeGreaterThan 0
        $ess[0].id | Should -Not -BeNullOrEmpty
    }

    It 'throws when config file does not exist' {
        { Get-AppConfig -Path '/nonexistent/apps.json' } | Should -Throw '*not found*'
    }

    It 'throws on malformed JSON' {
        $tmp = [System.IO.Path]::GetTempFileName()
        '{ invalid json' | Set-Content -Path $tmp
        try {
            { Get-AppConfig -Path $tmp } | Should -Throw '*Invalid JSON*'
        }
        finally {
            Remove-Item -Path $tmp -Force -ErrorAction SilentlyContinue
        }
    }

    It 'throws on invalid hive in tweaks.json' {
        $tmp = [System.IO.Path]::GetTempFileName()
        '{"tweaks":[{"id":"t1","risk":"Safe","hive":"HKCR","subkey":"x","name":"y","type":"DWord","value":1}]}' | Set-Content -Path $tmp
        try {
            { Get-TweakConfig -Path $tmp } | Should -Throw '*Invalid hive*'
        }
        finally {
            Remove-Item -Path $tmp -Force -ErrorAction SilentlyContinue
        }
    }

    It 'throws on invalid risk tier' {
        $tmp = [System.IO.Path]::GetTempFileName()
        '{"apps":[{"name":"App1","category":"Test","risk":"Extreme"}]}' | Set-Content -Path $tmp
        try {
            { Get-AppConfig -Path $tmp } | Should -Throw '*Invalid risk*'
        }
        finally {
            Remove-Item -Path $tmp -Force -ErrorAction SilentlyContinue
        }
    }

    It 'filters items correctly by Preset' {
        $items = @(
            [PSCustomObject]@{ name = 'a'; risk = 'Safe' },
            [PSCustomObject]@{ name = 'b'; risk = 'Moderate' },
            [PSCustomObject]@{ name = 'c'; risk = 'Aggressive' }
        )

        (Select-ByPreset -Items $items -Preset 'Safe').name | Should -Be @('a')
        (Select-ByPreset -Items $items -Preset 'Balanced').name | Should -Be @('a', 'b')
        (Select-ByPreset -Items $items -Preset 'Aggressive').name | Should -Be @('a', 'b', 'c')
        (Select-ByPreset -Items $items -Preset 'All').name | Should -Be @('a', 'b', 'c')
    }
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $root 'modules/Logger.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'modules/RegistryTweaker.psm1') -Force -DisableNameChecking
}

Describe 'RegistryTweaker' {
    It 'resolves Live and Offline paths with dynamic ControlSet' {
        $live = Resolve-RegistryKeyPath -Hive 'HKLM' -Subkey 'SOFTWARE\Policies\Test' -Mode 'Live'
        $live.PsPath | Should -Be 'HKLM:\SOFTWARE\Policies\Test'

        $offHklm = Resolve-RegistryKeyPath -Hive 'HKLM' -Subkey 'SOFTWARE\Policies\Test' -Mode 'Offline'
        $offHklm.RegExePath | Should -Be 'HKLM\OFFLINE_SOFTWARE\Policies\Test'

        $offSys = Resolve-RegistryKeyPath -Hive 'HKLM' -Subkey 'SYSTEM\CurrentControlSet\Services\DiagTrack' -Mode 'Offline' -ControlSet 'ControlSet002'
        $offSys.RegExePath | Should -Be 'HKLM\OFFLINE_SYSTEM\ControlSet002\Services\DiagTrack'

        $offHkcu = Resolve-RegistryKeyPath -Hive 'HKCU' -Subkey 'Software\Test' -Mode 'Offline'
        $offHkcu.RegExePath | Should -Be 'HKU\OFFLINE_DEFAULT\Software\Test'
    }

    It 'does not modify registry or create files in DryRun mode' {
        Mock -ModuleName RegistryTweaker Set-ItemProperty {}
        Mock -ModuleName RegistryTweaker New-Item {}
        Mock -ModuleName RegistryTweaker reg.exe {}

        $tweaks = @(
            [PSCustomObject]@{
                id = 'test-tweak'; risk = 'Safe'; hive = 'HKLM'; subkey = 'SOFTWARE\Test'
                name = 'Val'; type = 'DWord'; value = 0
            }
        )

        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-test-$(Get-Random)"
        Invoke-RegistryTweaks -Tweaks $tweaks -BackupDir $tmpDir -Mode 'Live' -DryRun

        Should -Invoke -ModuleName RegistryTweaker Set-ItemProperty -Times 0
        Should -Invoke -ModuleName RegistryTweaker New-Item -Times 0
        Should -Invoke -ModuleName RegistryTweaker reg.exe -Times 0
        Test-Path -Path $tmpDir | Should -BeFalse
    }

    It 'supports (Default) unnamed registry value tweaks with empty string (Classic Context Menu)' {
        Mock -ModuleName RegistryTweaker reg.exe {
            $global:LASTEXITCODE = 0
        }

        $tweaks = @(
            [PSCustomObject]@{
                id     = 'perf-classic-context-menu'
                risk   = 'Moderate'
                hive   = 'HKCU'
                subkey = 'Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32'
                name   = '(Default)'
                type   = 'String'
                value  = ''
            }
        )

        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-def-$(Get-Random)"
        try {
            Invoke-RegistryTweaks -Tweaks $tweaks -BackupDir $tmpDir -Mode 'Offline'

            Should -Invoke -ModuleName RegistryTweaker reg.exe -Times 1 -Exactly -ParameterFilter {
                $args -contains 'add' -and $args -contains '/ve'
            }
        }
        finally {
            Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'performs surgical value-level rollback without clobbering sibling tweaks' {
        Mock -ModuleName RegistryTweaker reg.exe {
            $global:LASTEXITCODE = 0
        }

        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-rb-$(Get-Random)"
        New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null

        try {
            $manifest = @(
                [PSCustomObject]@{
                    id = 'tweak-a'; mode = 'Offline'
                    resolvedKey = 'HKLM\OFFLINE_SOFTWARE\Policies\SharedKey'
                    psPath = 'HKLM:\OFFLINE_SOFTWARE\Policies\SharedKey'
                    valueName = 'ValueA'; keyExisted = $true; valueExisted = $true
                    originalType = 'DWord'; originalValue = 1; regFile = $null
                },
                [PSCustomObject]@{
                    id = 'tweak-b'; mode = 'Offline'
                    resolvedKey = 'HKLM\OFFLINE_SOFTWARE\Policies\SharedKey'
                    psPath = 'HKLM:\OFFLINE_SOFTWARE\Policies\SharedKey'
                    valueName = 'ValueB'; keyExisted = $true; valueExisted = $false
                    originalType = $null; originalValue = $null; regFile = $null
                }
            )
            $manifest | ConvertTo-Json -Depth 5 | Set-Content -Path (Join-Path $tmpDir 'manifest.json') -Encoding UTF8

            # Rollback only tweak-a; ValueB must not be touched
            Restore-RegistryTweak -BackupDir $tmpDir -TweakId 'tweak-a'

            Should -Invoke -ModuleName RegistryTweaker reg.exe -Times 1 -Exactly -ParameterFilter {
                $args -contains 'add' -and $args -contains 'ValueA'
            }
            Should -Invoke -ModuleName RegistryTweaker reg.exe -Times 0 -ParameterFilter {
                $args -contains 'ValueB' -or $args -contains 'import'
            }
        }
        finally {
            Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

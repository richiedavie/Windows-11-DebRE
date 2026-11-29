BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $root 'modules/Logger.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'modules/ServiceManager.psm1') -Force -DisableNameChecking
}

Describe 'ServiceManager' {
    It 'does not modify services or create backup files in DryRun mode' {
        Mock -ModuleName ServiceManager Set-Service {}
        Mock -ModuleName ServiceManager Stop-Service {}
        Mock -ModuleName ServiceManager New-Item {}

        $services = @(
            [PSCustomObject]@{ name = 'DiagTrack'; risk = 'Safe'; targetStartType = 'Disabled'; offlineStartValue = 4 }
        )

        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-svc-test-$(Get-Random)"
        Set-DebloatServices -Services $services -BackupDir $tmpDir -Mode 'Live' -DryRun

        Should -Invoke -ModuleName ServiceManager Set-Service -Times 0
        Should -Invoke -ModuleName ServiceManager Stop-Service -Times 0
        Test-Path -Path $tmpDir | Should -BeFalse
    }

    It 'uses dynamic ControlSet via reg.exe in Offline mode' {
        Mock -ModuleName ServiceManager reg.exe {
            $global:LASTEXITCODE = 0
            if ($args -contains 'query') {
                return @('    Start    REG_DWORD    0x2')
            }
        }

        $services = @(
            [PSCustomObject]@{ name = 'DiagTrack'; risk = 'Safe'; targetStartType = 'Disabled'; offlineStartValue = 4 }
        )

        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-svc-off-$(Get-Random)"
        try {
            Set-DebloatServices -Services $services -BackupDir $tmpDir -Mode 'Offline' -ControlSet 'ControlSet002'

            Should -Invoke -ModuleName ServiceManager reg.exe -Times 1 -Exactly -ParameterFilter {
                $args -contains 'add' -and ($args -join ' ') -match 'ControlSet002\\Services\\DiagTrack'
            }
            Test-Path -Path (Join-Path $tmpDir 'services.json') | Should -BeTrue
        }
        finally {
            Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'auto-enables VSS/swprv and Enable-ComputerRestore before Checkpoint-Computer' {
        Mock -ModuleName ServiceManager Get-Service {
            param($Name)
            [PSCustomObject]@{ Name = $Name; StartType = 'Disabled' }
        }
        Mock -ModuleName ServiceManager Set-Service {}
        Mock -ModuleName ServiceManager Start-Service {}
        Mock -ModuleName ServiceManager Enable-ComputerRestore {}
        Mock -ModuleName ServiceManager Checkpoint-Computer {}

        Invoke-SystemRestoreCheckpoint -Description 'TestRestore'

        Should -Invoke -ModuleName ServiceManager Set-Service -Times 3 -Exactly
        Should -Invoke -ModuleName ServiceManager Enable-ComputerRestore -Times 1 -Exactly
        Should -Invoke -ModuleName ServiceManager Checkpoint-Computer -Times 1 -Exactly
    }
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $root 'modules/Logger.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'modules/UpdateBlocker.psm1') -Force -DisableNameChecking
}

Describe 'UpdateBlocker' {
    It 'does not modify policies, services, or tasks in DryRun mode' {
        Mock -ModuleName UpdateBlocker Set-ItemProperty {}
        Mock -ModuleName UpdateBlocker Set-Service {}
        Mock -ModuleName UpdateBlocker Stop-Service {}
        Mock -ModuleName UpdateBlocker Disable-ScheduledTask {}

        Disable-WindowsUpdate -Mode 'Live' -DryRun

        Should -Invoke -ModuleName UpdateBlocker Set-ItemProperty -Times 0
        Should -Invoke -ModuleName UpdateBlocker Set-Service -Times 0
        Should -Invoke -ModuleName UpdateBlocker Stop-Service -Times 0
        Should -Invoke -ModuleName UpdateBlocker Disable-ScheduledTask -Times 0
    }

    It 'applies offline policies and disables all 4 Windows Update services via reg.exe' {
        Mock -ModuleName UpdateBlocker reg.exe { $global:LASTEXITCODE = 0 }

        Disable-WindowsUpdate -Mode 'Offline' -ControlSet 'ControlSet002'

        Should -Invoke -ModuleName UpdateBlocker reg.exe -Times 8 -Exactly
        Should -Invoke -ModuleName UpdateBlocker reg.exe -Times 1 -Exactly -ParameterFilter {
            ($args -join ' ') -match 'ControlSet002\\Services\\WaaSMedicSvc'
        }
    }

    It 'restores offline Windows Update services and deletes policies' {
        Mock -ModuleName UpdateBlocker reg.exe { $global:LASTEXITCODE = 0 }

        Restore-WindowsUpdate -Mode 'Offline' -ControlSet 'ControlSet002'

        Should -Invoke -ModuleName UpdateBlocker reg.exe -Times 8 -Exactly
        Should -Invoke -ModuleName UpdateBlocker reg.exe -Times 1 -Exactly -ParameterFilter {
            ($args -join ' ') -match 'ControlSet002\\Services\\wuauserv' -and $args -contains '3'
        }
    }
}

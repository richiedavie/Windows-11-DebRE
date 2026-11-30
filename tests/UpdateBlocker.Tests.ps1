BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $root 'modules/Logger.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'modules/UpdateBlocker.psm1') -Force -DisableNameChecking
}

Describe 'UpdateBlocker' {
    It 'does not modify policies, services, recovery actions, or tasks in DryRun mode' {
        Mock -ModuleName UpdateBlocker Set-ItemProperty {}
        Mock -ModuleName UpdateBlocker Set-Service {}
        Mock -ModuleName UpdateBlocker Stop-Service {}
        Mock -ModuleName UpdateBlocker Disable-ScheduledTask {}
        Mock -ModuleName UpdateBlocker sc.exe {}

        Disable-WindowsUpdate -Mode 'Live' -DryRun

        Should -Invoke -ModuleName UpdateBlocker Set-ItemProperty -Times 0
        Should -Invoke -ModuleName UpdateBlocker Set-Service -Times 0
        Should -Invoke -ModuleName UpdateBlocker Stop-Service -Times 0
        Should -Invoke -ModuleName UpdateBlocker Disable-ScheduledTask -Times 0
        Should -Invoke -ModuleName UpdateBlocker sc.exe -Times 0
    }

    It 'preserves Store/Xbox downloads by default (KeepStoreWorking=True) in Offline mode' {
        Mock -ModuleName UpdateBlocker reg.exe { $global:LASTEXITCODE = 0 }

        Disable-WindowsUpdate -Mode 'Offline' -ControlSet 'ControlSet002'

        Should -Invoke -ModuleName UpdateBlocker reg.exe -Times 1 -Exactly -ParameterFilter {
            ($args -join ' ') -match 'DODownloadMode.*99'
        }
        Should -Invoke -ModuleName UpdateBlocker reg.exe -Times 0 -ParameterFilter {
            $args -contains 'DoNotConnectToWindowsUpdateInternetLocations'
        }
        Should -Invoke -ModuleName UpdateBlocker reg.exe -Times 0 -ParameterFilter {
            ($args -join ' ') -match 'Services\\DoSvc'
        }
        Should -Invoke -ModuleName UpdateBlocker reg.exe -Times 1 -Exactly -ParameterFilter {
            ($args -join ' ') -match 'ControlSet002\\Services\\WaaSMedicSvc'
        }
    }

    It 'performs full lockdown including DoSvc when KeepStoreWorking is false' {
        Mock -ModuleName UpdateBlocker reg.exe { $global:LASTEXITCODE = 0 }

        Disable-WindowsUpdate -Mode 'Offline' -ControlSet 'ControlSet002' -KeepStoreWorking:$false

        Should -Invoke -ModuleName UpdateBlocker reg.exe -Times 1 -Exactly -ParameterFilter {
            $args -contains 'DoNotConnectToWindowsUpdateInternetLocations'
        }
        Should -Invoke -ModuleName UpdateBlocker reg.exe -Times 1 -Exactly -ParameterFilter {
            ($args -join ' ') -match 'ControlSet002\\Services\\DoSvc'
        }
    }

    It 'handles WaaSMedicSvc AccessDenied, TrustedInstaller tasks, and clears sc.exe failure actions' {
        Mock -ModuleName UpdateBlocker Test-Path {
            param($Path)
            if ($Path -like 'HKLM:*') { return $true }
            return (Microsoft.PowerShell.Management\Test-Path -Path $Path)
        }
        Mock -ModuleName UpdateBlocker Get-ItemProperty { [PSCustomObject]@{ Start = 3; DelayedAutostart = 0 } }
        Mock -ModuleName UpdateBlocker New-Item {
            param($Path, $ItemType)
            if ($ItemType -eq 'Directory') {
                return (Microsoft.PowerShell.Management\New-Item -Path $Path -ItemType Directory -Force)
            }
        }
        Mock -ModuleName UpdateBlocker Set-UpdateRegistryDword {}
        Mock -ModuleName UpdateBlocker Remove-ItemProperty { param($Path, $Name) }
        Mock -ModuleName UpdateBlocker Set-Service {}
        Mock -ModuleName UpdateBlocker sc.exe { $global:LASTEXITCODE = 0 }
        Mock -ModuleName UpdateBlocker Get-Service {
            param($Name)
            [PSCustomObject]@{ Name = $Name; Status = 'Running' }
        }
        Mock -ModuleName UpdateBlocker Stop-Service {
            param($Name)
            if ($Name -eq 'WaaSMedicSvc') {
                throw [System.UnauthorizedAccessException]::new('Access is denied')
            }
        }
        Mock -ModuleName UpdateBlocker Get-ScheduledTask {
            param($TaskPath)
            if ($TaskPath -eq '\Microsoft\Windows\WindowsUpdate\') {
                return @(
                    [PSCustomObject]@{ TaskPath = $TaskPath; TaskName = 'ProtectedTask' },
                    [PSCustomObject]@{ TaskPath = $TaskPath; TaskName = 'NormalTask' }
                )
            }
            return @()
        }
        Mock -ModuleName UpdateBlocker Disable-ScheduledTask {
            param($TaskPath, $TaskName)
            if ($TaskName -eq 'ProtectedTask') {
                throw [System.UnauthorizedAccessException]::new('TrustedInstaller access denied')
            }
        }

        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-wu-snap-$(Get-Random)"
        try {
            { Disable-WindowsUpdate -Mode 'Live' -BackupDir $tmpDir } | Should -Not -Throw

            Should -Invoke -ModuleName UpdateBlocker sc.exe -Times 4 -Exactly -ParameterFilter {
                $args -contains 'failure' -and $args -contains 'reset='
            }
            Should -Invoke -ModuleName UpdateBlocker Disable-ScheduledTask -Times 2 -Exactly

            $snapFile = Join-Path $tmpDir 'update-blocker.json'
            Test-Path -Path $snapFile | Should -BeTrue
            $snap = Get-Content -Path $snapFile -Raw | ConvertFrom-Json
            $snap.keepStoreWorking | Should -BeTrue
            $snap.services.Count | Should -Be 4
        }
        finally {
            Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'restores from update-blocker.json snapshot or 25H2 defaults including DoSvc DelayedAutostart' {
        Mock -ModuleName UpdateBlocker reg.exe { $global:LASTEXITCODE = 0 }

        # Fallback to 25H2 defaults
        Restore-WindowsUpdate -Mode 'Offline' -ControlSet 'ControlSet002'
        Should -Invoke -ModuleName UpdateBlocker reg.exe -Times 1 -Exactly -ParameterFilter {
            ($args -join ' ') -match 'Services\\DoSvc.*DelayedAutostart.*1'
        }

        # Restore from snapshot
        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-wu-rb-$(Get-Random)"
        New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
        try {
            @{
                keepStoreWorking = $true
                services = @(
                    @{ name = 'wuauserv'; start = 3; delayedAutostart = 0 },
                    @{ name = 'DoSvc';    start = 2; delayedAutostart = 1 }
                )
            } | ConvertTo-Json -Depth 4 | Set-Content -Path (Join-Path $tmpDir 'update-blocker.json') -Encoding UTF8

            Restore-WindowsUpdate -Mode 'Offline' -ControlSet 'ControlSet001' -BackupDir $tmpDir
            Should -Invoke -ModuleName UpdateBlocker reg.exe -Times 1 -Exactly -ParameterFilter {
                ($args -join ' ') -match 'ControlSet001\\Services\\wuauserv.*Start.*3'
            }
        }
        finally {
            Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

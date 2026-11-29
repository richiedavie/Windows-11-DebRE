BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $root 'modules/Logger.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'modules/OneDriveRemover.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'modules/EssentialsInstaller.psm1') -Force -DisableNameChecking
}

Describe 'OneDriveRemover & EssentialsInstaller' {
    It 'does not kill processes, run OneDriveSetup, or modify registry in Live DryRun mode' {
        Mock -ModuleName OneDriveRemover Stop-Process {}
        Mock -ModuleName OneDriveRemover Start-Process {}
        Mock -ModuleName OneDriveRemover Set-ItemProperty {}
        Mock -ModuleName OneDriveRemover Remove-Item {}

        Remove-OneDrive -Mode 'Live' -DryRun

        Should -Invoke -ModuleName OneDriveRemover Stop-Process -Times 0
        Should -Invoke -ModuleName OneDriveRemover Start-Process -Times 0
        Should -Invoke -ModuleName OneDriveRemover Set-ItemProperty -Times 0
        Should -Invoke -ModuleName OneDriveRemover Remove-Item -Times 0
    }

    It 'cleans offline OneDrive binaries and shortcuts from mounted WIM' {
        Mock -ModuleName OneDriveRemover reg.exe { $global:LASTEXITCODE = 0 }

        $mountDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-od-wim-$(Get-Random)"
        $setup64 = Join-Path $mountDir 'Windows/SysWOW64/OneDriveSetup.exe'
        $shortcut = Join-Path $mountDir 'Users/Default/AppData/Roaming/Microsoft/Windows/Start Menu/Programs/OneDrive.lnk'
        New-Item -ItemType File -Path $setup64 -Force | Out-Null
        New-Item -ItemType File -Path $shortcut -Force | Out-Null

        try {
            Remove-OneDrive -Mode 'Offline' -MountPath $mountDir

            Test-Path -Path $setup64 | Should -BeFalse
            Test-Path -Path $shortcut | Should -BeFalse
        }
        finally {
            Remove-Item -Path $mountDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'does not invoke winget.exe in Essentials DryRun mode' {
        Mock -ModuleName EssentialsInstaller winget.exe {}

        $items = @(
            [PSCustomObject]@{ id = '7zip.7zip'; name = '7-Zip'; category = 'Utilities' }
        )

        Install-Essentials -Items $items -DryRun
        Should -Invoke -ModuleName EssentialsInstaller winget.exe -Times 0
    }

    It 'invokes winget.exe silently for each selected essential app' {
        Mock -ModuleName EssentialsInstaller Get-Command { [PSCustomObject]@{ Name = 'winget.exe' } }
        Mock -ModuleName EssentialsInstaller winget.exe { $global:LASTEXITCODE = 0 }

        $items = @(
            [PSCustomObject]@{ id = 'Mozilla.Firefox'; name = 'Mozilla Firefox'; category = 'Browser' },
            [PSCustomObject]@{ id = '7zip.7zip'; name = '7-Zip'; category = 'Utilities' }
        )

        Install-Essentials -Items $items
        Should -Invoke -ModuleName EssentialsInstaller winget.exe -Times 2 -Exactly
    }
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $root 'modules/Logger.psm1') -Force
    Import-Module (Join-Path $root 'modules/AppRemover.psm1') -Force
}

Describe 'AppRemover' {
    It 'protects all hardcoded dependency packages' {
        Test-ProtectedPackage -PackageName 'Microsoft.VCLibs.140.00' | Should -BeTrue
        Test-ProtectedPackage -PackageName 'Microsoft.UI.Xaml.2.8' | Should -BeTrue
        Test-ProtectedPackage -PackageName 'Microsoft.WindowsStore' | Should -BeTrue
        Test-ProtectedPackage -PackageName 'Microsoft.Win32WebViewHost' | Should -BeTrue
        Test-ProtectedPackage -PackageName 'MicrosoftEdgeWebView2Runtime' | Should -BeTrue
        Test-ProtectedPackage -PackageName 'Microsoft.SecHealthUI' | Should -BeTrue
        Test-ProtectedPackage -PackageName 'Microsoft.XboxIdentityProvider' | Should -BeTrue
        Test-ProtectedPackage -PackageName 'Microsoft.WindowsTerminal' | Should -BeTrue
        Test-ProtectedPackage -PackageName 'Microsoft.BingNews' | Should -BeFalse
    }

    It 'does not invoke removal commands in DryRun mode' {
        Mock -ModuleName AppRemover Get-AppxProvisionedPackage {}
        Mock -ModuleName AppRemover Remove-AppxProvisionedPackage {}
        Mock -ModuleName AppRemover Get-AppxPackage {}
        Mock -ModuleName AppRemover Remove-AppxPackage {}

        $apps = @(
            [PSCustomObject]@{ name = 'Microsoft.BingNews'; category = 'Bloatware'; risk = 'Safe' },
            [PSCustomObject]@{ name = 'Microsoft.VCLibs.140.00'; category = 'Dependency'; risk = 'Safe' }
        )

        Remove-DebloatApps -Apps $apps -Mode 'Live' -DryRun

        Should -Invoke -ModuleName AppRemover Remove-AppxProvisionedPackage -Times 0
        Should -Invoke -ModuleName AppRemover Remove-AppxPackage -Times 0
    }

    It 'matches wildcard patterns while still skipping protected packages' {
        Mock -ModuleName AppRemover Get-AppxProvisionedPackage {
            @(
                [PSCustomObject]@{ DisplayName = 'Microsoft.XboxGamingOverlay' },
                [PSCustomObject]@{ DisplayName = 'Microsoft.XboxIdentityProvider' }
            )
        }
        Mock -ModuleName AppRemover Remove-AppxProvisionedPackage {}
        Mock -ModuleName AppRemover Get-AppxPackage {
            @(
                [PSCustomObject]@{ Name = 'Microsoft.XboxGamingOverlay' },
                [PSCustomObject]@{ Name = 'Microsoft.XboxIdentityProvider' }
            )
        }
        Mock -ModuleName AppRemover Remove-AppxPackage {}

        $apps = @(
            [PSCustomObject]@{ name = 'Microsoft.Xbox*'; category = 'Xbox'; risk = 'Moderate' }
        )

        Remove-DebloatApps -Apps $apps -Mode 'Live'

        Should -Invoke -ModuleName AppRemover Remove-AppxProvisionedPackage -Times 1 -Exactly
        Should -Invoke -ModuleName AppRemover Remove-AppxPackage -Times 1 -Exactly
    }
}

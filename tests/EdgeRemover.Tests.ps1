BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $root 'modules/Logger.psm1') -Force
    Import-Module (Join-Path $root 'modules/EdgeRemover.psm1') -Force
}

Describe 'EdgeRemover' {
    It 'identifies WebView2 components and excludes Edge Stable' {
        Test-IsWebViewComponent -Name 'MicrosoftEdgeWebView2' | Should -BeTrue
        Test-IsWebViewComponent -Name 'Microsoft.Win32WebViewHost' | Should -BeTrue
        Test-IsWebViewComponent -Name 'Microsoft.MicrosoftEdge.WebView2' | Should -BeTrue
        Test-IsWebViewComponent -Name 'Microsoft.MicrosoftEdge.Stable' | Should -BeFalse
    }

    It 'never kills processes, invokes setup.exe, writes registry, or deletes directories in Live DryRun mode' {
        Mock -ModuleName EdgeRemover Stop-Process {}
        Mock -ModuleName EdgeRemover taskkill.exe {}
        Mock -ModuleName EdgeRemover Set-ItemProperty {}
        Mock -ModuleName EdgeRemover New-Item {}
        Mock -ModuleName EdgeRemover Start-Process {}
        Mock -ModuleName EdgeRemover Remove-AppxProvisionedPackage {}
        Mock -ModuleName EdgeRemover Remove-AppxPackage {}
        Mock -ModuleName EdgeRemover Remove-Item {}

        Remove-MicrosoftEdge -Mode 'Live' -DryRun

        Should -Invoke -ModuleName EdgeRemover Stop-Process -Times 0
        Should -Invoke -ModuleName EdgeRemover taskkill.exe -Times 0
        Should -Invoke -ModuleName EdgeRemover Set-ItemProperty -Times 0
        Should -Invoke -ModuleName EdgeRemover New-Item -Times 0
        Should -Invoke -ModuleName EdgeRemover Start-Process -Times 0
        Should -Invoke -ModuleName EdgeRemover Remove-AppxProvisionedPackage -Times 0
        Should -Invoke -ModuleName EdgeRemover Remove-AppxPackage -Times 0
        Should -Invoke -ModuleName EdgeRemover Remove-Item -Times 0
    }

    It 'never removes packages or directories in Offline DryRun mode' {
        Mock -ModuleName EdgeRemover Remove-AppxProvisionedPackage {}
        Mock -ModuleName EdgeRemover Remove-Item {}

        Remove-MicrosoftEdge -Mode 'Offline' -MountPath '/tmp/fake-wim-mount' -DryRun

        Should -Invoke -ModuleName EdgeRemover Remove-AppxProvisionedPackage -Times 0
        Should -Invoke -ModuleName EdgeRemover Remove-Item -Times 0
    }

    It 'strictly excludes WebView2 packages during Live Appx removal' {
        Mock -ModuleName EdgeRemover Get-AppxProvisionedPackage {
            @(
                [PSCustomObject]@{ DisplayName = 'Microsoft.MicrosoftEdge.Stable' },
                [PSCustomObject]@{ DisplayName = 'Microsoft.MicrosoftEdge.Stable.WebView2' },
                [PSCustomObject]@{ DisplayName = 'Microsoft.Win32WebViewHost' }
            )
        }
        Mock -ModuleName EdgeRemover Remove-AppxProvisionedPackage {}
        Mock -ModuleName EdgeRemover Get-AppxPackage {
            @(
                [PSCustomObject]@{ Name = 'Microsoft.MicrosoftEdge.Stable' },
                [PSCustomObject]@{ Name = 'MicrosoftEdgeWebView2' }
            )
        }
        Mock -ModuleName EdgeRemover Remove-AppxPackage {}

        Remove-EdgeAppxPackages -Mode 'Live'

        Should -Invoke -ModuleName EdgeRemover Remove-AppxProvisionedPackage -Times 1 -Exactly
        Should -Invoke -ModuleName EdgeRemover Remove-AppxPackage -Times 1 -Exactly
    }

    It 'preserves standalone msedgewebview2.exe runtime processes when stopping Edge' {
        Mock -ModuleName EdgeRemover Get-Process {
            param($Name)
            switch ($Name) {
                'msedge' { return @([PSCustomObject]@{ Id = 101; Name = 'msedge'; Path = 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe' }) }
                'MicrosoftEdgeUpdate' { return @() }
                'msedgewebview2' { return @([PSCustomObject]@{ Id = 202; Name = 'msedgewebview2'; Path = 'C:\Program Files (x86)\Microsoft\EdgeWebView\Application\msedgewebview2.exe' }) }
            }
        }
        Mock -ModuleName EdgeRemover Stop-Process {}
        Mock -ModuleName EdgeRemover taskkill.exe {}

        Stop-EdgeProcesses

        Should -Invoke -ModuleName EdgeRemover Stop-Process -Times 1 -Exactly
    }

    It 'removes offline Edge folders while strictly preserving EdgeWebView' {
        Mock -ModuleName EdgeRemover Get-AppxProvisionedPackage { @() }

        $mountDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-edge-wim-$(Get-Random)"
        $msDir = Join-Path $mountDir 'Program Files (x86)\Microsoft'
        $edgeDir = Join-Path $msDir 'Edge'
        $edgeCoreDir = Join-Path $msDir 'EdgeCore'
        $edgeUpdateDir = Join-Path $msDir 'EdgeUpdate'
        $webViewDir = Join-Path $msDir 'EdgeWebView'

        New-Item -ItemType Directory -Path $edgeDir, $edgeCoreDir, $edgeUpdateDir, $webViewDir -Force | Out-Null

        try {
            Remove-MicrosoftEdge -Mode 'Offline' -MountPath $mountDir

            Test-Path -Path $edgeDir | Should -BeFalse
            Test-Path -Path $edgeCoreDir | Should -BeFalse
            Test-Path -Path $edgeUpdateDir | Should -BeFalse
            Test-Path -Path $webViewDir | Should -BeTrue
        }
        finally {
            Remove-Item -Path $mountDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

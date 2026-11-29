$script:ProtectedPackages = @(
    'Microsoft.VCLibs*',
    'Microsoft.UI.Xaml*',
    'Microsoft.NET.Native*',
    'Microsoft.DesktopAppInstaller',
    'Microsoft.WindowsStore',
    'Microsoft.StorePurchaseApp',
    'Microsoft.WebpImageExtension',
    'Microsoft.HEIFImageExtension',
    'Microsoft.VP9VideoExtensions',
    'Microsoft.Win32WebViewHost*',
    'MicrosoftEdgeWebView2*',
    'Microsoft.SecHealthUI*',
    'Microsoft.XboxIdentityProvider*',
    'Microsoft.WindowsTerminal*'
)

function Test-ProtectedPackage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$PackageName
    )

    foreach ($pattern in $script:ProtectedPackages) {
        if ($PackageName -like $pattern) {
            return $true
        }
    }
    return $false
}

function Remove-DebloatApps {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Apps,

        [ValidateSet('Live', 'Offline')]
        [string]$Mode = 'Live',

        [string]$MountPath,

        [switch]$DryRun
    )

    if ($Mode -eq 'Offline' -and [string]::IsNullOrWhiteSpace($MountPath)) {
        throw "MountPath is required when Mode is 'Offline'."
    }

    foreach ($app in $Apps) {
        $appName = $app.name
        if (Test-ProtectedPackage -PackageName $appName) {
            Write-DebloatLog -Level 'WARN' -Message "Skipping protected dependency package: $appName"
            continue
        }

        if ($DryRun) {
            if ($Mode -eq 'Live') {
                Write-DebloatLog -Level 'DRY-RUN' -Message "Would remove provisioned and AllUsers Appx package: $appName"
            }
            else {
                Write-DebloatLog -Level 'DRY-RUN' -Message "Would remove offline provisioned Appx package from '$MountPath': $appName"
            }
            continue
        }

        try {
            if ($Mode -eq 'Live') {
                $prov = Get-AppxProvisionedPackage -Online | Where-Object { $_.DisplayName -like $appName }
                foreach ($pkg in @($prov)) {
                    if (-not $pkg) { continue }
                    if (Test-ProtectedPackage -PackageName $pkg.DisplayName) {
                        Write-Log -Level 'WARN' -Module 'AppRemover' -Target $pkg.DisplayName -Message "Skipping protected provisioned package matched by wildcard: $($pkg.DisplayName)"
                        continue
                    }
                    $pkg | Remove-AppxProvisionedPackage -Online -ErrorAction Stop | Out-Null
                    Write-Log -Level 'INFO' -Module 'AppRemover' -Target $pkg.DisplayName -Message "Removed provisioned package: $($pkg.DisplayName)"
                }

                $installed = Get-AppxPackage -AllUsers | Where-Object { $_.Name -like $appName }
                foreach ($pkg in @($installed)) {
                    if (-not $pkg) { continue }
                    if (Test-ProtectedPackage -PackageName $pkg.Name) {
                        Write-Log -Level 'WARN' -Module 'AppRemover' -Target $pkg.Name -Message "Skipping protected installed package matched by wildcard: $($pkg.Name)"
                        continue
                    }
                    $pkg | Remove-AppxPackage -AllUsers -ErrorAction Stop | Out-Null
                    Write-Log -Level 'INFO' -Module 'AppRemover' -Target $pkg.Name -Message "Removed AllUsers package: $($pkg.Name)"
                }
            }
            else {
                $prov = Get-AppxProvisionedPackage -Path $MountPath | Where-Object { $_.DisplayName -like $appName }
                foreach ($pkg in @($prov)) {
                    if (-not $pkg) { continue }
                    if (Test-ProtectedPackage -PackageName $pkg.DisplayName) {
                        Write-Log -Level 'WARN' -Module 'AppRemover' -Target $pkg.DisplayName -Message "Skipping protected offline provisioned package matched by wildcard: $($pkg.DisplayName)"
                        continue
                    }
                    $pkg | Remove-AppxProvisionedPackage -Path $MountPath -ErrorAction Stop | Out-Null
                    Write-Log -Level 'INFO' -Module 'AppRemover' -Target $pkg.DisplayName -Message "Removed offline provisioned package: $($pkg.DisplayName)"
                }
            }
        }
        catch {
            Write-Log -Level 'ERROR' -Module 'AppRemover' -Target $appName -Message "Failed removing package '$appName': $($_.Exception.Message)" -ErrorRecord $_
        }
    }
}

Export-ModuleMember -Function Test-ProtectedPackage, Remove-DebloatApps

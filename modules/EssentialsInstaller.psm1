function Install-Essentials {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Items,

        [switch]$DryRun
    )

    if ($Items.Count -eq 0) {
        Write-Log -Level 'INFO' -Module 'EssentialsInstaller' -Target 'winget' -Message 'No essential apps selected to install.'
        return
    }

    if (-not $DryRun) {
        $wingetCmd = Get-Command -Name 'winget.exe' -ErrorAction SilentlyContinue
        if (-not $wingetCmd) {
            Write-Log -Level 'WARN' -Module 'EssentialsInstaller' -Target 'winget.exe' -Message 'winget.exe not found on this system; skipping essentials installation.'
            return
        }
    }

    foreach ($item in $Items) {
        $pkgId = $item.id
        if ($DryRun) {
            Write-Log -Level 'DRY-RUN' -Module 'EssentialsInstaller' -Target $pkgId -Message "Would run: winget.exe install --id $pkgId -e --accept-package-agreements --accept-source-agreements --silent"
            continue
        }

        try {
            Write-Log -Level 'INFO' -Module 'EssentialsInstaller' -Target $pkgId -Message "Installing '$($item.name)' ($pkgId) via winget..."
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                & winget.exe install --id $pkgId -e --accept-package-agreements --accept-source-agreements --silent | Out-Null
                $exitCode = $LASTEXITCODE
            }
            finally {
                $ErrorActionPreference = $prevEap
            }

            if ($exitCode -eq 0) {
                Write-Log -Level 'INFO' -Module 'EssentialsInstaller' -Target $pkgId -Message "Successfully installed '$($item.name)' ($pkgId)."
            }
            else {
                Write-Log -Level 'WARN' -Module 'EssentialsInstaller' -Target $pkgId -Message "winget exited with code $exitCode for '$pkgId' (may already be installed)."
            }
        }
        catch {
            Write-Log -Level 'ERROR' -Module 'EssentialsInstaller' -Target $pkgId -Message "Failed installing '$pkgId': $($_.Exception.Message)" -ErrorRecord $_
        }
    }
}

Export-ModuleMember -Function Install-Essentials

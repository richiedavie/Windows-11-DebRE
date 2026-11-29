function ConvertTo-RegExeType {
    [CmdletBinding()]
    param([string]$Type)
    switch ($Type) {
        'DWord'        { return 'REG_DWORD' }
        'QWord'        { return 'REG_QWORD' }
        'String'       { return 'REG_SZ' }
        'ExpandString' { return 'REG_EXPAND_SZ' }
        'MultiString'  { return 'REG_MULTI_SZ' }
        'Binary'       { return 'REG_BINARY' }
        default        { return $Type }
    }
}

function ConvertFrom-RegExeType {
    [CmdletBinding()]
    param([string]$RegType)
    switch ($RegType) {
        'REG_DWORD'     { return 'DWord' }
        'REG_QWORD'     { return 'QWord' }
        'REG_SZ'        { return 'String' }
        'REG_EXPAND_SZ' { return 'ExpandString' }
        'REG_MULTI_SZ'  { return 'MultiString' }
        'REG_BINARY'    { return 'Binary' }
        default         { return 'String' }
    }
}

function Resolve-RegistryKeyPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('HKLM', 'HKCU')]
        [string]$Hive,

        [Parameter(Mandatory)]
        [string]$Subkey,

        [ValidateSet('Live', 'Offline')]
        [string]$Mode = 'Live',

        [string]$ControlSet = 'ControlSet001'
    )

    if ($Mode -eq 'Live') {
        return @{
            RegExePath = "$Hive\$Subkey"
            PsPath     = "${Hive}:\$Subkey"
        }
    }

    if ($Hive -eq 'HKCU') {
        return @{
            RegExePath = "HKU\OFFLINE_DEFAULT\$Subkey"
            PsPath     = "Registry::HKEY_USERS\OFFLINE_DEFAULT\$Subkey"
        }
    }

    if ($Subkey -match '^SOFTWARE\\(.*)$') {
        $rest = $Matches[1]
        return @{
            RegExePath = "HKLM\OFFLINE_SOFTWARE\$rest"
            PsPath     = "HKLM:\OFFLINE_SOFTWARE\$rest"
        }
    }
    elseif ($Subkey -match '^SYSTEM\\CurrentControlSet\\(.*)$') {
        $rest = $Matches[1]
        return @{
            RegExePath = "HKLM\OFFLINE_SYSTEM\$ControlSet\$rest"
            PsPath     = "HKLM:\OFFLINE_SYSTEM\$ControlSet\$rest"
        }
    }
    else {
        throw "Unsupported offline HKLM subkey: $Subkey"
    }
}

function Get-RegExeValueState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$RegExePath,

        [Parameter(Mandatory)]
        [string]$ValueName
    )

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & reg.exe query $RegExePath 2>$null | Out-Null
        $keyExisted = ($LASTEXITCODE -eq 0)
        if (-not $keyExisted) {
            return @{
                keyExisted    = $false
                valueExisted  = $false
                originalType  = $null
                originalValue = $null
            }
        }

        if ($ValueName -eq '(Default)') {
            $valOutput = & reg.exe query $RegExePath /ve 2>$null
        }
        else {
            $valOutput = & reg.exe query $RegExePath /v $ValueName 2>$null
        }
    }
    finally {
        $ErrorActionPreference = $prevEap
    }
    if ($LASTEXITCODE -ne 0 -or -not $valOutput) {
        return @{
            keyExisted    = $true
            valueExisted  = $false
            originalType  = $null
            originalValue = $null
        }
    }

    foreach ($line in $valOutput) {
        if ($line -match "^\s*$([regex]::Escape($ValueName))\s+(REG_\w+)\s+(.*)$") {
            $regType = $Matches[1]
            $rawVal = $Matches[2].Trim()
            if ($ValueName -eq '(Default)' -and $rawVal -eq '(value not set)') {
                break
            }
            $parsedVal = if ($regType -eq 'REG_DWORD' -and $rawVal -match '^0x([0-9a-fA-F]+)$') {
                [Convert]::ToInt32($Matches[1], 16)
            }
            else {
                $rawVal
            }
            return @{
                keyExisted    = $true
                valueExisted  = $true
                originalType  = (ConvertFrom-RegExeType -RegType $regType)
                originalValue = $parsedVal
            }
        }
    }

    return @{
        keyExisted    = $true
        valueExisted  = $false
        originalType  = $null
        originalValue = $null
    }
}

function Invoke-RegistryTweaks {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Tweaks,

        [Parameter(Mandatory)]
        [string]$BackupDir,

        [ValidateSet('Live', 'Offline')]
        [string]$Mode = 'Live',

        [string]$ControlSet = 'ControlSet001',

        [switch]$DryRun
    )

    $regBackupDir = Join-Path $BackupDir 'reg'
    $manifest = @()

    if (-not $DryRun -and -not (Test-Path -Path $regBackupDir)) {
        New-Item -ItemType Directory -Path $regBackupDir -Force | Out-Null
    }

    foreach ($tweak in $Tweaks) {
        $resolved = Resolve-RegistryKeyPath -Hive $tweak.hive -Subkey $tweak.subkey -Mode $Mode -ControlSet $ControlSet
        $regFile = Join-Path $regBackupDir "$($tweak.id).reg"

        if ($DryRun) {
            Write-DebloatLog -Level 'DRY-RUN' -Message "Would export '$($resolved.RegExePath)' to '$regFile' and set '$($tweak.name)' = $($tweak.value) ($($tweak.type))"
            continue
        }

        try {
            if ($Mode -eq 'Offline') {
                $state = Get-RegExeValueState -RegExePath $resolved.RegExePath -ValueName $tweak.name
                if ($state.keyExisted) {
                    $prevEap = $ErrorActionPreference
                    $ErrorActionPreference = 'Continue'
                    try { & reg.exe export $resolved.RegExePath $regFile /y 2>$null | Out-Null } finally { $ErrorActionPreference = $prevEap }
                }
                $regType = ConvertTo-RegExeType -Type $tweak.type
                if ($tweak.name -eq '(Default)') {
                    & reg.exe add $resolved.RegExePath /ve /t $regType /d "$($tweak.value)" /f | Out-Null
                }
                else {
                    & reg.exe add $resolved.RegExePath /v $tweak.name /t $regType /d "$($tweak.value)" /f | Out-Null
                }
                if ($LASTEXITCODE -ne 0) {
                    throw "Failed to set offline registry value '$($resolved.RegExePath)\$($tweak.name)'"
                }
            }
            else {
                $keyExisted = Test-Path -Path $resolved.PsPath
                $valueExisted = $false
                $originalType = $null
                $originalValue = $null
                $lookupName = if ($tweak.name -eq '(Default)') { '' } else { $tweak.name }

                if ($keyExisted) {
                    & reg.exe export $resolved.RegExePath $regFile /y | Out-Null
                    if ($LASTEXITCODE -ne 0) {
                        throw "Failed to export registry backup for '$($tweak.id)' from '$($resolved.RegExePath)'"
                    }
                    $keyObj = Get-Item -Path $resolved.PsPath -ErrorAction SilentlyContinue
                    if ($keyObj -and ($keyObj.GetValueNames() -contains $lookupName)) {
                        $valueExisted = $true
                        $originalValue = $keyObj.GetValue($lookupName, $null, 'DoNotExpandEnvironmentNames')
                        $originalType = $keyObj.GetValueKind($lookupName).ToString()
                    }
                }
                else {
                    New-Item -Path $resolved.PsPath -Force | Out-Null
                }

                Set-ItemProperty -Path $resolved.PsPath -Name $tweak.name -Value $tweak.value -Type $tweak.type -Force -ErrorAction Stop
                $state = @{
                    keyExisted    = $keyExisted
                    valueExisted  = $valueExisted
                    originalType  = $originalType
                    originalValue = $originalValue
                }
            }

            Write-Log -Level 'INFO' -Module 'RegistryTweaker' -Target $tweak.id -Message "Applied tweak '$($tweak.id)': $($resolved.RegExePath)\$($tweak.name) = $($tweak.value)"

            $manifest += [PSCustomObject]@{
                id            = $tweak.id
                mode          = $Mode
                resolvedKey   = $resolved.RegExePath
                psPath        = $resolved.PsPath
                valueName     = $tweak.name
                keyExisted    = $state.keyExisted
                valueExisted  = $state.valueExisted
                originalType  = $state.originalType
                originalValue = $state.originalValue
                regFile       = if ($state.keyExisted) { $regFile } else { $null }
            }
        }
        catch {
            Write-Log -Level 'ERROR' -Module 'RegistryTweaker' -Target $tweak.id -Message "Failed applying tweak '$($tweak.id)': $($_.Exception.Message)" -ErrorRecord $_
        }
    }

    if (-not $DryRun) {
        $manifestPath = Join-Path $BackupDir 'manifest.json'
        $manifest | ConvertTo-Json -Depth 5 | Set-Content -Path $manifestPath -Encoding UTF8
    }
}

function Restore-RegistryTweak {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$BackupDir,

        [string]$TweakId,

        [switch]$DryRun
    )

    $manifestPath = Join-Path $BackupDir 'manifest.json'
    if (-not (Test-Path -Path $manifestPath -PathType Leaf)) {
        throw "Rollback manifest not found: $manifestPath"
    }

    $entries = @(Get-Content -Path $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json)
    if ($TweakId) {
        $entries = @($entries | Where-Object { $_.id -eq $TweakId })
        if ($entries.Count -eq 0) {
            throw "Tweak ID '$TweakId' not found in '$manifestPath'"
        }
    }

    foreach ($entry in $entries) {
        if ($DryRun) {
            Write-DebloatLog -Level 'DRY-RUN' -Message "Would rollback registry tweak '$($entry.id)' ($($entry.resolvedKey)\$($entry.valueName))"
            continue
        }

        try {
            if ($entry.mode -eq 'Offline') {
                if ($entry.valueExisted) {
                    $regType = ConvertTo-RegExeType -Type $entry.originalType
                    if ($entry.valueName -eq '(Default)') {
                        & reg.exe add $entry.resolvedKey /ve /t $regType /d "$($entry.originalValue)" /f | Out-Null
                    }
                    else {
                        & reg.exe add $entry.resolvedKey /v $entry.valueName /t $regType /d "$($entry.originalValue)" /f | Out-Null
                    }
                }
                else {
                    $prevEap = $ErrorActionPreference
                    $ErrorActionPreference = 'Continue'
                    try {
                        if ($entry.valueName -eq '(Default)') {
                            & reg.exe delete $entry.resolvedKey /ve /f 2>$null | Out-Null
                        }
                        else {
                            & reg.exe delete $entry.resolvedKey /v $entry.valueName /f 2>$null | Out-Null
                        }
                        if (-not $entry.keyExisted) {
                            $remaining = & reg.exe query $entry.resolvedKey 2>$null
                            $hasChildren = ($remaining | Where-Object { $_ -match 'REG_' -or $_ -match '^HK' -and $_ -ne $entry.resolvedKey }).Count -gt 0
                            if (-not $hasChildren) {
                                & reg.exe delete $entry.resolvedKey /f 2>$null | Out-Null
                            }
                        }
                    }
                    finally {
                        $ErrorActionPreference = $prevEap
                    }
                }
            }
            else {
                if ($entry.valueExisted) {
                    if (-not (Test-Path -Path $entry.psPath)) {
                        New-Item -Path $entry.psPath -Force | Out-Null
                    }
                    Set-ItemProperty -Path $entry.psPath -Name $entry.valueName -Value $entry.originalValue -Type $entry.originalType -Force -ErrorAction Stop
                }
                else {
                    if (Test-Path -Path $entry.psPath) {
                        Remove-ItemProperty -Path $entry.psPath -Name $entry.valueName -Force -ErrorAction SilentlyContinue
                        if (-not $entry.keyExisted) {
                            $keyObj = Get-Item -Path $entry.psPath -ErrorAction SilentlyContinue
                            if ($keyObj -and $keyObj.ValueCount -eq 0 -and $keyObj.SubKeyCount -eq 0) {
                                Remove-Item -Path $entry.psPath -Force -ErrorAction SilentlyContinue
                            }
                        }
                    }
                }
            }

            Write-Log -Level 'INFO' -Module 'RegistryTweaker' -Target $entry.id -Message "Rolled back value '$($entry.valueName)' for tweak '$($entry.id)'."
        }
        catch {
            Write-Log -Level 'ERROR' -Module 'RegistryTweaker' -Target $entry.id -Message "Failed rolling back tweak '$($entry.id)': $($_.Exception.Message)" -ErrorRecord $_
        }
    }
}

Export-ModuleMember -Function Resolve-RegistryKeyPath, Invoke-RegistryTweaks, Restore-RegistryTweak

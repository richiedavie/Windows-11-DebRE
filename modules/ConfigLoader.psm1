$script:ValidRisks = @('Safe', 'Moderate', 'Aggressive')

function Read-ValidatedJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$RootProperty,

        [Parameter(Mandatory)]
        [string[]]$RequiredFields,

        [switch]$SkipRiskCheck
    )

    if (-not (Test-Path -Path $Path -PathType Leaf)) {
        throw "Configuration file not found: $Path"
    }

    $raw = Get-Content -Path $Path -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "Configuration file is empty: $Path"
    }

    try {
        $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Invalid JSON in configuration file '$Path': $($_.Exception.Message)"
    }

    $items = $parsed.$RootProperty
    if ($null -eq $items) {
        throw "Missing root property '$RootProperty' in '$Path'"
    }

    foreach ($item in $items) {
        foreach ($field in $RequiredFields) {
            if ($null -eq $item.$field) {
                throw "Missing required field '$field' in '$Path' entry."
            }
            if ($field -ne 'value' -and $item.$field -is [string] -and [string]::IsNullOrWhiteSpace($item.$field)) {
                throw "Missing required field '$field' in '$Path' entry."
            }
        }
        if (-not $SkipRiskCheck -and $item.risk -notin $script:ValidRisks) {
            throw "Invalid risk '$($item.risk)' in '$Path'. Expected one of: $($script:ValidRisks -join ', ')."
        }
    }

    return @($items)
}

function Select-ByPreset {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Items,

        [ValidateSet('Safe', 'Balanced', 'Aggressive', 'All')]
        [string]$Preset = 'Balanced'
    )

    $allowedRisks = switch ($Preset) {
        'Safe'       { @('Safe') }
        'Balanced'   { @('Safe', 'Moderate') }
        'Aggressive' { @('Safe', 'Moderate', 'Aggressive') }
        'All'        { @('Safe', 'Moderate', 'Aggressive') }
    }

    return @($Items | Where-Object { $_.risk -in $allowedRisks })
}

function Get-AppConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )
    return Read-ValidatedJson -Path $Path -RootProperty 'apps' -RequiredFields @('name', 'category', 'risk')
}

function Get-TweakConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )
    $tweaks = Read-ValidatedJson -Path $Path -RootProperty 'tweaks' -RequiredFields @('id', 'hive', 'subkey', 'name', 'type', 'value', 'risk')
    foreach ($tweak in $tweaks) {
        if ($tweak.hive -notin @('HKLM', 'HKCU')) {
            throw "Invalid hive '$($tweak.hive)' for tweak '$($tweak.id)'. Expected 'HKLM' or 'HKCU'."
        }
    }
    return $tweaks
}

function Get-ServiceConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )
    return Read-ValidatedJson -Path $Path -RootProperty 'services' -RequiredFields @('name', 'targetStartType', 'offlineStartValue', 'risk')
}

function Get-TaskConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )
    return Read-ValidatedJson -Path $Path -RootProperty 'tasks' -RequiredFields @('taskPath', 'taskName', 'risk')
}

function Get-EssentialConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )
    return Read-ValidatedJson -Path $Path -RootProperty 'essentials' -RequiredFields @('id', 'name', 'category') -SkipRiskCheck
}

Export-ModuleMember -Function Get-AppConfig, Get-TweakConfig, Get-ServiceConfig, Get-TaskConfig, Get-EssentialConfig, Select-ByPreset

if ($IsLinux -or $IsMacOS) {
    $windowsCommands = @(
        'Get-AppxPackage',
        'Remove-AppxPackage',
        'Get-AppxProvisionedPackage',
        'Remove-AppxProvisionedPackage',
        'Mount-WindowsImage',
        'Dismount-WindowsImage',
        'Get-Service',
        'Set-Service',
        'Stop-Service',
        'Start-Service',
        'Checkpoint-Computer',
        'Get-ScheduledTask',
        'Unregister-ScheduledTask',
        'reg.exe',
        'taskkill.exe',
        'sc.exe',
        'takeown.exe',
        'icacls.exe'
    )

    foreach ($cmd in $windowsCommands) {
        if (-not (Get-Command -Name $cmd -ErrorAction SilentlyContinue)) {
            Set-Item -Path "Function:global:$cmd" -Value {
                param()
                $global:LASTEXITCODE = 0
            }
        }
    }
}

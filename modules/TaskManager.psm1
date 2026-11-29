function Disable-DebloatTasks {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Tasks,

        [Parameter(Mandatory)]
        [string]$BackupDir,

        [ValidateSet('Live', 'Offline')]
        [string]$Mode = 'Live',

        [switch]$DryRun
    )

    if ($DryRun) {
        foreach ($task in $Tasks) {
            Write-Log -Level 'DRY-RUN' -Module 'TaskManager' -Target "$($task.taskPath)$($task.taskName)" -Message "Would backup state and disable scheduled task ($Mode): $($task.taskPath)$($task.taskName)"
        }
        return
    }

    if ($Mode -eq 'Offline') {
        Write-Log -Level 'INFO' -Module 'TaskManager' -Target 'Offline' -Message "Scheduled task disabling applies in Live mode (skipping $($Tasks.Count) task(s) in Offline WIM mode to preserve TaskCache integrity)."
        return
    }

    if (-not (Test-Path -Path $BackupDir)) {
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    }

    $taskBackup = @()

    foreach ($task in $Tasks) {
        $fullName = "$($task.taskPath)$($task.taskName)"
        try {
            $existing = Get-ScheduledTask -TaskPath $task.taskPath -TaskName $task.taskName -ErrorAction SilentlyContinue
            if (-not $existing) {
                Write-Log -Level 'WARN' -Module 'TaskManager' -Target $fullName -Message "Scheduled task not found: $fullName"
                continue
            }

            $origState = $existing.State.ToString()
            $taskBackup += [PSCustomObject]@{
                taskPath = $task.taskPath
                taskName = $task.taskName
                state    = $origState
            }

            if ($origState -ne 'Disabled') {
                Disable-ScheduledTask -TaskPath $task.taskPath -TaskName $task.taskName -ErrorAction Stop | Out-Null
                Write-Log -Level 'INFO' -Module 'TaskManager' -Target $fullName -Message "Disabled scheduled task: $fullName"
            }
            else {
                Write-Log -Level 'INFO' -Module 'TaskManager' -Target $fullName -Message "Scheduled task already disabled: $fullName"
            }
        }
        catch {
            Write-Log -Level 'ERROR' -Module 'TaskManager' -Target $fullName -Message "Failed disabling scheduled task '$fullName': $($_.Exception.Message)" -ErrorRecord $_
        }
    }

    $backupFile = Join-Path $BackupDir 'tasks.json'
    $taskBackup | ConvertTo-Json -Depth 4 | Set-Content -Path $backupFile -Encoding UTF8
    Write-Log -Level 'INFO' -Module 'TaskManager' -Target $backupFile -Message "Saved scheduled task backup to '$backupFile'"
}

function Restore-TaskState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$BackupDir,

        [switch]$DryRun
    )

    $backupFile = Join-Path $BackupDir 'tasks.json'
    if (-not (Test-Path -Path $backupFile -PathType Leaf)) {
        Write-Log -Level 'WARN' -Module 'TaskManager' -Target $backupFile -Message "No scheduled task backup found at '$backupFile'; skipping task restore."
        return
    }

    $entries = @(Get-Content -Path $backupFile -Raw -Encoding UTF8 | ConvertFrom-Json)
    foreach ($entry in $entries) {
        $fullName = "$($entry.taskPath)$($entry.taskName)"
        if ($DryRun) {
            Write-Log -Level 'DRY-RUN' -Module 'TaskManager' -Target $fullName -Message "Would restore scheduled task '$fullName' to state '$($entry.state)'"
            continue
        }

        try {
            if ($entry.state -ne 'Disabled') {
                Enable-ScheduledTask -TaskPath $entry.taskPath -TaskName $entry.taskName -ErrorAction Stop | Out-Null
                Write-Log -Level 'INFO' -Module 'TaskManager' -Target $fullName -Message "Re-enabled scheduled task: $fullName"
            }
        }
        catch {
            Write-Log -Level 'ERROR' -Module 'TaskManager' -Target $fullName -Message "Failed restoring scheduled task '$fullName': $($_.Exception.Message)" -ErrorRecord $_
        }
    }
}

Export-ModuleMember -Function Disable-DebloatTasks, Restore-TaskState

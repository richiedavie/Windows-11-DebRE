BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $root 'modules/Logger.psm1') -Force -DisableNameChecking
    Import-Module (Join-Path $root 'modules/TaskManager.psm1') -Force -DisableNameChecking
}

Describe 'TaskManager' {
    It 'does not disable scheduled tasks or create backups in DryRun mode' {
        Mock -ModuleName TaskManager Disable-ScheduledTask {}
        Mock -ModuleName TaskManager New-Item {}

        $tasks = @(
            [PSCustomObject]@{
                taskPath = '\Microsoft\Windows\Application Experience\'
                taskName = 'Microsoft Compatibility Appraiser'
                risk     = 'Safe'
            }
        )

        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-task-dry-$(Get-Random)"
        Disable-DebloatTasks -Tasks $tasks -BackupDir $tmpDir -Mode 'Live' -DryRun

        Should -Invoke -ModuleName TaskManager Disable-ScheduledTask -Times 0
        Test-Path -Path $tmpDir | Should -BeFalse
    }

    It 'backs up task state to tasks.json and disables active tasks in Live mode' {
        Mock -ModuleName TaskManager Get-ScheduledTask {
            [PSCustomObject]@{ State = 'Ready' }
        }
        Mock -ModuleName TaskManager Disable-ScheduledTask {}

        $tasks = @(
            [PSCustomObject]@{
                taskPath = '\Microsoft\Windows\Customer Experience Improvement Program\'
                taskName = 'Consolidator'
                risk     = 'Safe'
            }
        )

        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-task-live-$(Get-Random)"
        try {
            Disable-DebloatTasks -Tasks $tasks -BackupDir $tmpDir -Mode 'Live'

            Should -Invoke -ModuleName TaskManager Disable-ScheduledTask -Times 1 -Exactly
            $backupFile = Join-Path $tmpDir 'tasks.json'
            Test-Path -Path $backupFile | Should -BeTrue

            $saved = Get-Content -Path $backupFile -Raw | ConvertFrom-Json
            $saved.state | Should -Be 'Ready'
        }
        finally {
            Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'restores previously active scheduled tasks from tasks.json' {
        Mock -ModuleName TaskManager Enable-ScheduledTask {}

        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-task-rb-$(Get-Random)"
        New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null

        try {
            @(
                [PSCustomObject]@{ taskPath = '\Microsoft\Windows\Autochk\'; taskName = 'Proxy'; state = 'Ready' },
                [PSCustomObject]@{ taskPath = '\Microsoft\Windows\Maps\'; taskName = 'MapsToastTask'; state = 'Disabled' }
            ) | ConvertTo-Json | Set-Content -Path (Join-Path $tmpDir 'tasks.json') -Encoding UTF8

            Restore-TaskState -BackupDir $tmpDir

            Should -Invoke -ModuleName TaskManager Enable-ScheduledTask -Times 1 -Exactly
        }
        finally {
            Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

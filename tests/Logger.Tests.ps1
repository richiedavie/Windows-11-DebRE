BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $root 'modules/Logger.psm1') -Force -DisableNameChecking
}

Describe 'Logger' {
    It 'writes debloat.log and structured JSON lines to errors.jsonl on ERROR' {
        $tmpLogDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-log-test-$(Get-Random)"
        try {
            $paths = Initialize-Logger -LogDir $tmpLogDir

            Write-Log -Level 'INFO' -Module 'TestMod' -Target 'Init' -Message 'Started test'
            Write-Log -Level 'WARN' -Module 'TestMod' -Target 'Check' -Message 'Minor warning'

            $capturedError = $null
            try {
                throw [System.InvalidOperationException]::new('Simulated registry failure')
            }
            catch {
                $capturedError = $_
            }

            Write-Log -Level 'ERROR' -Module 'RegistryTweaker' -Target 'disable-telemetry' -Message 'Failed applying tweak' -ErrorRecord $capturedError

            Test-Path -Path $paths.LogFilePath | Should -BeTrue
            Test-Path -Path $paths.ErrorsJsonlPath | Should -BeTrue

            $logContent = Get-Content -Path $paths.LogFilePath -Raw
            $logContent | Should -Match '\[INFO\] Started test'
            $logContent | Should -Match '\[WARN\] Minor warning'
            $logContent | Should -Match '\[ERROR\] Failed applying tweak'

            $jsonLines = @(Get-Content -Path $paths.ErrorsJsonlPath)
            $jsonLines.Count | Should -Be 1

            $parsed = $jsonLines[0] | ConvertFrom-Json
            $parsed.level | Should -Be 'ERROR'
            $parsed.module | Should -Be 'RegistryTweaker'
            $parsed.target | Should -Be 'disable-telemetry'
            $parsed.message | Should -Be 'Failed applying tweak'
            $parsed.exceptionType | Should -Be 'System.InvalidOperationException'
            $parsed.scriptStackTrace | Should -Not -BeNullOrEmpty
            $parsed.powershellVersion | Should -Not -BeNullOrEmpty

            $stats = Get-LogStats
            $stats.SuccessCount | Should -Be 1
            $stats.WarnCount | Should -Be 1
            $stats.ErrorCount | Should -Be 1
        }
        finally {
            Remove-Item -Path $tmpLogDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'writes a valid crash-report.json with mode, preset, and stack trace details' {
        $tmpLogDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-crash-test-$(Get-Random)"
        try {
            Initialize-Logger -LogDir $tmpLogDir | Out-Null

            $fatalErr = $null
            try {
                $inner = [System.UnauthorizedAccessException]::new('Access denied to WIM')
                $outer = [System.InvalidOperationException]::new('Mount failed', $inner)
                throw $outer
            }
            catch {
                $fatalErr = $_
            }

            $reportPath = Write-CrashReport -ErrorRecord $fatalErr -Mode 'Offline' -Preset 'Aggressive' -Arguments @{ WimPath = 'install.wim'; ImageIndex = 1 }
            Test-Path -Path $reportPath | Should -BeTrue

            $report = Get-Content -Path $reportPath -Raw | ConvertFrom-Json
            $report.mode | Should -Be 'Offline'
            $report.preset | Should -Be 'Aggressive'
            $report.exceptionType | Should -Be 'System.InvalidOperationException'
            $report.message | Should -Be 'Mount failed'
            $report.innerExceptions.Count | Should -Be 1
            $report.innerExceptions[0].type | Should -Be 'System.UnauthorizedAccessException'
            $report.scriptStackTrace | Should -Not -BeNullOrEmpty
            $report.arguments.WimPath | Should -Be 'install.wim'
        }
        finally {
            Remove-Item -Path $tmpLogDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'streams log lines into a synchronized queue via Set-LogSink' {
        $tmpLogDir = Join-Path ([System.IO.Path]::GetTempPath()) "debloat-sink-test-$(Get-Random)"
        $q = [System.Collections.Queue]::Synchronized((New-Object System.Collections.Queue))
        try {
            Initialize-Logger -LogDir $tmpLogDir | Out-Null
            Set-LogSink -Queue $q
            Write-Log -Level 'INFO' -Module 'EdgeRemover' -Message 'Streaming check'

            $q.Count | Should -Be 1
            $item = $q.Dequeue()
            $item.Line | Should -Match '\[EdgeRemover\] Streaming check'
        }
        finally {
            Set-LogSink -Queue $null
            Remove-Item -Path $tmpLogDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

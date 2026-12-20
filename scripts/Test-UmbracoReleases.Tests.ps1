BeforeAll {
    $script = Join-Path $PSScriptRoot 'Test-UmbracoReleases.ps1'
    $reportScript = Join-Path $PSScriptRoot 'Submit-UmbracoReleaseResults.ps1'
}

Describe 'Testing a package on Umbraco releases' {
    BeforeEach {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $summary = Join-Path $folder 'tests.json'
    }

    It 'passes each release whose command exits with 0 and records the test counts' {
        $command = 'Write-Output "  total: 3"; Write-Output "  succeeded: 3"; Write-Output "release $env:UMBRACO_RELEASE"'
        pwsh -NoProfile -File $script -Releases '17.8.2,18.3.2' -Command $command -ArtifactsPath $folder -SummaryPath $summary | Out-Null
        $LASTEXITCODE | Should -Be 0
        $records = Get-Content $summary -Raw | ConvertFrom-Json
        $records.Release | Should -Be @('17.8.2', '18.3.2')
        $records.Result | Should -Be @('passed', 'passed')
        $records[0].Tests | Should -Be 'total: 3, succeeded: 3'
        Get-Content (Join-Path $folder '18.3.2/test.log') | Should -Contain 'release 18.3.2'
    }

    It 'fails a release whose command exits with another code, lists its failed tests, and exits with 1' {
        $command = 'if ($env:UMBRACO_RELEASE -eq "18.3.2") { Write-Output "failed Site_starts (2s 10ms)"; cmd /c exit 2 }'
        if (-not $IsWindows) { $command = $command.Replace('cmd /c exit 2', 'sh -c "exit 2"') }
        pwsh -NoProfile -File $script -Releases '17.8.2,18.3.2' -Command $command -ArtifactsPath $folder -SummaryPath $summary | Out-Null
        $LASTEXITCODE | Should -Be 1
        $records = Get-Content $summary -Raw | ConvertFrom-Json
        $records.Result | Should -Be @('passed', 'failed')
        $records[1].Failures | Should -Be @('Site_starts')
    }

    It 'fails a release whose command throws' {
        pwsh -NoProfile -File $script -Releases '18.3.2' -Command 'throw "no build"' -ArtifactsPath $folder -SummaryPath $summary | Out-Null
        $LASTEXITCODE | Should -Be 1
        (Get-Content $summary -Raw | ConvertFrom-Json).Failures | Should -BeLike 'The test command exited with*'
    }

    It 'reads the failed tests from output that holds colour codes' {
        # A test platform colours its output on a CI runner, so write the codes straight to the process's output.
        $command = '[Console]::Out.WriteLine("$([char]27)[31mfailed Site_starts$([char]27)[m (1s 5ms)"); $global:LASTEXITCODE = 2'
        pwsh -NoProfile -File $script -Releases '18.3.2' -Command $command -ArtifactsPath $folder -SummaryPath $summary | Out-Null
        $LASTEXITCODE | Should -Be 1
        Get-Content -LiteralPath (Join-Path $folder '18.3.2/test.log') -Raw | Should -Match "$([char]27)\[" -Because 'the log must hold the codes'
        (Get-Content $summary -Raw | ConvertFrom-Json).Failures | Should -Be @('Site_starts')
    }

    It 'writes a summary that the report of the results reads' {
        $command = 'if ($env:UMBRACO_RELEASE -eq "18.3.2") { Write-Output "  failed: 1"; Write-Output "failed Site_starts (2s 10ms)"; $global:LASTEXITCODE = 2 }'
        pwsh -NoProfile -File $script -Releases '17.8.2,18.3.2' -Command $command -ArtifactsPath $folder -SummaryPath $summary | Out-Null
        $output = pwsh -NoProfile -File $reportScript -Releases '17.8.2,18.3.2' -Summaries $summary -DryRun
        $LASTEXITCODE | Should -Be 1
        $output | Should -Contain 'Passed: 17.8.2'
        $output | Should -Contain 'Failed: 18.3.2'
        ($output -join "`n") | Should -BeLike '*Would open the issue "Umbraco 18.3.2 fails the tests"*| 18.3.2 | tests: failed: 1 | failed |*- tests: Site_starts*'
    }

    It 'writes a summary named by a relative path under the current folder, wherever the process started' {
        # The script runs in the test's own process here, whose working folder stays where Pester was started.
        New-Item -ItemType Directory -Path $folder | Out-Null
        [Environment]::CurrentDirectory | Should -Not -Be $folder
        $name = [guid]::NewGuid().ToString('N')
        Push-Location $folder
        try { & $script -Releases '18.3.2' -Command 'exit 0' -ArtifactsPath 'logs' -SummaryPath "$name/tests.json" 6>&1 | Out-Null }
        finally { Pop-Location }
        $LASTEXITCODE | Should -Be 0
        (Get-Content -LiteralPath (Join-Path $folder "$name/tests.json") -Raw | ConvertFrom-Json).Result | Should -Be 'passed'
        Join-Path $folder 'logs/18.3.2/test.log' | Should -Exist
        Join-Path ([Environment]::CurrentDirectory) $name | Should -Not -Exist
    }

    It 'refuses a value that is not a release number' {
        { & $script -Releases '18.3' -Command 'exit 0' -ArtifactsPath $folder -SummaryPath $summary } | Should -Throw '*not a release number*'
    }
}

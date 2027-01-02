BeforeAll {
    $script = Join-Path $PSScriptRoot 'Submit-UmbracoReleaseResults.ps1'
    $addScript = Join-Path $PSScriptRoot 'Add-UmbracoRelease.ps1'
    $startScript = Join-Path $PSScriptRoot 'Start-PendingRelease.ps1'
    $realGit = (Get-Command git -CommandType Application | Select-Object -First 1).Source
    <#
    .SYNOPSIS
    Runs the real git with the given arguments, discards its output, and throws when git fails.
    #>
    function Invoke-Git {
        & $realGit @args 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Git failed: $args" }
    }
    <#
    .SYNOPSIS
    Stands in for the GitHub CLI, so that no test reaches GitHub. Adds each call to $ghCalls, as its arguments, as one
    line of text and with the text of the file after --body-file, then prints the output and sets the exit code of the
    first entry in $ghAnswers whose Call pattern the line matches. A call with no entry prints nothing and succeeds.
    #>
    function gh {
        $arguments = @($args | ForEach-Object { ($_ -is [array]) ? ($_ -join ',') : "$_" })
        $text = $arguments -join ' '
        $file = [array]::IndexOf($arguments, '--body-file')
        $body = $file -ge 0 ? (Get-Content -LiteralPath ($arguments[$file + 1]) -Raw) : ''
        $ghCalls.Add([pscustomobject]@{ Arguments = $arguments; Text = $text; Body = $body })
        $answer = $ghAnswers | Where-Object { $text -like $_.Call } | Select-Object -First 1
        $global:LASTEXITCODE = $answer ? [int] $answer.ExitCode : 0
        if ($answer -and $null -ne $answer.Output) { $answer.Output }
    }
    <#
    .SYNOPSIS
    Stands in for git, so that no test pushes or pulls. Adds each call to $gitCalls as one line of text. A push or a
    pull runs nothing and sets the next exit code in $gitExitCodes, or 0 when none is left. Every other command goes to
    the real git, in the fixture repository.
    #>
    function git {
        $gitCalls.Add("$args")
        if ($args[0] -in 'push', 'pull') {
            $global:LASTEXITCODE = $gitExitCodes.Count -gt 0 ? $gitExitCodes.Dequeue() : 0
            return
        }
        & $realGit @args
    }
    <#
    .SYNOPSIS
    Runs the script in the fixture repository without -DryRun, with the stand-ins as its GitHub CLI and its git, and
    returns what it printed as one string. The script's exit code is in $LASTEXITCODE afterwards.
    #>
    function Invoke-Report([hashtable] $arguments) {
        "$((Get-Command gh).CommandType)" | Should -Be 'Function' -Because 'a test must not reach GitHub'
        "$((Get-Command git).CommandType)" | Should -Be 'Function' -Because 'a test must not push'
        (& $script -Summaries $summary -RunUrl 'https://example.test/run/1' -Repository $fixture @arguments 6>&1) -join "`n"
    }
    <#
    .SYNOPSIS
    Returns the message of the newest commit in the fixture repository, without the line breaks at its end.
    #>
    function Get-CommitMessage {
        ((& $realGit log -1 --format=%B) -join "`n").Trim()
    }
}

Describe 'Reporting the results of new Umbraco releases' {
    It 'passes a release only when every summary passed it, and exits with 1 when one failed' {
        $quick = Join-Path $TestDrive 'quick.json'
        $browser = Join-Path $TestDrive 'browser.json'
        Set-Content -LiteralPath $quick '[{"Release":"18.3.2","Result":"passed","Tests":"total: 150","Failures":[]},{"Release":"17.8.2","Result":"passed","Tests":"total: 148","Failures":[]}]'
        Set-Content -LiteralPath $browser '[{"Release":"18.3.2","Result":"passed","Tests":"passed: full","Failures":[]},{"Release":"17.8.2","Result":"failed","Tests":"failed: full","Failures":["full: Patched_features_work_under_a_nested_https_path"]}]'
        $output = pwsh -NoProfile -File $script -Releases '18.3.2,17.8.2' -Summaries "$quick,$browser" -DryRun
        $LASTEXITCODE | Should -Be 1
        $output | Should -Contain 'Passed: 18.3.2'
        $output | Should -Contain 'Failed: 17.8.2'
        ($output -join "`n") | Should -BeLike '*Would open the issue "Umbraco 17.8.2 fails the tests"*full: Patched_features_work_under_a_nested_https_path*'
        ($output -join "`n") | Should -BeLike '*Would add Umbraco 18.3.2 unless listed already, commit to main and record them for the weekly release.*'
    }

    It 'fails every release when a summary is missing, as when its tests never ran' {
        $quick = Join-Path $TestDrive 'quick-only.json'
        Set-Content -LiteralPath $quick '[{"Release":"18.3.2","Result":"passed","Tests":"total: 150","Failures":[]}]'
        $output = pwsh -NoProfile -File $script -Releases '18.3.2' -Summaries "$quick,$(Join-Path $TestDrive 'browser-missing.json')" -DryRun
        $LASTEXITCODE | Should -Be 1
        $output | Should -Contain 'Failed: 18.3.2'
        ($output -join "`n") | Should -BeLike '*The browser-missing tests did not run.*'
    }

    It 'exits with 0 when every release passed' {
        $quick = Join-Path $TestDrive 'all-quick.json'
        Set-Content -LiteralPath $quick '[{"Release":"18.3.2","Result":"passed","Tests":"total: 150","Failures":[]}]'
        $output = pwsh -NoProfile -File $script -Releases '18.3.2' -Summaries $quick -DryRun
        $LASTEXITCODE | Should -Be 0
        $output | Should -Contain 'Passed: 18.3.2'
    }

    It 'fails a release that a summary does not mention' {
        $quick = Join-Path $TestDrive 'one-release.json'
        Set-Content -LiteralPath $quick '[{"Release":"18.3.2","Result":"passed","Tests":"total: 150","Failures":[]}]'
        $output = pwsh -NoProfile -File $script -Releases '18.3.2,17.8.2' -Summaries $quick -DryRun
        $LASTEXITCODE | Should -Be 1
        $output | Should -Contain 'Passed: 18.3.2'
        $output | Should -Contain 'Failed: 17.8.2'
    }

    It 'joins the summaries of the jobs that each tested one release, and names the one whose tests never ran' {
        $folder = Join-Path $TestDrive 'jobs'
        foreach ($release in '18.3.2', '18.4.0') {
            New-Item -ItemType Directory -Path "$folder/umbraco-release-results-1-$release" -Force | Out-Null
            Set-Content -LiteralPath "$folder/umbraco-release-results-1-$release/tests.json" "[{""Release"":""$release"",""Result"":""passed"",""Tests"":""total: 150"",""Failures"":[]}]"
        }
        $output = pwsh -NoProfile -File $script -Releases '18.3.2,18.4.0,17.8.2' -Summaries "$folder/tests.json" -DryRun
        $LASTEXITCODE | Should -Be 1
        $output | Should -Contain 'Passed: 18.3.2, 18.4.0'
        $output | Should -Contain 'Failed: 17.8.2'
        ($output -join "`n") | Should -BeLike '*Would open the issue "Umbraco 17.8.2 fails the tests"*The tests tests did not run.*'
    }

    It 'fails a release that has a failed result beside a passed one in the same summary' {
        $quick = Join-Path $TestDrive 'two-results.json'
        Set-Content -LiteralPath $quick ('[{"Release":"18.3.2","Result":"passed","Tests":"total: 150","Failures":[]},' +
            '{"Release":"18.3.2","Result":"failed","Tests":"failed: full","Failures":["full: Site_starts"]}]')
        $output = pwsh -NoProfile -File $script -Releases '18.3.2' -Summaries $quick -DryRun
        $LASTEXITCODE | Should -Be 1
        $output | Should -Contain 'Failed: 18.3.2'
        ($output -join "`n") | Should -BeLike '*Would open the issue "Umbraco 18.3.2 fails the tests"*- two-results: full: Site_starts*'
    }

    It 'fails a release that one summary passes twice and another does not mention' {
        $quick = Join-Path $TestDrive 'twice.json'
        $browser = Join-Path $TestDrive 'other-release.json'
        Set-Content -LiteralPath $quick ('[{"Release":"18.3.2","Result":"passed","Tests":"total: 150","Failures":[]},' +
            '{"Release":"18.3.2","Result":"passed","Tests":"total: 150","Failures":[]}]')
        Set-Content -LiteralPath $browser '[{"Release":"17.8.2","Result":"passed","Tests":"passed: full","Failures":[]}]'
        $output = pwsh -NoProfile -File $script -Releases '18.3.2' -Summaries "$quick,$browser" -DryRun
        $LASTEXITCODE | Should -Be 1
        $output | Should -Contain 'Failed: 18.3.2'
    }

    It 'passes a release whose results in a summary all passed, when the summary holds more than one' {
        $quick = Join-Path $TestDrive 'two-passes.json'
        Set-Content -LiteralPath $quick ('[{"Release":"18.3.2","Result":"passed","Tests":"passed: full","Failures":[]},' +
            '{"Release":"18.3.2","Result":"passed","Tests":"passed: iis","Failures":[]}]')
        $output = pwsh -NoProfile -File $script -Releases '18.3.2' -Summaries $quick -DryRun
        $LASTEXITCODE | Should -Be 0
        $output | Should -Contain 'Passed: 18.3.2'
    }

    It 'fails every release when the summaries name no file: <Given>' -TestCases @(
        @{ Given = 'a blank'; Summaries = ' ' }
        @{ Given = 'a comma'; Summaries = ',' }
    ) {
        param($Given, $Summaries)
        $output = pwsh -NoProfile -File $script -Releases '18.3.2,17.8.2' -Summaries $Summaries -DryRun
        $LASTEXITCODE | Should -Be 1
        $output | Should -Contain 'Failed: 18.3.2, 17.8.2'
        ($output -join "`n") | Should -Not -BeLike '*Would add Umbraco*'
    }
}

Describe 'Committing the Umbraco releases that passed and reporting those that failed' {
    BeforeEach {
        $fixture = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $fixture -Force | Out-Null
        Set-Content -LiteralPath "$fixture/Directory.Build.props" ('<Project><PropertyGroup><UmbracoReleases>17.8.1;18.3.1</UmbracoReleases>' +
            '<UmbracoMinimumVersion>17.8.1</UmbracoMinimumVersion><UmbracoMaximumVersion>18.3.1</UmbracoMaximumVersion>' +
            '<UmbracoVersion>18.3.1</UmbracoVersion></PropertyGroup></Project>')
        Set-Content -LiteralPath "$fixture/README.md" 'Umbraco <!-- umbraco-releases 18 -->18.3.1<!-- /umbraco-releases -->'
        Push-Location $fixture
        Invoke-Git init -b main
        Invoke-Git config user.name 'Release fixture'
        Invoke-Git config user.email 'fixture@example.test'
        Invoke-Git config commit.gpgsign false
        Invoke-Git config tag.gpgSign false
        Invoke-Git add .
        Invoke-Git commit -m 'First commit'
        Invoke-Git tag v18.3.1.1
        $summary = Join-Path $TestDrive 'tests.json'
        $ghCalls = [Collections.Generic.List[object]]::new()
        $ghAnswers = @(@{ Call = 'issue list *'; Output = '[]' })
        $gitCalls = [Collections.Generic.List[string]]::new()
        $gitExitCodes = [Collections.Generic.Queue[int]]::new()
    }

    AfterEach { Pop-Location }

    It 'commits the releases that passed, with the lines the weekly release reads' {
        Set-Content -LiteralPath $summary ('[{"Release":"18.3.2","Result":"passed","Tests":"total: 150","Failures":[]},' +
            '{"Release":"18.4.0","Result":"passed","Tests":"total: 150","Failures":[]},' +
            '{"Release":"17.8.2","Result":"failed","Tests":"total: 148, failed: 1","Failures":["Site_starts"]}]')
        # The tests run with every tested release listed, the one that failed too. The commit must not keep that edit.
        & $addScript -Releases '18.3.2,18.4.0,17.8.2' -Repository $fixture | Out-Null

        $output = Invoke-Report @{ Releases = '18.3.2,18.4.0,17.8.2' }
        $LASTEXITCODE | Should -Be 1
        $output | Should -BeLike "*Committed Umbraco 18.3.2, 18.4.0 to main.*Passed: 18.3.2, 18.4.0`nFailed: 17.8.2"

        @($gitCalls | Where-Object { $_ -like 'push *' -or $_ -like 'pull *' }) | Should -Be @('push origin HEAD:main')
        & $realGit status --porcelain | Should -BeNullOrEmpty
        & $realGit log -1 --format=%an | Should -Be 'github-actions[bot]'
        Get-CommitMessage | Should -BeExactly ("Add Umbraco 18.3.2, 18.4.0`n`nThe tests passed on 18.3.2, 18.4.0. https://example.test/run/1`n`n" +
            "Release-Bump: minor`nRelease-Note: Adds Umbraco 18.3.2, 18.4.0, which passed the tests in [the test run](https://example.test/run/1).")
        $properties = ([xml] (Get-Content -LiteralPath "$fixture/Directory.Build.props" -Raw)).Project.PropertyGroup
        $properties.UmbracoReleases | Should -Be '17.8.1;18.3.1;18.3.2;18.4.0'
        $properties.UmbracoMaximumVersion | Should -Be '18.4.0'
        Get-Content -LiteralPath "$fixture/README.md" -Raw | Should -BeLike '*<!-- umbraco-releases 18 -->18.3.1 to 18.4.0<!-- /umbraco-releases -->*'

        (& $startScript -DryRun -Repository $fixture 6>&1) -join "`n" |
            Should -BeLike '*Would run: gh workflow run release.yml --ref main -f notes=Adds Umbraco 18.3.2, 18.4.0, which passed the tests in `[the test run`](https://example.test/run/1). -f bump=minor'
    }

    It 'records a patch when no added release starts an Umbraco minor version' {
        Set-Content -LiteralPath $summary '[{"Release":"18.3.2","Result":"passed","Tests":"total: 150","Failures":[]}]'
        Invoke-Report @{ Releases = '18.3.2' } | Out-Null
        $LASTEXITCODE | Should -Be 0
        Get-CommitMessage | Should -BeExactly ("Add Umbraco 18.3.2`n`nThe tests passed on 18.3.2. https://example.test/run/1`n`n" +
            "Release-Bump: patch`nRelease-Note: Adds Umbraco 18.3.2, which passed the tests in [the test run](https://example.test/run/1).")
        $ghCalls.Count | Should -Be 1
        $ghCalls[0].Text | Should -BeLike 'label create umbraco-release *'
    }

    It 'commits nothing when the releases that passed are listed already' {
        Set-Content -LiteralPath $summary '[{"Release":"18.3.1","Result":"passed","Tests":"total: 150","Failures":[]}]'
        $before = & $realGit rev-parse HEAD
        $output = Invoke-Report @{ Releases = '18.3.1' }
        $LASTEXITCODE | Should -Be 0
        $output | Should -BeLike '*Umbraco 18.3.1 is listed already*'
        & $realGit rev-parse HEAD | Should -Be $before
        @($gitCalls | Where-Object { $_ -notlike 'checkout *' }) | Should -BeNullOrEmpty
    }

    It 'replays the commit once on the branch it was given when the push is refused' {
        Set-Content -LiteralPath $summary '[{"Release":"18.3.2","Result":"passed","Tests":"total: 150","Failures":[]}]'
        $gitExitCodes.Enqueue(1)
        $output = Invoke-Report @{ Releases = '18.3.2'; Branch = 'support' }
        $LASTEXITCODE | Should -Be 0
        @($gitCalls | Select-Object -Last 3) | Should -Be @('push origin HEAD:support', 'pull --rebase origin support', 'push origin HEAD:support')
        $output | Should -BeLike '*Committed Umbraco 18.3.2 to support.*'
    }

    It 'stops when the push is refused again after the replay' {
        Set-Content -LiteralPath $summary '[{"Release":"18.3.2","Result":"passed","Tests":"total: 150","Failures":[]}]'
        foreach ($exitCode in 1, 0, 1) { $gitExitCodes.Enqueue($exitCode) }
        { Invoke-Report @{ Releases = '18.3.2' } } | Should -Throw '*git push failed*'
        @($gitCalls | Where-Object { $_ -like 'push *' }).Count | Should -Be 2
    }

    It 'opens a labelled issue for a release that failed, with its results, and commits nothing' {
        Set-Content -LiteralPath $summary '[{"Release":"17.8.2","Result":"failed","Tests":"total: 148, failed: 1","Failures":["Site_starts"]}]'
        Invoke-Report @{ Releases = '17.8.2' } | Out-Null
        $LASTEXITCODE | Should -Be 1
        $gitCalls.Count | Should -Be 0
        $ghCalls.Count | Should -Be 3
        $ghCalls[0].Text | Should -BeLike 'label create umbraco-release *'
        $ghCalls[1].Text | Should -Be 'issue list --state open --search Umbraco 17.8.2 fails the tests in:title --json number,title'
        $create = $ghCalls[2]
        $create.Arguments[0..3] | Should -Be @('issue', 'create', '--title', 'Umbraco 17.8.2 fails the tests')
        $create.Arguments[-2..-1] | Should -Be @('--label', 'umbraco-release')
        $create.Body | Should -BeLike '*| 17.8.2 | tests: total: 148, failed: 1 | failed |*- tests: Site_starts*(https://example.test/run/1)*'
    }

    It 'comments on the open issue with exactly the same title instead of opening another' {
        Set-Content -LiteralPath $summary '[{"Release":"17.8.2","Result":"failed","Tests":"total: 148, failed: 1","Failures":["Site_starts"]}]'
        $ghAnswers = @(@{ Call = 'issue list *'
                Output = '[{"number":31,"title":"Umbraco 17.8.2 fails the tests on Linux"},{"number":30,"title":"Umbraco 17.8.2 fails the tests"}]' })
        Invoke-Report @{ Releases = '17.8.2' } | Out-Null
        $LASTEXITCODE | Should -Be 1
        $ghCalls.Count | Should -Be 3
        $ghCalls[2].Arguments[0..3] | Should -Be @('issue', 'comment', '30', '--body-file')
        $ghCalls[2].Body | Should -BeLike '*- tests: Site_starts*'
    }

    It 'opens an issue when the title of an open issue only starts with the same words' {
        Set-Content -LiteralPath $summary '[{"Release":"17.8.2","Result":"failed","Tests":"total: 148, failed: 1","Failures":["Site_starts"]}]'
        $ghAnswers = @(@{ Call = 'issue list *'; Output = '[{"number":31,"title":"Umbraco 17.8.2 fails the tests on Linux"}]' })
        Invoke-Report @{ Releases = '17.8.2' } | Out-Null
        $ghCalls.Count | Should -Be 3
        $ghCalls[2].Arguments[0..3] | Should -Be @('issue', 'create', '--title', 'Umbraco 17.8.2 fails the tests')
    }
}

BeforeAll {
    $script = Join-Path $PSScriptRoot 'Publish-GitHubRelease.ps1'
    <#
    .SYNOPSIS
    Stands in for the GitHub CLI, so that no test reaches GitHub. Adds each call to $ghCalls, as its arguments and as
    one line of text, then prints the output and sets the exit code of the first entry in $ghAnswers whose Call pattern
    the line matches. A call with no entry prints nothing and succeeds.
    #>
    function gh {
        $arguments = @($args | ForEach-Object { ($_ -is [array]) ? ($_ -join ',') : "$_" })
        $text = $arguments -join ' '
        $ghCalls.Add([pscustomobject]@{ Arguments = $arguments; Text = $text })
        $answer = $ghAnswers | Where-Object { $text -like $_.Call } | Select-Object -First 1
        $global:LASTEXITCODE = $answer ? [int] $answer.ExitCode : 0
        if ($answer -and $null -ne $answer.Output) { $answer.Output }
    }
    <#
    .SYNOPSIS
    Runs the script on the packages folder without -DryRun, with the stand-in as its GitHub CLI.
    #>
    function Invoke-Publish([hashtable] $arguments) {
        "$((Get-Command gh).CommandType)" | Should -Be 'Function' -Because 'a test must not reach GitHub'
        & $script -Packages $packages @arguments 6>&1 | Out-Null
    }
}

Describe 'Publishing GitHub releases' {
    BeforeAll {
        # The script reads GITHUB_REPOSITORY and sets GH_REPO for the rest of the session, so keep both to put them back.
        $environment = @{ GITHUB_REPOSITORY = $env:GITHUB_REPOSITORY; GH_REPO = $env:GH_REPO }
        $env:GITHUB_REPOSITORY = 'auroris/Example'
    }

    AfterAll {
        $env:GITHUB_REPOSITORY = $environment.GITHUB_REPOSITORY
        $env:GH_REPO = $environment.GH_REPO
    }

    BeforeEach {
        $packages = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $packages | Out-Null
        foreach ($name in 'Example.1.2.3.nupkg', 'Example.1.2.3.snupkg', 'Example.Extra.1.2.3.nupkg', 'Example.18.3.2.1.nupkg', 'Example.17.8.2.1.nupkg', 'Example.2.0.0-rc.1.nupkg') {
            Set-Content -LiteralPath (Join-Path $packages $name) 'package'
        }
        Set-Content -LiteralPath (Join-Path $packages 'SHA256SUMS.txt') 'sums'
        $env:GH_REPO = $null
        $ghCalls = [Collections.Generic.List[object]]::new()
        $ghAnswers = @()
    }

    It 'creates one release with every package of the version, the assets, the notes and the latest mark' {
        $output = (& $script -Versions '1.2.3' -Packages $packages -Assets (Join-Path $packages '*.txt') -Notes 'Fixes sign-in.' -DryRun 6>&1) -join "`n"
        $output | Should -BeLike '*gh release create v1.2.3 *Example.1.2.3.nupkg*Example.1.2.3.snupkg*Example.Extra.1.2.3.nupkg*SHA256SUMS.txt --verify-tag --title 1.2.3 --notes Fixes sign-in. --latest'
        $output | Should -Not -BeLike '*18.3.2.1*'
    }

    It 'marks a version with a suffix as a prerelease' {
        $output = (& $script -Versions '2.0.0-rc.1' -Packages $packages -DryRun 6>&1) -join "`n"
        $output | Should -BeLike '*gh release create v2.0.0-rc.1 *--prerelease'
        $output | Should -Not -BeLike '*--latest*'
    }

    It 'points each further version of an Umbraco-numbered package to the first' {
        $output = @(& $script -Versions '18.3.2.1,17.8.2.1' -Packages $packages -DryRun 6>&1)
        $output[0] | Should -BeLike '*gh release create v18.3.2.1 *Example.18.3.2.1.nupkg --verify-tag --title 18.3.2.1 --notes  --latest'
        $output[1] | Should -BeLike '*gh release create v17.8.2.1 *Example.17.8.2.1.nupkg --verify-tag --title 17.8.2.1 --notes The same package as `[18.3.2.1`](https://github.com/auroris/Example/releases/tag/v18.3.2.1)*Umbraco 17*--latest=false'
    }

    It 'stops when a version has no package' {
        { & $script -Versions '9.9.9' -Packages $packages -DryRun } | Should -Throw '*No package for 9.9.9*'
    }

    It 'releases the assets alone when an application ships no package' {
        $output = (& $script -Versions '9.9.9' -Packages (Join-Path $packages 'none') -Assets (Join-Path $packages '*.txt') -DryRun 6>&1) -join "`n"
        $output | Should -BeLike '*gh release create v9.9.9 *SHA256SUMS.txt --verify-tag --title 9.9.9 --notes  --latest'
        $output | Should -Not -BeLike '*.nupkg*'
    }

    It 'stops when an asset is missing' {
        { & $script -Versions '1.2.3' -Packages $packages -Assets (Join-Path $packages 'missing.zip') -DryRun } | Should -Throw '*No file matches*'
    }

    It 'names the repository in GITHUB_REPOSITORY to the GitHub CLI, unless GH_REPO names one already' {
        & $script -Versions '1.2.3' -Packages $packages -DryRun 6>&1 | Out-Null
        $env:GH_REPO | Should -Be 'auroris/Example'

        $env:GH_REPO = 'auroris/Other'
        & $script -Versions '1.2.3' -Packages $packages -DryRun 6>&1 | Out-Null
        $env:GH_REPO | Should -Be 'auroris/Other'
    }

    It 'uploads the files again to a release that exists, and creates none' {
        Invoke-Publish @{ Versions = '1.2.3' }
        $files = 'Example.1.2.3.nupkg', 'Example.1.2.3.snupkg', 'Example.Extra.1.2.3.nupkg' | ForEach-Object { Join-Path $packages $_ }
        $ghCalls.Count | Should -Be 2
        $ghCalls[0].Text | Should -Be 'release view v1.2.3 --json id'
        $ghCalls[1].Arguments | Should -Be (@('release', 'upload', 'v1.2.3') + $files + '--clobber')
    }

    It 'marks a new release as the latest only when no newer release is published: <Published>' -TestCases @(
        @{ Published = @('v1.2.2', 'v1.0.0'); Mark = '--latest' }
        @{ Published = @('v1.2.2', 'v9.9.9'); Mark = '--latest=false' }
    ) {
        param($Published, $Mark)
        $ghAnswers = @(
            @{ Call = 'release view *'; ExitCode = 1 }
            @{ Call = 'api *'; Output = $Published }
        )
        Invoke-Publish @{ Versions = '1.2.3' }
        $ghCalls.Count | Should -Be 4
        $ghCalls[2].Text | Should -Be 'api repos/auroris/Example/releases --paginate --jq .[] | select(.draft | not) | .tag_name'
        $create = $ghCalls[3].Arguments
        $create[0..2] | Should -Be @('release', 'create', 'v1.2.3')
        @($create -like '--latest*') | Should -Be @($Mark)
    }

    It 'creates no release when the published releases cannot be read' {
        $ghAnswers = @(
            @{ Call = 'release view *'; ExitCode = 1 }
            @{ Call = 'api *'; ExitCode = 1 }
        )
        { Invoke-Publish @{ Versions = '1.2.3' } } | Should -Throw '*Could not read the GitHub releases*'
        ($ghCalls.Text -join "`n") | Should -Not -BeLike '*release create*'
    }

    It 'lists the commits since the previous release below the notes: <Notes>' -TestCases @(
        @{ Notes = 'Fixes sign-in.'; Expected = "Fixes sign-in.`n`n## Changes`n`n- Check the address`n- Bump Serilog (#12)" }
        @{ Notes = ''; Expected = "## Changes`n`n- Check the address`n- Bump Serilog (#12)" }
    ) {
        param($Notes, $Expected)
        $ghAnswers = @(
            @{ Call = 'release view *'; ExitCode = 1 }
            @{ Call = 'release list *'; Output = 'v1.2.2' }
            @{ Call = 'api repos/auroris/Example/compare/v1.2.2...v1.2.3`?per_page=100 *'; Output = '- Check the address', '- Bump Serilog (#12)' }
        )
        Invoke-Publish @{ Versions = '1.2.3'; Notes = $Notes }
        $create = $ghCalls[-1].Arguments
        $create[$create.IndexOf('--notes') + 1] | Should -BeExactly $Expected
    }

    It 'gives the first release its notes alone' {
        $ghAnswers = @(@{ Call = 'release view *'; ExitCode = 1 })
        Invoke-Publish @{ Versions = '1.2.3'; Notes = 'The first release.' }
        $create = $ghCalls[-1].Arguments
        $create[$create.IndexOf('--notes') + 1] | Should -BeExactly 'The first release.'
    }

    It 'creates no release when <What> cannot be read' -TestCases @(
        @{ What = 'the previous release'; Call = 'release list *' }
        @{ What = 'the commits since it'; Call = '*/compare/*' }
    ) {
        param($What, $Call)
        $ghAnswers = @(
            @{ Call = 'release view *'; ExitCode = 1 }
            @{ Call = $Call; ExitCode = 1 }
            @{ Call = 'release list *'; Output = 'v1.2.2' }
        )
        { Invoke-Publish @{ Versions = '1.2.3' } } | Should -Throw '*Could not read the *'
        ($ghCalls.Text -join "`n") | Should -Not -BeLike '*release create*'
    }

    It 'stops at the first release that cannot be created' {
        $ghAnswers = @(
            @{ Call = 'release view *'; ExitCode = 1 }
            @{ Call = 'release create *'; ExitCode = 1 }
        )
        { Invoke-Publish @{ Versions = '18.3.2.1,17.8.2.1' } } | Should -Throw '*gh release create failed for v18.3.2.1*'
        ($ghCalls.Text -join "`n") | Should -Not -BeLike '*v17.8.2.1*'
    }

    It 'finishes the release of an Umbraco-numbered package whose first version an earlier attempt published' {
        $ghAnswers = @(@{ Call = 'release view v17.8.2.1 *'; ExitCode = 1 })
        Invoke-Publish @{ Versions = '18.3.2.1,17.8.2.1' }
        $ghCalls.Count | Should -Be 4
        $ghCalls[1].Arguments | Should -Be @('release', 'upload', 'v18.3.2.1', (Join-Path $packages 'Example.18.3.2.1.nupkg'), '--clobber')
        $create = $ghCalls[3].Arguments
        $create[0..3] | Should -Be @('release', 'create', 'v17.8.2.1', (Join-Path $packages 'Example.17.8.2.1.nupkg'))
        $create[-1] | Should -Be '--latest=false'
    }
}

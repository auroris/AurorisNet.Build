BeforeAll {
    $script = Join-Path $PSScriptRoot 'Start-PendingRelease.ps1'
    $mergeScript = Join-Path $PSScriptRoot 'Merge-DependabotUpdate.ps1'
    <#
    .SYNOPSIS
    Runs git with the given arguments, discards its output, and throws when git fails.
    #>
    function Invoke-Git {
        & git @args 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Git failed: $args" }
    }
    <#
    .SYNOPSIS
    Creates an empty commit in the fixture repository with <subject> and, when given, <body> as its message.
    #>
    function New-Commit([string] $subject, [string] $body = '') {
        if ($body) { Invoke-Git commit --allow-empty -m $subject -m $body } else { Invoke-Git commit --allow-empty -m $subject }
    }
    <#
    .SYNOPSIS
    Runs the script on a dry run in the fixture repository and returns what it printed as one string.
    #>
    function Invoke-Release([hashtable] $arguments = @{}) {
        (& $script -DryRun @arguments 6>&1) -join "`n"
    }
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
    Runs the script in the fixture repository without -DryRun, with the stand-in as its GitHub CLI, and returns what it
    printed as one string.
    #>
    function Invoke-Start([hashtable] $arguments = @{}) {
        "$((Get-Command gh).CommandType)" | Should -Be 'Function' -Because 'a test must not reach GitHub'
        (& $script @arguments 6>&1) -join "`n"
    }
}

Describe 'Starting the weekly release' {
    BeforeEach {
        $fixture = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $fixture -Force | Out-Null
        Push-Location $fixture
        Invoke-Git init -b main
        Invoke-Git config user.name 'Release fixture'
        Invoke-Git config user.email 'fixture@example.test'
        Invoke-Git config commit.gpgsign false
        Invoke-Git config tag.gpgSign false
        New-Commit 'First commit'
        Invoke-Git tag v1.2.3
        $ghCalls = [Collections.Generic.List[object]]::new()
        $ghAnswers = @()
        # The script reports a held release to the run's summary, and no test may write to the summary of the CI run.
        $summary = $env:GITHUB_STEP_SUMMARY
        $env:GITHUB_STEP_SUMMARY = ''
    }

    AfterEach {
        $env:GITHUB_STEP_SUMMARY = $summary
        Pop-Location
    }

    It 'does nothing when no commit since the last release ships an update' {
        New-Commit 'Bump the github-actions group with 2 updates (#4)'
        $output = Invoke-Release
        $output | Should -BeLike '*nothing to publish*'
        $output | Should -Not -BeLike '*workflow run*'
    }

    It 'starts one patch release for one recorded update' {
        New-Commit 'Bump Serilog from 4.3.0 to 4.3.1 (#5)' "Release-Bump: patch`nRelease-Note: Updates Serilog."
        Invoke-Release | Should -BeLike '*Would run: gh workflow run release.yml --ref main -f notes=Updates Serilog. -f bump=patch'
    }

    It 'combines several updates into one release, with the highest bump and every note' {
        New-Commit 'Bump the openiddict group with 3 updates (#6)' "Release-Bump: minor`nRelease-Note: Updates OpenIddict.Server."
        New-Commit 'Fix a typo'
        New-Commit 'Bump Serilog from 4.3.0 to 4.3.1 (#7)' "Release-Bump: patch`nRelease-Note: Updates Serilog."
        $output = Invoke-Release
        ([regex]::Matches($output, 'workflow run')).Count | Should -Be 1
        $output | Should -BeLike "*-f notes=- Updates OpenIddict.Server.`n- Updates Serilog. -f bump=minor"
        $output | Should -BeLike '*Bump the openiddict group with 3 updates (#6)*'
        $output | Should -Not -BeLike '*Fix a typo*'
    }

    It 'reads the lines anywhere in the message, and repeats no note' {
        New-Commit 'Add Umbraco 18.4.0' "The tests passed on 18.4.0.`n`nRelease-Bump: minor`nRelease-Note: Adds Umbraco 18.4.0."
        New-Commit 'Merge the update again' "release-note:   Adds Umbraco 18.4.0.  `n`nCo-authored-by: Someone <someone@example.test>"
        Invoke-Release | Should -BeLike '*-f notes=Adds Umbraco 18.4.0. -f bump=minor'
    }

    It 'leaves out the updates that a release tag already reaches' {
        New-Commit 'Bump Serilog from 4.3.0 to 4.3.1 (#5)' "Release-Bump: minor`nRelease-Note: Updates Serilog."
        Invoke-Git tag v1.3.0
        Invoke-Release | Should -BeLike '*nothing to publish*'

        New-Commit 'Bump Serilog from 4.3.1 to 4.3.2 (#8)' "Release-Bump: patch`nRelease-Note: Updates Serilog again."
        Invoke-Release | Should -BeLike '*-f notes=Updates Serilog again. -f bump=patch'
    }

    It 'counts only release tags, which start with v and a digit' {
        New-Commit 'Bump Serilog from 4.3.0 to 4.3.1 (#5)' "Release-Bump: patch`nRelease-Note: Updates Serilog."
        Invoke-Git tag nightly
        Invoke-Release | Should -BeLike '*workflow run*'
    }

    It 'sends no bump to a package whose version follows the Umbraco release' {
        New-Commit 'Add Umbraco 18.3.3' "Release-Bump: patch`nRelease-Note: Adds Umbraco 18.3.3."
        $output = Invoke-Release @{ Versioning = 'umbraco' }
        $output | Should -BeLike '*gh workflow run release.yml --ref main -f notes=Adds Umbraco 18.3.3.'
        $output | Should -Not -BeLike '*bump=*'
    }

    It 'counts an unknown bump as patch and warns' {
        New-Commit 'Change the defaults' "Release-Bump: major`nRelease-Note: Changes the defaults."
        $output = Invoke-Release
        $output | Should -BeLike '*::warning::*Release-Bump: major*'
        $output | Should -BeLike '*-f bump=patch'
    }

    It 'leaves the first release to a person' {
        Invoke-Git tag -d v1.2.3
        New-Commit 'Bump Serilog from 4.3.0 to 4.3.1 (#5)' "Release-Bump: patch`nRelease-Note: Updates Serilog."
        $output = Invoke-Release
        $output | Should -BeLike '*::notice::The package has no release yet*'
        $output | Should -Not -BeLike '*workflow run*'
    }

    It 'sends no notes for a commit that records only a bump, and reads the bump whatever its case' {
        New-Commit 'Raise the lowest supported version' 'Release-Bump: Minor'
        Invoke-Release | Should -BeLike '*Would run: gh workflow run release.yml --ref main -f bump=minor'
    }

    It 'starts the workflow it is given on the branch it is given' {
        New-Commit 'Bump Serilog from 4.3.0 to 4.3.1 (#5)' "Release-Bump: patch`nRelease-Note: Updates Serilog."
        Invoke-Release @{ ReleaseWorkflow = 'publish.yml'; Branch = 'support' } |
            Should -BeLike '*Would run: gh workflow run publish.yml --ref support -f notes=Updates Serilog. -f bump=patch'
    }

    It 'passes the notes of several updates to the GitHub CLI as one input' {
        New-Commit 'Bump the openiddict group with 3 updates (#6)' "Release-Bump: minor`nRelease-Note: Updates OpenIddict.Server."
        New-Commit 'Bump Serilog from 4.3.0 to 4.3.1 (#7)' "Release-Bump: patch`nRelease-Note: Updates Serilog."
        $output = Invoke-Start
        $ghCalls.Count | Should -Be 1
        $ghCalls[0].Arguments | Should -Be @('workflow', 'run', 'release.yml', '--ref', 'main',
            '-f', "notes=- Updates OpenIddict.Server.`n- Updates Serilog.", '-f', 'bump=minor')
        $output | Should -BeLike '*Started release.yml on main for 2 updates.'
    }

    It 'stops when the GitHub CLI cannot start the release' {
        New-Commit 'Bump Serilog from 4.3.0 to 4.3.1 (#5)' "Release-Bump: patch`nRelease-Note: Updates Serilog."
        $ghAnswers = @(@{ Call = 'workflow run *'; ExitCode = 1 })
        { Invoke-Start } | Should -Throw '*Could not start release.yml*'
        $ghCalls.Count | Should -Be 1
    }

    It 'reads the lines that a merged Dependabot update records' {
        New-Item -ItemType Directory -Path 'src' | Out-Null
        Set-Content -LiteralPath 'src/Package.csproj' '<Project><ItemGroup><PackageReference Include="Serilog" /></ItemGroup></Project>'
        "$((Get-Command gh).CommandType)" | Should -Be 'Function' -Because 'a test must not reach GitHub'
        & $mergeScript -PullRequest 9 -Ecosystem 'nuget' -UpdateType 'version-update:semver-minor' -Dependencies 'Serilog' 6>&1 | Out-Null
        $merge = $ghCalls[0].Arguments
        $merge[0..1] | Should -Be @('pr', 'merge')
        # GitHub makes the body of the squash commit from the --body of the merge.
        $body = $merge[[array]::IndexOf($merge, '--body') + 1]
        New-Commit 'Bump Serilog from 4.3.0 to 4.4.0 (#9)' $body
        Invoke-Release | Should -BeLike '*Would run: gh workflow run release.yml --ref main -f notes=Updates Serilog. -f bump=minor'
    }

    Context 'with a change that no release note describes' {
        BeforeEach {
            New-Item -ItemType Directory -Path 'src', 'docs' | Out-Null
            Set-Content -LiteralPath 'src/Package.csproj' '<Project />'
            Invoke-Git add --all
            Invoke-Git commit -m 'Add the package'
            Invoke-Git tag v1.2.4
            <#
            .SYNOPSIS
            Changes a file and commits it with <subject> and, when given, <body>. Returns the first digits of its hash.
            #>
            function New-FileCommit([string] $path, [string] $subject, [string] $body = '') {
                Add-Content -LiteralPath $path $subject
                Invoke-Git add --all
                New-Commit $subject $body
                (git rev-parse HEAD).Substring(0, 7)
            }
            $update = "Release-Bump: patch`nRelease-Note: Updates Serilog."
        }

        It 'starts nothing, lists the commits and fails' {
            $code = New-FileCommit 'src/Code.cs' 'Add a data source'
            New-FileCommit 'docs/guide.md' 'Describe the data source' | Out-Null
            New-Commit 'Bump Serilog from 4.3.0 to 4.3.1 (#5)' $update
            $env:GITHUB_STEP_SUMMARY = Join-Path $fixture 'summary.md'
            $output = [Collections.Generic.List[string]]::new()
            { & $script 6>&1 | ForEach-Object { $output.Add("$_") } } | Should -Throw '*The weekly release is held: 1 commit without a release note*'
            $ghCalls.Count | Should -Be 0
            $output = $output -join "`n"
            Get-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Raw | Should -BeLike "*- $code Add a data source (src/Code.cs)*"
            $output | Should -BeLike "*- $code Add a data source (src/Code.cs)*"
            $output | Should -BeLike "*run release.yml by hand on main*Release-Covers: $code`"*"
            $output | Should -BeLike '*::error title=Release held::*'
            $output | Should -Not -BeLike '*Describe the data source*'
        }

        It 'says so on a dry run without failing' {
            New-FileCommit 'src/Code.cs' 'Add a data source' | Out-Null
            New-Commit 'Bump Serilog from 4.3.0 to 4.3.1 (#5)' $update
            $output = Invoke-Release
            $output | Should -BeLike '*::warning title=Release held::1 commit without a release note*'
            $output | Should -Not -BeLike '*Would run*'
        }

        It 'holds nothing when no update asks for a release, and lists what waits' {
            New-FileCommit 'src/Code.cs' 'Add a data source' | Out-Null
            $output = Invoke-Start
            $output | Should -BeLike '*nothing to publish*no release holds them yet*Add a data source*'
            $ghCalls.Count | Should -Be 0
        }

        It 'starts the release when each shipped change has its own note' {
            New-FileCommit 'src/Code.cs' 'Add a data source' "Release-Bump: minor`nRelease-Note: Adds a data source." | Out-Null
            New-Commit 'Bump Serilog from 4.3.0 to 4.3.1 (#5)' $update
            Invoke-Release | Should -BeLike "*-f notes=- Adds a data source.`n- Updates Serilog. -f bump=minor"
        }

        It 'starts the release once a later commit describes the changes and names them' {
            $first = New-FileCommit 'src/Code.cs' 'Add a data source'
            $second = New-FileCommit 'src/More.cs' 'Add another'
            New-Commit 'Bump Serilog from 4.3.0 to 4.3.1 (#5)' $update
            New-Commit 'Describe the first' "Release-Bump: minor`nRelease-Note: Adds a data source.`nRelease-Covers: $first"
            Invoke-Release | Should -BeLike "*- $second Add another*::warning title=Release held::1 commit*"
            New-Commit 'Leave the second out' "Release-Covers: $($second.ToUpperInvariant())"
            Invoke-Release | Should -BeLike "*-f notes=- Updates Serilog.`n- Adds a data source. -f bump=minor"
        }

        It 'starts no release for a commit that only says which changes need no note' {
            $change = New-FileCommit 'src/Code.cs' 'Rename a variable'
            New-Commit 'Leave it out' "Release-Covers: $change"
            $output = Invoke-Release
            $output | Should -BeLike '*nothing to publish*'
            $output | Should -Not -BeLike '*Rename a variable*'
        }

        It 'publishes a commit that asks for a release without a note, and warns' {
            $change = New-FileCommit 'src/Code.cs' 'Add a data source' 'Release-Bump: minor'
            Invoke-Release | Should -BeLike "*::warning::$change has Release-Bump and no Release-Note*-f bump=minor"
        }

        It 'takes the files that ship from its caller' {
            New-FileCommit 'src/Code.cs' 'Add a data source' | Out-Null
            New-Commit 'Bump Serilog from 4.3.0 to 4.3.1 (#5)' $update
            Invoke-Release @{ Shipped = 'scripts/**' } | Should -BeLike '*Would run: gh workflow run release.yml*'
        }
    }
}

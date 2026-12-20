BeforeAll {
    $script = Join-Path $PSScriptRoot 'Merge-DependabotUpdate.ps1'
    $fixture = Join-Path $TestDrive 'repository'
    New-Item -ItemType Directory -Path "$fixture/src/Package", "$fixture/tests/Package.Tests" -Force | Out-Null
    Set-Content -LiteralPath "$fixture/src/Package/Package.csproj" '<Project><ItemGroup><PackageReference Include="OpenIddict.Server" Version="7.9.0" /><PackageReference Include="Serilog" /></ItemGroup></Project>'
    Set-Content -LiteralPath "$fixture/tests/Package.Tests/Package.Tests.csproj" '<Project><ItemGroup><PackageReference Include="xunit.v3" Version="4.0.3" /></ItemGroup></Project>'
    Set-Content -LiteralPath "$fixture/Root.csproj" '<Project><ItemGroup><PackageReference Include="Polly" Version="8.6.0" /></ItemGroup></Project>'
    <#
    .SYNOPSIS
    Runs the script on a dry run in the fixture repository and returns what it printed as one string.
    #>
    function Invoke-Merge([hashtable] $arguments) {
        Push-Location $fixture
        try { (& $script -PullRequest 7 -DryRun @arguments 6>&1) -join "`n" } finally { Pop-Location }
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
    function Invoke-MergeWithStandIn([hashtable] $arguments) {
        "$((Get-Command gh).CommandType)" | Should -Be 'Function' -Because 'a test must not reach GitHub'
        Push-Location $fixture
        try { (& $script -PullRequest 7 @arguments 6>&1) -join "`n" } finally { Pop-Location }
    }
}

Describe 'Merging a Dependabot update' {
    BeforeEach {
        $ghCalls = [Collections.Generic.List[object]]::new()
        $ghAnswers = @()
    }

    It 'merges a shipped patch update and records a patch for the weekly release' {
        $output = Invoke-Merge @{ Ecosystem = 'nuget'; UpdateType = 'version-update:semver-patch'; Dependencies = 'OpenIddict.Server, xunit.v3' }
        $output | Should -BeLike "*gh pr merge 7 --squash --delete-branch --body Release-Bump: patch`nRelease-Note: Updates OpenIddict.Server.*"
    }

    It 'records a minor version for a shipped minor update' {
        Invoke-Merge @{ Ecosystem = 'nuget'; UpdateType = 'version-update:semver-minor'; Dependencies = 'Serilog' } |
            Should -BeLike "*--body Release-Bump: minor`nRelease-Note: Updates Serilog.*"
    }

    It 'merges a test package update with nothing recorded' {
        $output = Invoke-Merge @{ Ecosystem = 'nuget'; UpdateType = 'version-update:semver-minor'; Dependencies = 'xunit.v3' }
        $output | Should -BeLike '*gh pr merge 7*'
        $output | Should -Not -BeLike '*Release-*'
    }

    It 'merges a minor update of workflow actions with nothing recorded' {
        $output = Invoke-Merge @{ Ecosystem = 'github_actions'; UpdateType = 'version-update:semver-minor'; Dependencies = 'actions/checkout' }
        $output | Should -BeLike '*gh pr merge 7*'
        $output | Should -Not -BeLike '*Release-*'
    }

    It 'leaves a major update for review: <Ecosystem>' -TestCases @(
        @{ Ecosystem = 'github_actions'; Dependencies = 'actions/checkout' }
        @{ Ecosystem = 'nuget'; Dependencies = 'Serilog' }
        @{ Ecosystem = 'npm_and_yarn'; Dependencies = 'esbuild' }
    ) {
        param($Ecosystem, $Dependencies)
        $output = Invoke-Merge @{ Ecosystem = $Ecosystem; UpdateType = 'version-update:semver-major'; Dependencies = $Dependencies; NpmShips = $true }
        $output | Should -BeLike '*gh pr comment 7*'
        $output | Should -Not -BeLike '*pr merge*'
    }

    It 'merges an update whose type is not given, and records a shipped one as a patch' {
        # Only the type version-update:semver-major leaves an update for review. An empty type holds nothing back.
        $shipped = Invoke-Merge @{ Ecosystem = 'nuget'; UpdateType = ''; Dependencies = 'OpenIddict.Server' }
        $shipped | Should -BeLike "*gh pr merge 7 --squash --delete-branch --body Release-Bump: patch`nRelease-Note: Updates OpenIddict.Server.*"
        $shipped | Should -Not -BeLike '*pr comment*'

        $other = Invoke-Merge @{ Ecosystem = 'github_actions'; Dependencies = 'actions/checkout' }
        $other | Should -BeLike '*gh pr merge 7 --squash --delete-branch*'
        $other | Should -Not -BeLike '*pr comment*'
        $other | Should -Not -BeLike '*Release-*'
    }

    It 'matches the tested head commit SHA when HeadSha is supplied' {
        $unshipped = Invoke-Merge @{ Ecosystem = 'github_actions'; UpdateType = 'version-update:semver-patch'; Dependencies = 'actions/checkout'; HeadSha = 'abc1234def5678' }
        $unshipped | Should -BeLike '*gh pr merge 7 --squash --delete-branch --match-head-commit abc1234def5678*'

        $shipped = Invoke-Merge @{ Ecosystem = 'nuget'; UpdateType = 'version-update:semver-patch'; Dependencies = 'OpenIddict.Server'; HeadSha = 'abc1234def5678' }
        $shipped | Should -BeLike "*gh pr merge 7 --squash --delete-branch --body Release-Bump: patch`nRelease-Note: Updates OpenIddict.Server. --match-head-commit abc1234def5678*"
    }

    It 'records an npm update only when the package embeds npm files and the update is not development-only' {
        $npm = @{ Ecosystem = 'npm_and_yarn'; UpdateType = 'version-update:semver-minor' }
        Invoke-Merge ($npm + @{ Dependencies = 'esbuild' }) | Should -Not -BeLike '*Release-*'
        Invoke-Merge ($npm + @{ Dependencies = 'esbuild, playwright'; NpmShips = $true; NpmDevelopmentOnly = 'playwright,happy-dom' }) |
            Should -BeLike "*--body Release-Bump: patch`nRelease-Note: Updates esbuild.*"
        Invoke-Merge ($npm + @{ Dependencies = 'playwright'; NpmShips = $true; NpmDevelopmentOnly = 'playwright,happy-dom' }) |
            Should -Not -BeLike '*Release-*'
    }

    It 'reads shipped projects from one value with a file or a folder on each line, as a workflow passes them' {
        $output = Invoke-Merge @{ Ecosystem = 'nuget'; UpdateType = 'version-update:semver-patch'; Dependencies = 'Polly, OpenIddict.Server, xunit.v3'
            ShippedProjects = "Root.csproj`n  src`n"; HeadSha = ''; NpmDevelopmentOnly = '' }
        $output | Should -BeLike "*gh pr merge 7 --squash --delete-branch --body Release-Bump: patch`nRelease-Note: Updates Polly, OpenIddict.Server.*"
        $output | Should -Not -BeLike '*--match-head-commit*'
    }

    It 'reads a list that is given as null as an empty list' {
        Invoke-Merge @{ Ecosystem = 'npm_and_yarn'; UpdateType = 'version-update:semver-patch'; Dependencies = 'esbuild'; NpmShips = $true; NpmDevelopmentOnly = $null } |
            Should -BeLike "*--body Release-Bump: patch`nRelease-Note: Updates esbuild.*"
        Invoke-Merge @{ Ecosystem = 'github_actions'; UpdateType = 'version-update:semver-patch'; Dependencies = 'actions/checkout'; ShippedProjects = $null } |
            Should -BeLike '*gh pr merge 7 --squash --delete-branch*'
        # With no shipped project named, a NuGet update still stops, as it does for a name that matches nothing.
        { Invoke-Merge @{ Ecosystem = 'nuget'; Dependencies = 'Serilog'; ShippedProjects = $null } } | Should -Throw '*No project file*'
    }

    It 'matches the name of a shipped package whatever its case' {
        Invoke-Merge @{ Ecosystem = 'nuget'; UpdateType = 'version-update:semver-patch'; Dependencies = 'serilog' } |
            Should -BeLike "*--body Release-Bump: patch`nRelease-Note: Updates serilog.*"
    }

    It 'passes the record to the GitHub CLI as the one value of the merge body' {
        $output = Invoke-MergeWithStandIn @{ Ecosystem = 'nuget'; UpdateType = 'version-update:semver-minor'; Dependencies = 'OpenIddict.Server, Serilog'; HeadSha = 'abc1234def5678' }
        $ghCalls.Count | Should -Be 1
        $ghCalls[0].Arguments | Should -Be @('pr', 'merge', '7', '--squash', '--delete-branch',
            '--body', "Release-Bump: minor`nRelease-Note: Updates OpenIddict.Server, Serilog.", '--match-head-commit', 'abc1234def5678')
        $output | Should -BeLike '*The weekly release publishes it.'
    }

    It 'stops when the GitHub CLI cannot merge the update' {
        $ghAnswers = @(@{ Call = 'pr merge *'; ExitCode = 1 })
        { Invoke-MergeWithStandIn @{ Ecosystem = 'nuget'; UpdateType = 'version-update:semver-patch'; Dependencies = 'Serilog' } } |
            Should -Throw '*gh pr merge failed*'
        $ghCalls.Count | Should -Be 1
    }

    It 'stops when no shipped project is found' {
        { Invoke-Merge @{ Ecosystem = 'nuget'; Dependencies = 'Serilog'; ShippedProjects = 'missing' } } | Should -Throw '*No project file*'
    }
}

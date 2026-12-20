BeforeAll {
    $script = Join-Path $PSScriptRoot 'Get-SemanticVersion.ps1'
    $commit = 'a' * 40
    $other = 'b' * 40
    <#
    .SYNOPSIS
    Returns tag lines as git ls-remote prints them, each tag on the other commit unless it is in <onCommit>.
    #>
    function Get-TagLines([string[]] $tags, [string[]] $onCommit = @()) {
        @($tags | ForEach-Object { "$($_ -in $onCommit ? $commit : $other)`trefs/tags/$_" })
    }
    <#
    .SYNOPSIS
    Runs git with the given arguments, discards its output, and throws when git fails.
    #>
    function Invoke-Git {
        & git @args 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Git failed: $args" }
    }
}

Describe 'Choosing a semantic version' {
    It 'raises the patch number of the newest stable tag' {
        $release = & $script -Commit $commit -Tags (Get-TagLines 'v1.0.9', 'v1.0.10', 'v0.9.0')
        $release.Version | Should -Be '1.0.11'
        $release.Tag | Should -Be 'v1.0.11'
        $release.Tagged | Should -BeFalse
        $release.Prerelease | Should -BeFalse
    }

    It 'raises the minor number and resets the patch number' {
        (& $script -Bump minor -Commit $commit -Tags (Get-TagLines 'v1.2.3')).Version | Should -Be '1.3.0'
    }

    It 'ignores prereleases older than the newest stable tag and tags that are not versions' {
        (& $script -Commit $commit -Tags (Get-TagLines 'v1.2.3', 'v1.2.3-rc.2', 'nightly', 'v2', 'v18.3.1.2')).Version | Should -Be '1.2.4'
    }

    It 'continues a prerelease series while its newest tag is a prerelease' {
        $release = & $script -Bump minor -Commit $commit -Tags (Get-TagLines 'v0.1.0-alpha.9', 'v0.1.0-alpha.10', 'v0.0.5')
        $release.Version | Should -Be '0.1.0-alpha.11'
        $release.Prerelease | Should -BeTrue
    }

    It 'orders prereleases by their identifiers, a number before a name' {
        (& $script -Commit $commit -Tags (Get-TagLines 'v1.0.0-rc.1', 'v1.0.0-alpha.5', 'v1.0.0-beta.12', 'v1.0.0-7')).Version | Should -Be '1.0.0-rc.2'
    }

    It 'orders a stable release after its own prereleases' {
        (& $script -Commit $commit -Tags (Get-TagLines 'v1.0.0-rc.3', 'v1.0.0')).Version | Should -Be '1.0.1'
    }

    It 'asks for a version when a prerelease does not end in a number' {
        { & $script -Commit $commit -Tags (Get-TagLines 'v1.0.0-beta') } | Should -Throw '*does not end in a number*'
    }

    It 'asks for a version when there is no tag to raise' {
        { & $script -Commit $commit -Tags @() } | Should -Throw '*No release tag exists*'
    }

    It 'accepts a given version, with or without a v prefix' {
        (& $script -Version ' v2.0.0-rc.1 ' -Commit $commit -Tags @()).Version | Should -Be '2.0.0-rc.1'
        (& $script -Version '2.0.0' -Commit $commit -Tags @()).Tag | Should -Be 'v2.0.0'
    }

    It 'finishes a release whose tag already marks the commit' {
        (& $script -Version '1.2.3' -Commit $commit -Tags (Get-TagLines 'v1.2.3' -onCommit 'v1.2.3')).Tagged | Should -BeTrue
    }

    It 'raises the newest tag when no version is given, though that tag already marks the commit' {
        # A release finishes an earlier attempt only when it is given that attempt's version. With none, it takes the next.
        $release = & $script -Commit $commit -Tags (Get-TagLines 'v1.2.3' -onCommit 'v1.2.3')
        $release.Version | Should -Be '1.2.4'
        $release.Tagged | Should -BeFalse
    }

    It 'refuses a version whose tag marks another commit' {
        { & $script -Version '1.2.3' -Commit $commit -Tags (Get-TagLines 'v1.2.3') } | Should -Throw '*already marks commit*'
    }

    It 'refuses a value that is not a version: <Value>' -TestCases @(
        @{ Value = '1.2' }, @{ Value = '1.2.3.4' }, @{ Value = '1.02.3' }, @{ Value = '1.2.3+build' }, @{ Value = '1.2.3-' }
    ) {
        param($Value)
        { & $script -Version $Value -Commit $commit -Tags @() } | Should -Throw '*MAJOR.MINOR.PATCH*'
    }

    It 'refuses a number beyond the assembly version limit: <Value>' -TestCases @(
        @{ Value = '1.65535.0' }, @{ Value = '65535.0.0' }, @{ Value = '1.2.99999' }, @{ Value = '1.2.99999999999' }
    ) {
        param($Value)
        { & $script -Version $Value -Commit $commit -Tags @() } | Should -Throw '*between 0 and 65534*'
    }

    It 'accepts the highest number the assembly version allows' {
        (& $script -Version '65534.65534.65534' -Commit $commit -Tags @()).Version | Should -Be '65534.65534.65534'
    }

    It 'refuses to raise a number past the assembly version limit' {
        { & $script -Commit $commit -Tags (Get-TagLines 'v1.0.65534') } | Should -Throw '*between 0 and 65534*'
        { & $script -Bump minor -Commit $commit -Tags (Get-TagLines 'v1.65534.0') } | Should -Throw '*between 0 and 65534*'
    }
}

Describe 'Reading the release tags of a repository' {
    BeforeAll {
        $fixture = Join-Path $TestDrive 'repository'
        New-Item -ItemType Directory -Path $fixture | Out-Null
        Push-Location $fixture
        try {
            Invoke-Git init -b main
            Invoke-Git config user.name 'Release fixture'
            Invoke-Git config user.email 'fixture@example.test'
            Invoke-Git config commit.gpgsign false
            Invoke-Git config tag.gpgSign false
            Invoke-Git commit --allow-empty -m 'First commit'
            $tagged = git rev-parse HEAD
            Invoke-Git tag v1.2.3
            Invoke-Git tag nightly
            Invoke-Git commit --allow-empty -m 'Second commit'
            $head = git rev-parse HEAD
        }
        finally { Pop-Location }
    }

    It 'raises the newest release tag of the repository when no tags are given' {
        $release = & $script -Commit $head -RepositoryUrl $fixture
        $release.Version | Should -Be '1.2.4'
        $release.Tagged | Should -BeFalse
    }

    It 'finishes a release whose tag in the repository marks the commit' {
        (& $script -Version '1.2.3' -Commit $tagged -RepositoryUrl $fixture).Tagged | Should -BeTrue
    }

    It 'refuses a version whose tag in the repository marks another commit' {
        { & $script -Version '1.2.3' -Commit $head -RepositoryUrl $fixture } | Should -Throw "*Tag v1.2.3 already marks commit $tagged*"
    }

    It 'stops when the tags cannot be listed' {
        $folder = Join-Path $TestDrive 'no-repository'
        New-Item -ItemType Directory -Path $folder | Out-Null
        { & $script -Commit $head -RepositoryUrl $folder } | Should -Throw '*Could not list the release tags*'
    }
}

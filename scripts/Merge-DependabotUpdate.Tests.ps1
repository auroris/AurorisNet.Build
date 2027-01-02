BeforeAll {
    $script = Join-Path $PSScriptRoot 'Merge-DependabotUpdate.ps1'
    <#
    .SYNOPSIS
    Stands in for the GitHub CLI, so that no test reaches GitHub. Adds each call's arguments to $ghCalls and sets the
    exit code $ghExitCode.
    #>
    function gh {
        $ghCalls.Add(@($args))
        $global:LASTEXITCODE = $ghExitCode
    }
}

Describe 'Merging a Dependabot update' {
    BeforeEach {
        "$((Get-Command gh).CommandType)" | Should -Be 'Function' -Because 'a test must not reach GitHub'
        $ghCalls = [Collections.Generic.List[object]]::new()
        $ghExitCode = 0
    }

    # Only the type version-update:semver-major leaves an update for review. An empty type holds nothing back.
    It 'merges the commit that passed the checks: <_>' -ForEach 'version-update:semver-patch', 'version-update:semver-minor', '' {
        & $script -PullRequest 7 -HeadSha abc1234def5678 -UpdateType $_
        $ghCalls.Count | Should -Be 1
        $ghCalls[0] | Should -Be @('pr', 'merge', '7', '--squash', '--delete-branch', '--match-head-commit', 'abc1234def5678')
    }

    It 'leaves a major update for review' {
        & $script -PullRequest 7 -HeadSha abc1234def5678 -UpdateType 'version-update:semver-major' 6>$null
        $ghCalls.Count | Should -Be 1
        $ghCalls[0][0..3] | Should -Be @('pr', 'comment', '7', '--body')
    }

    It 'stops when the GitHub CLI fails: <_>' -ForEach 'version-update:semver-patch', 'version-update:semver-major' {
        $ghExitCode = 1
        { & $script -PullRequest 7 -HeadSha abc1234def5678 -UpdateType $_ } | Should -Throw 'gh pr * failed.'
    }
}

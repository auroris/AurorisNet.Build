#Requires -Version 7.0
<#
.SYNOPSIS
Merges a Dependabot pull request that passed its checks.

.DESCRIPTION
A major version update gets a comment and stays open for a person to review. Every other update is squash-merged.
GH_TOKEN and GH_REPO must be set.

.PARAMETER PullRequest
The number of the pull request.

.PARAMETER HeadSha
The head commit of the pull request that passed the checks. A pull request that has moved on since is not merged.

.PARAMETER UpdateType
The update type from dependabot/fetch-metadata, such as version-update:semver-minor.
#>
param(
    [Parameter(Mandatory)][string] $PullRequest,
    [Parameter(Mandatory)][string] $HeadSha,
    [string] $UpdateType = ''
)

$ErrorActionPreference = 'Stop'
if ($UpdateType -eq 'version-update:semver-major') {
    gh pr comment $PullRequest --body 'The checks passed, but a major version update waits for a person to review it.'
    if ($LASTEXITCODE -ne 0) { throw 'gh pr comment failed.' }
    Write-Host 'Left a major version update for review.'
    return
}
gh pr merge $PullRequest --squash --delete-branch --match-head-commit $HeadSha
if ($LASTEXITCODE -ne 0) { throw 'gh pr merge failed.' }

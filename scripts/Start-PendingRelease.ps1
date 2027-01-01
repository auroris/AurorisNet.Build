#Requires -Version 7.0
<#
.SYNOPSIS
Starts the package's Release workflow once for every update that was merged since the last release, or does nothing
when there is none.

.DESCRIPTION
An update that changes what the package ships is recorded in its commit message, with a line for each of:

    Release-Bump: patch
    Release-Note: Updates OpenIddict.Server.

Merge-DependabotUpdate.ps1 writes these lines for a Dependabot update of a shipped package, and
Submit-UmbracoReleaseResults.ps1 writes them for a new Umbraco release that passed the tests. A person can write them in
a commit of their own to have the next weekly release publish it.

The script reads the commits of the checked-out branch that no release tag reaches, where a release tag starts with v
and a digit. When one or more of them has such a line, it starts the Release workflow once:

- bump is minor when any commit asks for minor, and patch otherwise. A package whose version follows the Umbraco
  release gets no bump.
- notes holds each Release-Note once, oldest first, as a list when there are several.
- test keeps its default, so the release tests the updates together before it publishes.

The release is held when a commit since the last one changes files that the package ships and carries none of these
lines, as Find-UnannouncedChanges.ps1 tells. The release would otherwise publish that change under the note of another
update. The script then starts nothing, lists the commits and throws, so the run fails and GitHub sends mail about it. A
person goes on in one of two ways: run the Release workflow by hand with notes, or push a commit that describes the
changes and names their commits:

    Release-Bump: minor
    Release-Note: Adds the procedures data source.
    Release-Covers: 02fd368 ad3f6bc

Release-Covers takes the first seven or more digits of each hash. Without the other two lines it only says that the
changes need no note. A commit with Release-Bump and no note holds nothing, because its author asked for the release,
and the script warns that the notes leave it out. When no update asks for a release, nothing is held, and the script
lists the changes that wait.

A package with no release tag yet has no version to raise, so the first release is left to a person. The release tag
marks the commit that was published, so a release that failed before it reserved its tag is started again by the next
run.

GH_TOKEN must be set, and the checkout needs the full history and the tags.

.PARAMETER Versioning
semver for a package numbered MAJOR.MINOR.PATCH, or umbraco for a package whose version follows the Umbraco release.

.PARAMETER ReleaseWorkflow
The workflow file that publishes the package.

.PARAMETER Branch
The branch to release from, which must be the one that is checked out.

.PARAMETER Shipped
The files that count as shipped, in place of those the projects name: paths with the wildcards *, ** and ?, one per
line. See Find-UnannouncedChanges.ps1.

.PARAMETER Repository
The repository's root folder. Defaults to the current folder.

.PARAMETER DryRun
Prints the GitHub CLI command instead of running it, or warns that the release would be held instead of failing.
#>
param(
    [ValidateSet('semver', 'umbraco')][string] $Versioning = 'semver',
    [string] $ReleaseWorkflow = 'release.yml',
    [string] $Branch = 'main',
    [string[]] $Shipped = @(),
    [string] $Repository = (Get-Location).Path,
    [switch] $DryRun
)

$ErrorActionPreference = 'Stop'
$releaseTags = 'v[0-9]*'

Push-Location $Repository
try {
    $tags = @(git tag --list $releaseTags)
    if ($LASTEXITCODE -ne 0) { throw 'Could not list the release tags.' }
    if (-not $tags) {
        Write-Host "::notice::The package has no release yet, so run $ReleaseWorkflow with its first version."
        return
    }

    # Each commit that no release tag reaches, oldest first, as its hash and its whole message.
    $log = @(git log --reverse '--format=%H%x1f%B%x1e' HEAD --not "--tags=$releaseTags")
    if ($LASTEXITCODE -ne 0) { throw 'Could not read the commits since the last release.' }

    $pending = @()
    $unasked = @()
    $covered = @()
    $bump = 'patch'
    $notes = @()
    foreach ($entry in ($log -join "`n").Split([char] 0x1e) | Where-Object { $_.Trim() }) {
        $hash, $message = $entry.Trim().Split([char] 0x1f, 2)
        $asked = @([regex]::Matches($message, '(?im)^[ \t]*Release-Bump:[ \t]*(\S+)[ \t]*\r?$') | ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() })
        $noted = @([regex]::Matches($message, '(?im)^[ \t]*Release-Note:[ \t]*(\S.*?)[ \t]*\r?$') | ForEach-Object { $_.Groups[1].Value })
        $covered += [regex]::Matches($message, '(?im)^[ \t]*Release-Covers:[ \t]*(.*?)[ \t]*\r?$') |
            ForEach-Object { [regex]::Matches($_.Groups[1].Value, '\b[0-9a-fA-F]{7,40}\b').Value }
        if (-not $asked -and -not $noted) { $unasked += $hash; continue }

        $subject = $message.Split("`n")[0].Trim()
        if (-not $noted) { Write-Host "::warning::$($hash.Substring(0, 7)) has Release-Bump and no Release-Note, so the release notes leave it out." }
        $pending += "$($hash.Substring(0, 7)) $subject"
        foreach ($value in $asked | Where-Object { $_ -notin 'patch', 'minor' }) {
            Write-Host "::warning::$($hash.Substring(0, 7)) has Release-Bump: $value. Use patch or minor. It counts as patch."
        }
        if ('minor' -in $asked) { $bump = 'minor' }
        $notes += $noted | Where-Object { $_ -notin $notes }
    }

    # The shipped changes that no note describes, apart from those a later commit names.
    $unasked = @($unasked | Where-Object { $hash = $_; -not ($covered | Where-Object { $hash.StartsWith($_, 'OrdinalIgnoreCase') }) })
    $since = git describe --tags --abbrev=0 "--match=$releaseTags" HEAD 2>$null
    if ($LASTEXITCODE -ne 0) { $since = '' }
    $unannounced = @(& (Join-Path $PSScriptRoot 'Find-UnannouncedChanges.ps1') -Commits $unasked -Since $since -Shipped $Shipped)

    if (-not $pending) {
        Write-Host "No update that ships has been merged since the last release, so there is nothing to publish."
        if ($unannounced) {
            Write-Host "These commits change files that the package ships, and no release holds them yet:"
            $unannounced | ForEach-Object { Write-Host "  $($_.Hash.Substring(0, 7)) $($_.Subject)" }
        }
        return
    }

    Write-Host "Updates since the last release:"
    $pending | ForEach-Object { Write-Host "  $_" }

    if ($unannounced) {
        $list = ($unannounced | ForEach-Object {
                $more = $_.Files.Count -gt 3 ? " and $($_.Files.Count - 3) more" : ''
                "- $($_.Hash.Substring(0, 7)) $($_.Subject) ($(@($_.Files)[0..2].Where({ $_ }) -join ', ')$more)"
            }) -join "`n"
        $report = @"
The weekly release is held. $($unannounced.Count -eq 1 ? 'This commit changes' : 'These commits change') files that the package ships, and no release note says so:

$list

To publish now, run $ReleaseWorkflow by hand on $Branch and describe the changes in its notes.
To have the next weekly release publish them, push a commit that describes them:

    git commit --allow-empty -m "Describe the changes for the release" -m "Release-Bump: patch
    Release-Note: <what changed, in a sentence>
    Release-Covers: $($unannounced.ForEach({ $_.Hash.Substring(0, 7) }) -join ' ')"

Leave out Release-Bump and Release-Note when the changes need no note.
"@
        Write-Host $report
        if ($env:GITHUB_STEP_SUMMARY) { $report >> $env:GITHUB_STEP_SUMMARY }
        $count = "$($unannounced.Count) commit$($unannounced.Count -eq 1 ? '' : 's') without a release note"
        if ($DryRun) { Write-Host "::warning title=Release held::$count would hold the release. The log lists them."; return }
        Write-Host "::error title=Release held::$count held the release. The log lists them and says how to go on."
        throw "The weekly release is held: $count."
    }

    $inputs = @()
    if ($notes) { $inputs += @('-f', "notes=$($notes.Count -eq 1 ? $notes[0] : (($notes | ForEach-Object { "- $_" }) -join "`n"))") }
    if ($Versioning -eq 'semver') { $inputs += @('-f', "bump=$bump") }
    $arguments = @('workflow', 'run', $ReleaseWorkflow, '--ref', $Branch) + $inputs
    if ($DryRun) { Write-Host "Would run: gh $($arguments -join ' ')"; return }
    gh @arguments
    if ($LASTEXITCODE -ne 0) { throw "Could not start $ReleaseWorkflow." }
    Write-Host "Started $ReleaseWorkflow on $Branch for $($pending.Count) update$($pending.Count -eq 1 ? '' : 's')."
}
finally {
    Pop-Location
}

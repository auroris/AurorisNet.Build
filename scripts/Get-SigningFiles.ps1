#Requires -Version 7.0
<#
.SYNOPSIS
Lists the files a release signs, as full paths.

.DESCRIPTION
Each entry of -Files names one file or a wildcard pattern. The script returns the full path of every file the entries
match, once each, in the order given. It stops when an entry matches no file, so a renamed binary fails the release
instead of shipping unsigned.

The signing action takes its files as one list separated by commas, so a path that holds a comma also stops the script.

.PARAMETER Files
The files to sign. Wildcards are allowed. A value can list several, one per line.
#>
param(
    [Parameter(Mandatory)][string[]] $Files
)

$ErrorActionPreference = 'Stop'
$split = [StringSplitOptions]::RemoveEmptyEntries -bor [StringSplitOptions]::TrimEntries
$entries = @($Files | ForEach-Object { $_.Split([string[]] @("`n"), $split) })
if (-not $entries) { throw 'Name at least one file to sign.' }

$found = foreach ($entry in $entries) {
    $matched = @(Get-Item -Path $entry -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer } | ForEach-Object FullName)
    if (-not $matched) { throw "No file matches $entry." }
    $matched
}
$found = @($found | Select-Object -Unique)
foreach ($path in $found) {
    if ($path.Contains(',')) { throw "The path $path holds a comma, which the signing action reads as a separator." }
}
$found

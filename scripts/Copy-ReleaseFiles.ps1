#Requires -Version 7.0
<#
.SYNOPSIS
Copies the files of a release into one folder, and returns a checksum line for each.

.DESCRIPTION
Each line holds the SHA-256 hash in lower case, two spaces and the file's name, as in a SHA256SUMS file.
Test-ReleaseFiles.ps1 checks the files against these lines in the job that publishes them.

.PARAMETER Files
The files to copy, one per line. Wildcards are allowed in the last part of a path. An entry that matches no file stops
the script, apart from symbol packages (*.snupkg), which some packages do not have.

.PARAMETER Destination
The folder to create. It must not exist or must be empty.
#>
param(
    [Parameter(Mandatory)][string[]] $Files,
    [Parameter(Mandatory)][string] $Destination
)

$ErrorActionPreference = 'Stop'
$split = [StringSplitOptions]::RemoveEmptyEntries -bor [StringSplitOptions]::TrimEntries
if (Get-ChildItem -LiteralPath $Destination -Force -ErrorAction SilentlyContinue) { throw "The folder $Destination is not empty." }
New-Item -ItemType Directory -Path $Destination -Force | Out-Null

$copied = @{}
foreach ($pattern in $Files | ForEach-Object { $_.Split([string[]] @("`n"), $split) }) {
    $found = @(Get-Item -Path $pattern -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer })
    if (-not $found -and $pattern -notlike '*.snupkg') { throw "No file matches $pattern." }
    foreach ($file in $found) {
        # The same file can match two entries. Two files of one name would overwrite each other.
        if ($copied[$file.Name] -eq $file.FullName) { continue }
        if ($copied[$file.Name]) { throw "Two files are named $($file.Name)." }
        $copied[$file.Name] = $file.FullName
        Copy-Item -LiteralPath $file.FullName -Destination $Destination
    }
}
foreach ($name in $copied.Keys | Sort-Object) {
    "$((Get-FileHash -LiteralPath (Join-Path $Destination $name) -Algorithm SHA256).Hash.ToLowerInvariant())  $name"
}

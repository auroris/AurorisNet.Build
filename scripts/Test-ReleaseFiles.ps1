#Requires -Version 7.0
<#
.SYNOPSIS
Checks that a folder holds exactly the files that the build job handed over, each with the content it had there.

.DESCRIPTION
Throws when a file is missing, was added or has another hash.

.PARAMETER Folder
The folder that holds the files.

.PARAMETER Checksums
The lines that Copy-ReleaseFiles.ps1 returned in the build job.
#>
param(
    [Parameter(Mandatory)][string] $Folder,
    [Parameter(Mandatory)][string[]] $Checksums
)

$ErrorActionPreference = 'Stop'
$split = [StringSplitOptions]::RemoveEmptyEntries -bor [StringSplitOptions]::TrimEntries
$expected = @{}
foreach ($line in $Checksums | ForEach-Object { $_.Split([string[]] @("`n"), $split) }) {
    if ($line -cnotmatch '^([0-9a-f]{64})  ([^/\\]+)$') { throw "This is not a checksum line: $line" }
    $expected[$Matches[2]] = $Matches[1]
}
if (-not $expected.Count) { throw 'The build job handed over no files.' }

$files = @(Get-ChildItem -LiteralPath $Folder -Recurse -Force -File)
foreach ($file in $files) {
    $name = [IO.Path]::GetRelativePath((Resolve-Path -LiteralPath $Folder).ProviderPath, $file.FullName)
    if (-not $expected.ContainsKey($name)) { throw "The build job did not hand over $name." }
    $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -cne $expected[$name]) { throw "$name is not the file that the build job handed over. Its hash is $hash, and $($expected[$name]) was expected." }
    Write-Host "$hash  $name"
}
if ($files.Count -ne $expected.Count) {
    throw "These files are missing: $(($expected.Keys | Where-Object { $_ -notin $files.Name } | Sort-Object) -join ', ')."
}

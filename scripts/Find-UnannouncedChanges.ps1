#Requires -Version 7.0
<#
.SYNOPSIS
Returns the commits that change files a package ships, out of the commits it is given.

.DESCRIPTION
Start-PendingRelease.ps1 passes the commits that carry no release note, and holds the weekly release when this script
returns any of them.

The script reads the projects in the repository as text and runs none of them. A project ships unless its own file says
IsPackable false, or it is in a test, sample or documentation folder and names no PackageId. A project that a shipped
project references ships with it. The files that ship are:

- the files beside a shipped project and in its folders, apart from Markdown, solution files, launch settings, analyzer
  files, hidden files, and folders of tests, samples or documentation;
- a file from elsewhere that the project compiles, embeds, includes as content or packs, such as a shared source file,
  the package's README, or a submodule;
- the sources beside a dist folder that the project includes, because the build makes that folder from them;
- the folder that MigrationsDirectory names, which AppBlocks compiles into the package;
- the MSBuild files that the project imports, Directory.Build.props and its kind included.

A change to an MSBuild file counts only when it changes more than comments and white space. When it changes versions of
packages alone, it counts only when a shipped project references one of those packages, as in Merge-DependabotUpdate.ps1.

A file whose content is the same in the last release and now does not count, so a change that was undone holds nothing.
The projects are read both as they are now and as they were in the last release, so removing a shipped project counts.

Files that only build the package, such as scripts in the repository's root and package.json, do not count.

.PARAMETER Commits
The hashes of the commits to check.

.PARAMETER Since
The tag of the last release, or empty to read the projects as they are now only.

.PARAMETER Shipped
Used instead of the projects to tell which files ship: paths from the repository's root, with the wildcards *, ** and ?,
one per line. A folder needs /** after its name.

.PARAMETER Repository
The repository's root folder. Defaults to the current folder.

.OUTPUTS
An object for each commit that changes a shipped file, in the order given: Hash, Subject and Files.
#>
param(
    [string[]] $Commits = @(),
    [string] $Since = '',
    [string[]] $Shipped = @(),
    [string] $Repository = (Get-Location).Path
)

$ErrorActionPreference = 'Stop'
$split = [StringSplitOptions]::RemoveEmptyEntries -bor [StringSplitOptions]::TrimEntries
$Shipped = @($Shipped | Where-Object { $_ } | ForEach-Object { $_.Split([string[]] @("`n"), $split) })
# Folders whose files no package ships, and the files beside a project that stay out of its package.
$asideFolder = '(?i)(^|/)(tests?|testing|samples?|demos?|examples?|docs|node_modules|\.[^/]+)/'
$asideFile = '(?i)(\.(md|slnx?|user)|(^|/)launchSettings\.json|(^|/)\.[^/]+)$'
# Items that name no file of the package.
$noFile = '^(.*Reference|PackageVersion|Using|InternalsVisibleTo|AdditionalFiles|Assembly.*|Watch|Folder)$'

<#
.SYNOPSIS
Runs git in the repository and returns its output as lines. Throws when git fails.
#>
function Invoke-Git([string[]] $arguments) {
    $output = @(git -C $Repository -c core.quotePath=false @arguments)
    if ($LASTEXITCODE -ne 0) { throw "git $($arguments[0]) failed." }
    $output
}

<#
.SYNOPSIS
Returns the XML of a file in a commit, or null when the commit has no such file.
#>
function Get-Xml([string] $commit, [string] $path) {
    $text = @(git -C $Repository show "${commit}:$path" 2>$null) -join "`n"
    if ($LASTEXITCODE -ne 0) { return $null }
    [xml] $text.TrimStart([char] 0xFEFF)
}

<#
.SYNOPSIS
Turns a path into one from the repository's root with forward slashes and no dots. Returns null for a path that leaves
the repository or holds something MSBuild works out while it builds.
#>
function Resolve-RepositoryPath([string] $path, [string] $folder) {
    if (-not $path -or $path -match '[$@%]\(') { return $null }
    $path = $path.Replace('\', '/')
    if (-not $path.StartsWith('/')) { $path = "$folder/$path" }
    $parts = [Collections.Generic.List[string]]::new()
    foreach ($part in $path.Split('/') | Where-Object { $_ -and $_ -ne '.' }) {
        if ($part -ne '..') { $parts.Add($part) }
        elseif ($parts.Count) { $parts.RemoveAt($parts.Count - 1) }
        else { return $null }
    }
    $parts -join '/'
}

<#
.SYNOPSIS
Turns a path with the wildcards *, ** and ? into a regular expression for a whole path.
#>
function ConvertTo-Pattern([string] $glob) {
    $pattern = [regex]::Escape($glob.Replace('\', '/')).Replace('\*\*/', '(.*/)?').Replace('\*\*', '.*').Replace('\*', '[^/]*').Replace('\?', '[^/]')
    "(?i)^$pattern`$"
}

<#
.SYNOPSIS
Returns the folder of a path, which is empty for a file in the repository's root.
#>
function Get-Folder([string] $path) { $path.Contains('/') ? $path.Substring(0, $path.LastIndexOf('/')) : '' }

<#
.SYNOPSIS
Returns the nearest file of a name in a folder or above it, as MSBuild looks for Directory.Build.props.
#>
function Find-Above([string] $folder, [string] $name) {
    while ($true) {
        $path = $folder ? "$folder/$name" : $name
        if ($path -in $tracked) { return $path }
        if (-not $folder) { return }
        $folder = Get-Folder $folder
    }
}

<#
.SYNOPSIS
Puts the values of the properties read so far into a text. A property that is not known keeps its $(name).
#>
function Expand-Property([string] $text, [hashtable] $properties) {
    [regex]::Replace($text, '\$\((\w+)\)', { param($match)
            $name = $match.Groups[1].Value
            $properties.ContainsKey($name) ? [string] $properties[$name] : $match.Value
        })
}

<#
.SYNOPSIS
Reads an MSBuild file and the files it imports into the project: its properties, references and items. Conditions are
not worked out. A property whose condition asks for an empty value keeps the value it has.
#>
function Read-BuildFile([string] $commit, [string] $path, [hashtable] $project) {
    if ($path -in $project.BuildFiles) { return }
    $xml = Get-Xml $commit $path
    if (-not $xml) { return }
    $project.BuildFiles += $path
    $folder = Get-Folder $path
    $properties = $project.Properties
    # A later import changes this property, so each value is set again before it is used.
    $here = $folder ? "/$folder/" : '/'
    foreach ($element in $xml.DocumentElement.ChildNodes | Where-Object NodeType -EQ 'Element') {
        $properties['MSBuildThisFileDirectory'] = $here
        if ($element.LocalName -eq 'Import') {
            $import = Resolve-RepositoryPath (Expand-Property $element.GetAttribute('Project') $properties) $folder
            if ($import -and $import -in $tracked) { Read-BuildFile $commit $import $project }
        }
        elseif ($element.LocalName -eq 'PropertyGroup') {
            foreach ($property in $element.ChildNodes | Where-Object NodeType -EQ 'Element') {
                $name = $property.LocalName
                if ($properties[$name] -and $property.GetAttribute('Condition') -match "^\s*'\`$\($name\)'\s*==\s*''\s*`$") { continue }
                $properties[$name] = Expand-Property $property.InnerText.Trim() $properties
            }
        }
        elseif ($element.LocalName -eq 'ItemGroup') {
            foreach ($item in $element.ChildNodes | Where-Object NodeType -EQ 'Element') {
                $names = $item.GetAttribute('Include') ? $item.GetAttribute('Include') : $item.GetAttribute('Update')
                if ($item.LocalName -eq 'PackageReference') { $project.Packages += $names.Split(';', $split); continue }
                $paths = @($names.Split(';', $split) | ForEach-Object { Resolve-RepositoryPath (Expand-Property $_ $properties) $project.Folder } | Where-Object { $_ })
                if ($item.LocalName -eq 'ProjectReference') { $project.Projects += $paths; continue }
                if ($item.LocalName -eq 'AdditionalFiles') { $project.Aside += $paths | ForEach-Object { ConvertTo-Pattern $_ } }
                if ($item.LocalName -match $noFile) { continue }
                $pack = $item.GetAttribute('Pack') ? $item.GetAttribute('Pack') : $item.SelectSingleNode("*[local-name()='Pack']").InnerText
                # None and an Update change how the package treats a file, and add it to the package only with Pack.
                if (($item.LocalName -eq 'None' -or -not $item.GetAttribute('Include')) -and $pack -ne 'true') { continue }
                $project.Items += @{
                    Paths = $paths
                    Exclude = @($item.GetAttribute('Exclude').Split(';', $split) |
                        ForEach-Object { Resolve-RepositoryPath (Expand-Property $_ $properties) $project.Folder } | Where-Object { $_ } | ForEach-Object { ConvertTo-Pattern $_ })
                }
            }
        }
    }
}

<#
.SYNOPSIS
Reads a project file with the Directory.* files that apply to it.
#>
function Read-Project([string] $commit, [string] $path) {
    $folder = Get-Folder $path
    $project = @{
        Path = $path; Folder = $folder; BuildFiles = @(); Packages = @(); Projects = @(); Items = @(); Aside = @()
        Properties = @{
            MSBuildProjectDirectory = "/$folder"
            MSBuildProjectName = ($path -replace '^.*/', '') -replace '\.[^.]+$', ''
        }
    }
    foreach ($file in (Find-Above $folder 'Directory.Build.props'), (Find-Above $folder 'Directory.Packages.props'), $path, (Find-Above $folder 'Directory.Build.targets')) {
        if ($file) { Read-BuildFile $commit $file $project }
    }
    $project
}

<#
.SYNOPSIS
Reads the shipped projects of a commit.
#>
function Get-ShippedProject([string] $commit) {
    $tracked = @(Invoke-Git @('ls-tree', '-r', '--name-only', $commit))
    $pending = [Collections.Generic.Queue[string]]::new()
    foreach ($path in $tracked -like '*.csproj') {
        $xml = Get-Xml $commit $path
        if ($xml.SelectSingleNode("//*[local-name()='IsPackable']").InnerText -eq 'false' -or $path -match '(?i)\.Tests\.csproj$') { continue }
        if ($path -match $asideFolder -and -not $xml.SelectSingleNode("//*[local-name()='PackageId']")) { continue }
        $pending.Enqueue($path)
    }
    $read = @()
    while ($pending.Count) {
        $path = $pending.Dequeue()
        if ($path -in $read) { continue }
        $read += $path
        $project = Read-Project $commit $path
        $project.AllProjects = @($tracked -like '*.csproj')
        $project
        $project.Projects | Where-Object { $_ -in $tracked } | ForEach-Object { $pending.Enqueue($_) }
    }
}

<#
.SYNOPSIS
Tells whether a shipped project ships a file.
#>
function Test-Shipped([string] $path, [hashtable] $project) {
    if ($path -in $project.BuildFiles) { return $true }
    foreach ($item in $project.Items) {
        if ($item.Exclude | Where-Object { $path -match $_ }) { continue }
        foreach ($glob in $item.Paths) {
            # A submodule is one path in its repository, and the items name files inside it.
            if ($path -match (ConvertTo-Pattern $glob) -or $glob.StartsWith("$path/")) { return $true }
            # The build makes a dist folder from the files beside it.
            if ($glob -match '^(.*/)dist/' -and $path.StartsWith($Matches[1]) -and
                $path.Substring($Matches[1].Length) -notmatch $asideFolder -and $path -notmatch $asideFile) { return $true }
        }
    }
    foreach ($folder in @($project.Folder) + (Resolve-RepositoryPath $project.Properties['MigrationsDirectory'] $project.Folder)) {
        if ($null -eq $folder -or ($folder -and -not $path.StartsWith("$folder/"))) { continue }
        $inside = $folder ? $path.Substring($folder.Length + 1) : $path
        if ($inside -match $asideFolder -or $inside -match $asideFile -or ($project.Aside | Where-Object { $path -match $_ })) { continue }
        # A file in a nested project's folder belongs to that project.
        $owner = $project.AllProjects | ForEach-Object { Get-Folder $_ } | Where-Object { -not $_ -or $path.StartsWith("$_/") } |
            Sort-Object Length -Descending | Select-Object -First 1
        if ($null -eq $owner -or $owner.Length -le $folder.Length) { return $true }
    }
    $false
}

<#
.SYNOPSIS
Returns an MSBuild file in two parts: its XML without comments, white space and package versions, and those versions.
#>
function Split-PackageVersion([xml] $xml) {
    $versions = @{}
    if (-not $xml) { return @{ Rest = ''; Versions = $versions } }
    foreach ($comment in @($xml.SelectNodes('//comment()'))) { $comment.ParentNode.RemoveChild($comment) | Out-Null }
    foreach ($package in @($xml.SelectNodes("//*[local-name()='PackageVersion' or local-name()='PackageReference']"))) {
        $name = $package.GetAttribute('Include') + $package.GetAttribute('Update')
        # A PackageVersion matters only to the projects that reference its package, so the whole element leaves the XML.
        if ($package.LocalName -eq 'PackageVersion') {
            $versions[$name] = "$($versions[$name]) $($package.OuterXml)"
            $package.ParentNode.RemoveChild($package) | Out-Null
            continue
        }
        $versions[$name] = "$($versions[$name]) $($package.GetAttribute('Version'))"
        $package.SetAttribute('Version', '')
    }
    @{ Rest = $xml.OuterXml -replace '\s+', ' ' -replace '> <', '><'; Versions = $versions }
}

<#
.SYNOPSIS
Tells whether a commit changes what an MSBuild file builds into a shipped package.
#>
function Test-BuildFileChange([string] $commit, [string] $path) {
    $before = Split-PackageVersion (Get-Xml "$commit^" $path)
    $after = Split-PackageVersion (Get-Xml $commit $path)
    if ($before.Rest -cne $after.Rest) { return $true }
    $changed = @(@($after.Versions.Keys) + $before.Versions.Keys | Where-Object { $after.Versions[$_] -cne $before.Versions[$_] })
    [bool] ($changed | Where-Object { $_ -in $packages })
}

if (-not $Commits) { return }
$projects = @(@('HEAD') + $Since | Where-Object { $_ } | ForEach-Object { Get-ShippedProject $_ })
$packages = @($projects | ForEach-Object { $_.Packages } | Select-Object -Unique)
$patterns = @($Shipped | ForEach-Object { ConvertTo-Pattern $_ })
$different = $Since ? @(Invoke-Git @('diff', '--name-only', '--no-renames', $Since, 'HEAD')) : $null
$known = @{}

foreach ($commit in $Commits) {
    # A merge commit lists the files that differ from both of its parents.
    $changed = @(Invoke-Git @('diff-tree', '-r', '-c', '--root', '--no-commit-id', '--no-renames', '--name-only', $commit))
    $files = @(foreach ($path in $changed) {
            if ($null -ne $different -and $path -notin $different) { continue }
            if (-not $known.ContainsKey($path)) {
                $known[$path] = $patterns ? [bool] ($patterns | Where-Object { $path -match $_ }) : [bool] ($projects | Where-Object { Test-Shipped $path $_ })
            }
            if (-not $known[$path]) { continue }
            if ($path -match '(?i)\.(csproj|props|targets)$' -and -not (Test-BuildFileChange $commit $path)) { continue }
            $path
        })
    if ($files) {
        [pscustomobject]@{ Hash = $commit; Subject = @(Invoke-Git @('log', '-1', '--format=%s', $commit))[0]; Files = $files }
    }
}

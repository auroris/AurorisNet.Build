BeforeAll {
    $script = Join-Path $PSScriptRoot 'Add-UmbracoRelease.ps1'
    <#
    .SYNOPSIS
    Creates a fixture repository whose Directory.Build.props lists the given releases, with a README and a page in docs
    that state each major version's releases between markers, the README beside an example that names other releases.
    Returns its folder.
    #>
    function New-Fixture([string[]] $releases) {
        $fixture = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path "$fixture/docs" -Force | Out-Null
        Set-Content -LiteralPath "$fixture/Directory.Build.props" @"
<Project>
  <PropertyGroup>
    <UmbracoReleases>$($releases -join ';')</UmbracoReleases>
    <UmbracoMinimumVersion>$($releases[0])</UmbracoMinimumVersion>
    <UmbracoMaximumVersion>$($releases[-1])</UmbracoMaximumVersion>
    <UmbracoVersion>$($releases[-1])</UmbracoVersion>
    <UmbracoStarterKitVersion Condition="`$(UmbracoVersion.StartsWith('17.'))">17.0.0</UmbracoStarterKitVersion>
  </PropertyGroup>
</Project>
"@
        $majors = @($releases | Group-Object { ([version] $_).Major } | Sort-Object { [int] $_.Name } -Descending | ForEach-Object {
            [pscustomobject]@{ Major = $_.Name; Range = $_.Count -eq 1 ? $_.Group[0] : "$($_.Group[0]) to $($_.Group[-1])" }
        })
        $rows = $majors | ForEach-Object { "| $($_.Major) | <!-- umbraco-releases $($_.Major) -->$($_.Range)<!-- /umbraco-releases --> |" }
        Set-Content -LiteralPath "$fixture/README.md" (@($rows) + 'For example, 18.3.1.2 supports every Umbraco 18 release up to 18.3.1.')
        Set-Content -LiteralPath "$fixture/docs/PAGE.md" @($rows)
        $fixture
    }

    <#
    .SYNOPSIS
    Returns the text of a file in the fixture.
    #>
    function Get-Text([string] $fixture, [string] $path) {
        Get-Content -LiteralPath (Join-Path $fixture $path) -Raw
    }

    <#
    .SYNOPSIS
    Returns the value of a property in the fixture's Directory.Build.props.
    #>
    function Get-Property([string] $fixture, [string] $name) {
        ([xml] (Get-Content -LiteralPath "$fixture/Directory.Build.props")).Project.PropertyGroup.$name
    }
}

Describe 'Adding Umbraco releases' {
    It 'updates the tested version in each shared versions file that declares it' {
        $fixture = New-Fixture @('18.3.1')
        foreach ($name in 'Site', 'Plugin') {
            Set-Content "$fixture/$name.Versions.props" '<Project><PropertyGroup><UmbracoVersion>18.3.1</UmbracoVersion></PropertyGroup></Project>'
        }
        & $script -Releases '18.3.2' -Repository $fixture | Should -Be '18.3.2'
        foreach ($name in 'Site', 'Plugin') {
            (Get-Text $fixture "$name.Versions.props") | Should -Match '<UmbracoVersion>18\.3\.2</UmbracoVersion>'
        }
    }

    It 'adds the newest release and moves the maximum, the tested release and its major version''s releases to it' {
        $fixture = New-Fixture @('17.5.0', '17.8.1', '18.0.0', '18.3.1')
        & $script -Releases '18.3.2' -Repository $fixture | Should -Be '18.3.2'
        Get-Property $fixture 'UmbracoReleases' | Should -Be '17.5.0;17.8.1;18.0.0;18.3.1;18.3.2'
        Get-Property $fixture 'UmbracoMinimumVersion' | Should -Be '17.5.0'
        Get-Property $fixture 'UmbracoMaximumVersion' | Should -Be '18.3.2'
        Get-Property $fixture 'UmbracoVersion' | Should -Be '18.3.2'
        $readme = Get-Text $fixture 'README.md'
        $readme | Should -BeLike '*<!-- umbraco-releases 18 -->18.0.0 to 18.3.2<!-- /umbraco-releases -->*'
        $readme | Should -BeLike '*<!-- umbraco-releases 17 -->17.5.0 to 17.8.1<!-- /umbraco-releases -->*'
        $readme | Should -BeLike '*18.3.1.2 supports every Umbraco 18 release up to 18.3.1.*'
        Get-Text $fixture 'docs/PAGE.md' | Should -BeLike '*<!-- umbraco-releases 18 -->18.0.0 to 18.3.2<!-- /umbraco-releases -->*'
    }

    It 'keeps the list oldest first when a release of an older major version arrives' {
        $fixture = New-Fixture @('17.5.0', '17.8.1', '18.3.1')
        & $script -Releases '17.8.2' -Repository $fixture | Should -Be '17.8.2'
        Get-Property $fixture 'UmbracoReleases' | Should -Be '17.5.0;17.8.1;17.8.2;18.3.1'
        Get-Property $fixture 'UmbracoMaximumVersion' | Should -Be '18.3.1'
        Get-Property $fixture 'UmbracoVersion' | Should -Be '18.3.1'
        $readme = Get-Text $fixture 'README.md'
        $readme | Should -BeLike '*<!-- umbraco-releases 17 -->17.5.0 to 17.8.2<!-- /umbraco-releases -->*'
        $readme | Should -BeLike '*<!-- umbraco-releases 18 -->18.3.1<!-- /umbraco-releases -->*'
    }

    It 'moves the minimum to a release older than every listed one' {
        $fixture = New-Fixture @('17.8.1', '18.3.1')
        & $script -Releases '17.5.0' -Repository $fixture | Should -Be '17.5.0'
        Get-Property $fixture 'UmbracoReleases' | Should -Be '17.5.0;17.8.1;18.3.1'
        Get-Property $fixture 'UmbracoMinimumVersion' | Should -Be '17.5.0'
        Get-Property $fixture 'UmbracoMaximumVersion' | Should -Be '18.3.1'
        Get-Text $fixture 'README.md' | Should -BeLike '*<!-- umbraco-releases 17 -->17.5.0 to 17.8.1<!-- /umbraco-releases -->*'
    }

    It 'turns a third major version''s release on its own into a range, and leaves the other rows as they are' {
        $fixture = New-Fixture @('17.8.1', '18.3.1', '19.0.0')
        & $script -Releases '19.0.1' -Repository $fixture | Should -Be '19.0.1'
        $readme = Get-Text $fixture 'README.md'
        $readme | Should -BeLike '*<!-- umbraco-releases 19 -->19.0.0 to 19.0.1<!-- /umbraco-releases -->*'
        $readme | Should -BeLike '*<!-- umbraco-releases 18 -->18.3.1<!-- /umbraco-releases -->*'
    }

    It 'accepts several releases in one comma-separated value' {
        $fixture = New-Fixture @('17.8.1', '18.3.1')
        & $script -Releases '18.3.2,17.8.2' -Repository $fixture | Should -Be @('18.3.2', '17.8.2')
        Get-Property $fixture 'UmbracoReleases' | Should -Be '17.8.1;17.8.2;18.3.1;18.3.2'
    }

    It 'changes nothing for a release that is already listed' {
        $fixture = New-Fixture @('18.3.1')
        $before = Get-Content -LiteralPath "$fixture/Directory.Build.props" -Raw
        & $script -Releases '18.3.1' -Repository $fixture | Should -BeNullOrEmpty
        Get-Content -LiteralPath "$fixture/Directory.Build.props" -Raw | Should -Be $before
    }

    It 'refuses a release of a major version the list does not include' {
        $fixture = New-Fixture @('17.8.1', '18.3.1')
        { & $script -Releases '19.0.0' -Repository $fixture } | Should -Throw '*major version the package does not support*'
    }

    It 'writes nothing when one of several releases is refused' {
        $fixture = New-Fixture @('17.8.1', '18.3.1')
        $props = Get-Text $fixture 'Directory.Build.props'
        $readme = Get-Text $fixture 'README.md'
        { & $script -Releases '18.3.2,19.0.0' -Repository $fixture } | Should -Throw '*major version the package does not support*'
        Get-Text $fixture 'Directory.Build.props' | Should -BeExactly $props
        Get-Text $fixture 'README.md' | Should -BeExactly $readme
    }

    It 'leaves the marker of a major version the list does not include as it is' {
        $fixture = New-Fixture @('18.3.1')
        Add-Content -LiteralPath "$fixture/README.md" '| 16 | <!-- umbraco-releases 16 -->16.0.0 to 16.3.4<!-- /umbraco-releases --> |'
        & $script -Releases '18.3.2' -Repository $fixture | Should -Be '18.3.2'
        $readme = Get-Text $fixture 'README.md'
        $readme | Should -BeLike '*<!-- umbraco-releases 16 -->16.0.0 to 16.3.4<!-- /umbraco-releases -->*'
        $readme | Should -BeLike '*<!-- umbraco-releases 18 -->18.3.1 to 18.3.2<!-- /umbraco-releases -->*'
    }

    It 'keeps the byte order mark and the line endings of each file' {
        $fixture = New-Fixture @('18.3.1')
        $props = "<Project>`r`n  <PropertyGroup>`r`n    <UmbracoReleases>18.3.1</UmbracoReleases>`r`n" +
            "    <UmbracoMaximumVersion>18.3.1</UmbracoMaximumVersion>`r`n  </PropertyGroup>`r`n</Project>`r`n"
        [IO.File]::WriteAllText("$fixture/Directory.Build.props", $props, [Text.UTF8Encoding]::new($true))
        $readme = "Releases:`n<!-- umbraco-releases 18 -->18.3.1<!-- /umbraco-releases -->"
        [IO.File]::WriteAllText("$fixture/README.md", $readme, [Text.UTF8Encoding]::new($false))

        & $script -Releases '18.3.2' -Repository $fixture | Should -Be '18.3.2'

        $bytes = [IO.File]::ReadAllBytes("$fixture/Directory.Build.props")
        $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
        [Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3) | Should -BeExactly ("<Project>`r`n  <PropertyGroup>`r`n" +
            "    <UmbracoReleases>18.3.1;18.3.2</UmbracoReleases>`r`n    <UmbracoMaximumVersion>18.3.2</UmbracoMaximumVersion>`r`n" +
            "  </PropertyGroup>`r`n</Project>`r`n")
        $bytes = [IO.File]::ReadAllBytes("$fixture/README.md")
        $bytes[0] | Should -Be ([byte] [char] 'R')
        [Text.Encoding]::UTF8.GetString($bytes) | Should -BeExactly "Releases:`n<!-- umbraco-releases 18 -->18.3.1 to 18.3.2<!-- /umbraco-releases -->"
    }

    It 'refuses a value that is not a release number' {
        $fixture = New-Fixture @('18.3.1')
        { & $script -Releases '18.3.2-rc1' -Repository $fixture } | Should -Throw '*not a release number*'
    }
}

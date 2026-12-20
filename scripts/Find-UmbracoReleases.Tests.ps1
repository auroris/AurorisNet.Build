BeforeAll {
    $script = Join-Path $PSScriptRoot 'Find-UmbracoReleases.ps1'
    <#
    .SYNOPSIS
    Creates a fixture repository whose Directory.Build.props lists the given releases, and returns its folder.
    #>
    function New-Fixture([string[]] $releases) {
        $fixture = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $fixture -Force | Out-Null
        Set-Content -LiteralPath "$fixture/Directory.Build.props" "<Project><PropertyGroup><UmbracoReleases>$($releases -join ';')</UmbracoReleases></PropertyGroup></Project>"
        $fixture
    }
}

Describe 'Finding new Umbraco releases' {
    It 'returns the stable releases after the newest listed release of each supported major version' {
        $fixture = New-Fixture @('17.5.0', '17.8.1', '18.3.1')
        $found = & $script -Repository $fixture -Published @('17.4.2', '17.8.1', '17.8.2', '17.9.0', '18.3.1', '18.3.2', '18.4.0-rc1')
        $found.Releases | Should -Be @('17.8.2', '17.9.0', '18.3.2')
        $found.NewMajors | Should -BeNullOrEmpty
    }

    It 'reports the newest stable release of each newer major version on its own' {
        $fixture = New-Fixture @('17.8.1', '18.3.1')
        $found = & $script -Repository $fixture -Published @('18.3.1', '19.0.0-rc1', '19.0.0', '19.0.1', '20.0.0-beta1')
        $found.Releases | Should -BeNullOrEmpty
        $found.NewMajors | Should -Be @('19.0.1')
    }

    It 'reads the releases from a file with several property groups' {
        $fixture = New-Fixture @('17.8.1', '18.3.1')
        Set-Content -LiteralPath (Join-Path $fixture 'Directory.Build.props') ('<Project>' +
            '<PropertyGroup><Nullable>enable</Nullable></PropertyGroup>' +
            '<PropertyGroup><UmbracoReleases>17.8.1;18.3.1</UmbracoReleases></PropertyGroup>' +
            '<PropertyGroup Condition="''$(ContinuousIntegrationBuild)'' == ''true''"><TreatWarningsAsErrors>true</TreatWarningsAsErrors>' +
            '</PropertyGroup></Project>')
        $found = & $script -Repository $fixture -Published @('17.8.1', '18.3.1', '18.3.2')
        $found.Releases | Should -Be @('18.3.2')
    }

    It 'reads a package repository''s Directory.Build.props' {
        # The fixtures above are written for the tests. A package repository's file can take another shape, so this
        # one is a copy of a real file, whose newest listed releases are 17.8.1 and 18.3.1.
        $fixture = New-Fixture @('1.0.0')
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/Directory.Build.props') -Destination (Join-Path $fixture 'Directory.Build.props')
        $found = & $script -Repository $fixture -Published @('17.8.1', '17.8.2', '18.3.1', '18.3.2')
        $found.Releases | Should -Be @('17.8.2', '18.3.2')
        $found.NewMajors | Should -BeNullOrEmpty
    }

    It 'ignores the releases of a major version older than the supported ones' {
        $fixture = New-Fixture @('18.3.1')
        $found = & $script -Repository $fixture -Published @('16.5.0', '17.9.0', '18.3.1')
        $found.Releases | Should -BeNullOrEmpty
        $found.NewMajors | Should -BeNullOrEmpty
    }

    It 'reads the published versions of Umbraco.Cms from nuget.org when none are given' {
        Mock Invoke-RestMethod { [pscustomobject]@{ versions = @('18.3.1', '18.3.2', '18.4.0-rc1') } }
        $fixture = New-Fixture @('18.3.1')
        $found = & $script -Repository $fixture
        $found.Releases | Should -Be @('18.3.2')
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter { "$Uri" -eq 'https://api.nuget.org/v3-flatcontainer/umbraco.cms/index.json' }
    }

    It 'finds nothing in an empty list of published versions, without reading nuget.org' {
        Mock Invoke-RestMethod { throw 'The test must not reach nuget.org.' }
        $fixture = New-Fixture @('18.3.1')
        $found = & $script -Repository $fixture -Published @()
        $found.Releases | Should -BeNullOrEmpty
        $found.NewMajors | Should -BeNullOrEmpty
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
    }

    It 'finds nothing when the newest releases are listed' {
        $fixture = New-Fixture @('18.3.1')
        $found = & $script -Repository $fixture -Published @('18.3.0', '18.3.1', '18.4.0-rc1')
        $found.Releases | Should -BeNullOrEmpty
        $found.NewMajors | Should -BeNullOrEmpty
    }
}

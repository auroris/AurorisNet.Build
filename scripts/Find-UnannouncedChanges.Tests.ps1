BeforeAll {
    $script = Join-Path $PSScriptRoot 'Find-UnannouncedChanges.ps1'
    <#
    .SYNOPSIS
    Runs git with the given arguments, discards its output, and throws when git fails.
    #>
    function Invoke-Git {
        & git @args 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Git failed: $args" }
    }
    <#
    .SYNOPSIS
    Writes each file of <files>, a table of paths and contents, and commits them. A content of $null deletes the file.
    Returns the commit's hash.
    #>
    function New-Change([string] $subject, [hashtable] $files) {
        foreach ($path in $files.Keys) {
            if ($null -eq $files[$path]) { Remove-Item -LiteralPath $path; continue }
            $folder = Split-Path -Parent $path
            if ($folder) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
            Set-Content -LiteralPath $path -Value $files[$path]
        }
        Invoke-Git add --all
        Invoke-Git commit -m $subject
        git rev-parse HEAD
    }
    <#
    .SYNOPSIS
    Returns the files of the commit that the script reports, or nothing when it does not report the commit.
    #>
    function Get-Found([string] $hash, [hashtable] $arguments = @{ Since = 'v1.0.0' }) {
        (& $script -Commits $hash @arguments).Files
    }
}

Describe 'Finding shipped changes that no release note describes' {
    BeforeEach {
        $fixture = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $fixture -Force | Out-Null
        Push-Location $fixture
        Invoke-Git init -b main
        Invoke-Git config user.name 'Release fixture'
        Invoke-Git config user.email 'fixture@example.test'
        Invoke-Git config commit.gpgsign false
        Invoke-Git config tag.gpgSign false
        Invoke-Git config core.autocrlf false
        # A repository in the family's shape: a package, a library it references, a development host and tests.
        New-Change 'First commit' @{
            'Directory.Build.props' = '<Project><PropertyGroup><Shared>$(MSBuildThisFileDirectory)shared/</Shared></PropertyGroup></Project>'
            'Directory.Packages.props' = '<Project><ItemGroup><PackageVersion Include="Serilog" Version="4.0.0" /><PackageVersion Include="xunit.v3" Version="4.0.0" /></ItemGroup></Project>'
            'src/Package/Package.csproj' = @'
<Project>
  <Import Project="../../build/Library.props" />
  <PropertyGroup><PackageId>Package</PackageId></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Serilog" />
    <ProjectReference Include="..\Library\Library.csproj" />
    <ProjectReference Include="$(SiblingRoot)/src/Sibling.csproj" />
    <None Include="../../docs/rules.md;../../docs/icon.png" Pack="true" PackagePath="/" />
    <None Include="../../docs/unpacked.md" />
    <Compile Include="$(Shared)*.cs" />
    <Content Include="../../plugins/Theme/Frontend/dist/**/*" />
    <None Include="$(Shared)web/**" Exclude="$(Shared)web/**/*.map" Pack="true" />
    <None Include="../../external/app/src/**" Pack="true" />
  </ItemGroup>
</Project>
'@
            'build/Library.props' = '<Project><ItemGroup><AdditionalFiles Include="PublicAPI.txt" /></ItemGroup></Project>'
            'src/Library/Library.csproj' = '<Project><PropertyGroup><IsPackable>false</IsPackable></PropertyGroup></Project>'
            'src/Host/Host.csproj' = '<Project><PropertyGroup><IsPackable>false</IsPackable></PropertyGroup></Project>'
            'tests/Package.Tests/Package.Tests.csproj' = '<Project><PropertyGroup><PackageId>Tests</PackageId></PropertyGroup></Project>'
            'tests/Testing/Testing.csproj' = '<Project><PropertyGroup><PackageId>Testing</PackageId></PropertyGroup></Project>'
            'tests/Shared/Shared.csproj' = '<Project />'
            'src/Package/Kept.cs' = 'first'
        } | Out-Null
        Invoke-Git tag v1.0.0
    }

    AfterEach { Pop-Location }

    It 'reports the files that ship and leaves out the others' {
        $ships = @(
            'docs/icon.png'
            'docs/rules.md'
            'external/app'
            'plugins/Theme/Frontend/scripts/app.ts'
            'shared/Text.cs'
            'shared/web/app.js'
            'src/Library/Code.cs'
            'src/Package/Code.cs'
            'src/Package/wwwroot/app.js'
            'tests/Testing/Site.cs'
        )
        $stays = @(
            'README.md'
            'docs/guide.md'
            'docs/unpacked.md'
            '.github/workflows/release.yml'
            'scripts/release.ps1'
            'samples/Demo/Demo.cs'
            'src/Host/Program.cs'
            'src/Package/README.md'
            'src/Package/tests/Code.cs'
            'src/Package/Properties/launchSettings.json'
            'src/Package/.editorconfig'
            'src/Package/PublicAPI.txt'
            'shared/web/app.js.map'
            'shared/deeper/Text.cs'
            'plugins/Theme/Frontend/tests/app.test.ts'
            'tests/Package.Tests/Tests.cs'
            'tests/Shared/Fixture.cs'
            'external/other'
        )
        $files = @{}
        $ships + $stays | ForEach-Object { $files[$_] = 'new' }
        $hash = New-Change 'Change everything' $files
        $found = & $script -Commits $hash -Since 'v1.0.0'
        $found.Hash | Should -Be $hash
        $found.Subject | Should -Be 'Change everything'
        $found.Files | Sort-Object | Should -Be ($ships | Sort-Object)
        (& $script -Commits $hash).Files | Sort-Object | Should -Be ($ships | Sort-Object) -Because 'a tag is not needed to read the projects'
    }

    It 'gives the files beside a project in the root to it, and those of a nested project to that project' {
        $hash = New-Change 'Ship the application' @{ 'Application.csproj' = '<Project />'; 'Program.cs' = 'new' }
        Get-Found $hash | Sort-Object | Should -Be 'Application.csproj', 'Program.cs'
        Get-Found (New-Change 'Change the host' @{ 'src/Host/Program.cs' = 'new' }) | Should -BeNullOrEmpty
        Get-Found (New-Change 'Change the guide' @{ 'docs/guide.txt' = 'new'; 'README.md' = 'new' }) | Should -BeNullOrEmpty
    }

    It 'counts a version in a central file only for a package that a shipped project references' {
        $versions = '<Project><ItemGroup><PackageVersion Include="Serilog" Version="{0}" /><PackageVersion Include="xunit.v3" Version="{1}" />{2}</ItemGroup></Project>'
        Get-Found (New-Change 'Update xUnit' @{ 'Directory.Packages.props' = $versions -f '4.0.0', '4.0.1', '' }) | Should -BeNullOrEmpty
        Get-Found (New-Change 'Use Verify' @{ 'Directory.Packages.props' = $versions -f '4.0.0', '4.0.1', '<PackageVersion Include="Verify" Version="1.0.0" />' }) | Should -BeNullOrEmpty
        Get-Found (New-Change 'Update Serilog' @{ 'Directory.Packages.props' = $versions -f '4.0.1', '4.0.1', '' }) | Should -Be 'Directory.Packages.props'
    }

    It 'counts a change of an imported build file unless it only changes comments or white space' {
        Get-Found (New-Change 'Explain' @{ 'build/Library.props' = "<Project>`n  <!-- Why. -->`n  <ItemGroup>`n    <AdditionalFiles Include=`"PublicAPI.txt`" />`n  </ItemGroup>`n</Project>" }) |
            Should -BeNullOrEmpty
        Get-Found (New-Change 'Document' @{ 'build/Library.props' = '<Project><PropertyGroup><GenerateDocumentationFile>true</GenerateDocumentationFile></PropertyGroup></Project>' }) |
            Should -Be 'build/Library.props'
    }

    It 'counts the folder that MigrationsDirectory names, without its tests' {
        New-Change 'Add migrations' @{
            'Migrations/Install.props' = '<Project><PropertyGroup><MigrationsDirectory Condition="''$(MigrationsDirectory)'' == ''''">$(MSBuildThisFileDirectory)</MigrationsDirectory></PropertyGroup></Project>'
            'src/Library/Library.csproj' = '<Project><Import Project="../../Migrations/Install.props" /></Project>'
        } | Out-Null
        Get-Found (New-Change 'Add a table' @{ 'Migrations/1.0-Current/tables.sql' = 'new' }) | Should -Be 'Migrations/1.0-Current/tables.sql'
        Get-Found (New-Change 'Test the table' @{ 'Migrations/Tests/TableTests.cs' = 'new' }) | Should -BeNullOrEmpty
    }

    It 'leaves out a change that a later commit undid' {
        $change = New-Change 'Change a file' @{ 'src/Package/Kept.cs' = 'second' }
        Get-Found $change | Should -Be 'src/Package/Kept.cs'
        $undo = New-Change 'Undo it' @{ 'src/Package/Kept.cs' = 'first' }
        & $script -Commits $change, $undo -Since 'v1.0.0' | Should -BeNullOrEmpty
    }

    It 'counts the removal of a shipped file and of a shipped project' {
        Get-Found (New-Change 'Remove a file' @{ 'src/Package/Kept.cs' = $null }) | Should -Be 'src/Package/Kept.cs'
        Get-Found (New-Change 'Remove a package' @{ 'tests/Testing/Testing.csproj' = $null }) | Should -Be 'tests/Testing/Testing.csproj'
    }

    It 'uses the given files in place of the projects' {
        $hash = New-Change 'Change both' @{ 'src/Package/Code.cs' = 'new'; 'scripts/build/bundle.js' = 'new' }
        Get-Found $hash @{ Since = 'v1.0.0'; Shipped = "scripts/**`n*.txt" } | Should -Be 'scripts/build/bundle.js'
        Get-Found $hash @{ Since = 'v1.0.0'; Shipped = '' } | Should -Be 'src/Package/Code.cs'
    }

    It 'checks each commit it is given and no other' {
        $first = New-Change 'First' @{ 'src/Package/A.cs' = 'new' }
        New-Change 'Second' @{ 'src/Package/B.cs' = 'new' } | Out-Null
        $third = New-Change 'Third' @{ 'src/Package/C.cs' = 'new' }
        (& $script -Commits $first, $third -Since 'v1.0.0').Subject | Should -Be 'First', 'Third'
        & $script -Commits @() | Should -BeNullOrEmpty
    }
}

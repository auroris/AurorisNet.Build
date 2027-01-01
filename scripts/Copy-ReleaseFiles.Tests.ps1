BeforeAll {
    $copy = Join-Path $PSScriptRoot 'Copy-ReleaseFiles.ps1'
    $test = Join-Path $PSScriptRoot 'Test-ReleaseFiles.ps1'
}

Describe 'Handing the files of a release to the publish job' {
    BeforeEach {
        $fixture = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path "$fixture/packages", "$fixture/assets" -Force | Out-Null
        Push-Location $fixture
        Set-Content -LiteralPath 'packages/Package.1.2.3.nupkg' 'package'
        Set-Content -LiteralPath 'packages/Package.1.2.3.snupkg' 'symbols'
        Set-Content -LiteralPath 'packages/notes.txt' 'notes'
        Set-Content -LiteralPath 'assets/Application-1.2.3.zip' 'application'
    }

    AfterEach { Pop-Location }

    It 'copies the named files into one folder and accepts them afterwards' {
        $checksums = & $copy -Files "packages/*.nupkg`npackages/*.snupkg`nassets/*.zip`nassets/Application-1.2.3.zip" -Destination 'release'
        (Get-ChildItem 'release').Name | Sort-Object | Should -Be 'Application-1.2.3.zip', 'Package.1.2.3.nupkg', 'Package.1.2.3.snupkg'
        $checksums.Count | Should -Be 3
        $checksums[0] | Should -BeExactly "$((Get-FileHash 'assets/Application-1.2.3.zip').Hash.ToLowerInvariant())  Application-1.2.3.zip"
        # A job output holds the lines as one text.
        { & $test -Folder 'release' -Checksums ($checksums -join "`n") 6>$null } | Should -Not -Throw
    }

    It 'stops at an entry that matches no file, and does without symbols' {
        { & $copy -Files "packages/*.nupkg`nassets/*.tar.gz" -Destination 'release' } | Should -Throw '*No file matches assets/*'
        Remove-Item 'packages/*.snupkg'
        & $copy -Files "packages/*.nupkg`npackages/*.snupkg" -Destination 'second' | Should -HaveCount 1
    }

    It 'refuses two files of one name and a folder that holds files' {
        Set-Content -LiteralPath 'assets/Package.1.2.3.nupkg' 'another'
        { & $copy -Files "packages/*.nupkg`nassets/*.nupkg" -Destination 'release' } | Should -Throw '*Two files are named Package.1.2.3.nupkg*'
        { & $copy -Files 'packages/*.nupkg' -Destination 'assets' } | Should -Throw '*is not empty*'
    }

    It 'refuses files that are not the ones handed over' {
        $checksums = & $copy -Files 'packages/*.nupkg', 'packages/*.snupkg' -Destination 'release'
        Set-Content -LiteralPath 'release/extra.nupkg' 'extra'
        { & $test -Folder 'release' -Checksums $checksums 6>$null } | Should -Throw '*did not hand over extra.nupkg*'
        Remove-Item 'release/extra.nupkg'
        Set-Content -LiteralPath 'release/Package.1.2.3.nupkg' 'changed'
        { & $test -Folder 'release' -Checksums $checksums 6>$null } | Should -Throw '*Package.1.2.3.nupkg is not the file*'
        Remove-Item 'release/Package.1.2.3.nupkg'
        { & $test -Folder 'release' -Checksums $checksums 6>$null } | Should -Throw '*missing: Package.1.2.3.nupkg.'
        { & $test -Folder 'release' -Checksums 'nothing' } | Should -Throw '*not a checksum line*'
    }
}

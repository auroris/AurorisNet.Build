BeforeAll {
    $script = Join-Path $PSScriptRoot 'Get-SigningFiles.ps1'
}

Describe 'Listing the files to sign' {
    BeforeEach {
        $publish = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $publish, (Join-Path $publish 'runtimes') | Out-Null
        foreach ($name in 'Example.exe', 'Example.dll', 'Example.Core.dll', 'Other.dll') {
            Set-Content -LiteralPath (Join-Path $publish $name) 'binary'
        }
    }

    It 'returns the full path of each named file, in the order given' {
        $files = @(& $script -Files (Join-Path $publish 'Example.exe'), (Join-Path $publish 'Example.dll'))
        $files | Should -Be @((Join-Path $publish 'Example.exe'), (Join-Path $publish 'Example.dll'))
    }

    It 'reads several entries from one value, one per line' {
        $files = @(& $script -Files "$(Join-Path $publish 'Example.exe')`n  $(Join-Path $publish 'Other.dll')`n")
        $files | Should -Be @((Join-Path $publish 'Example.exe'), (Join-Path $publish 'Other.dll'))
    }

    It 'expands a wildcard and lists a file once when two entries match it' {
        $files = @(& $script -Files (Join-Path $publish 'Example*.dll'), (Join-Path $publish 'Example.dll'))
        $files | Sort-Object | Should -Be @((Join-Path $publish 'Example.Core.dll'), (Join-Path $publish 'Example.dll'))
    }

    It 'leaves folders out of a wildcard match' {
        $files = @(& $script -Files (Join-Path $publish '*'))
        $files | Should -Not -Contain (Join-Path $publish 'runtimes')
        $files.Count | Should -Be 4
    }

    It 'resolves a relative entry against the current folder' {
        Push-Location $publish
        try { $files = @(& $script -Files 'Example.exe') }
        finally { Pop-Location }
        $files | Should -Be @(Join-Path $publish 'Example.exe')
    }

    It 'stops when an entry matches no file' {
        { & $script -Files (Join-Path $publish 'Example.exe'), (Join-Path $publish 'Missing.exe') } | Should -Throw '*No file matches*Missing.exe*'
    }

    It 'stops when an entry names a folder' {
        { & $script -Files (Join-Path $publish 'runtimes') } | Should -Throw '*No file matches*runtimes*'
    }

    It 'stops when no file is named' {
        { & $script -Files "`n" } | Should -Throw '*at least one file*'
    }

    It 'stops when a path holds a comma' {
        Set-Content -LiteralPath (Join-Path $publish 'One,Two.dll') 'binary'
        { & $script -Files (Join-Path $publish 'One*.dll') } | Should -Throw '*holds a comma*'
    }
}

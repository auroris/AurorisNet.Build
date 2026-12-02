BeforeAll {
    $wrapper = Join-Path $PSScriptRoot 'Invoke-SharedDotnet.ps1'
    $pwsh = (Get-Process -Id $PID).Path
}

Describe 'The shared dotnet wrapper' {
    It 'forwards switches and disables node reuse inside MSBuild' {
        $project = Join-Path $TestDrive 'probe.proj'
        Set-Content $project @'
<Project>
  <Target Name="Probe">
    <Error Condition="'$(MSBUILDDISABLENODEREUSE)' != '1'" Text="Node reuse is enabled" />
    <Message Importance="high" Text="received [$(ProbeValue)]" />
  </Target>
</Project>
'@
        $output = & $pwsh -NoProfile -File $wrapper msbuild $project -t:Probe '-p:ProbeValue=two words' -v:minimal
        $LASTEXITCODE | Should -Be 0
        ($output -join ' ') | Should -Match 'received \[two words\]'
        $output = & $wrapper msbuild $project -t:Probe -p:ProbeValue=unquoted -v:minimal
        $LASTEXITCODE | Should -Be 0
        ($output -join ' ') | Should -Match 'received \[unquoted\]'
        & $pwsh -NoProfile -File $wrapper build -h -o $TestDrive | Out-Null
        $LASTEXITCODE | Should -Be 0
    }

    It 'returns failure when dotnet fails' {
        & $pwsh -NoProfile -File $wrapper msbuild (Join-Path $TestDrive 'missing.proj') | Out-Null
        $LASTEXITCODE | Should -Not -Be 0
    }

    It 'returns failure when dotnet is missing' {
        $previousPath = $env:PATH
        try {
            $env:PATH = $TestDrive
            & $pwsh -NoProfile -File $wrapper --version 2>&1 | Out-Null
            $LASTEXITCODE | Should -Not -Be 0
        } finally {
            $env:PATH = $previousPath
        }
    }
}

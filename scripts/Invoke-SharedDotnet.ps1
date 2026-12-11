# Run from the checkout that owns the project or solution.
$dotnet = Get-Command dotnet -CommandType Application -ErrorAction Stop | Select-Object -First 1
$dotnetArgs = for ($i = 0; $i -lt $args.Count; $i++) {
    # PowerShell splits an unquoted -p:Name=Value at the colon when calling a script.
    if ($args[$i] -match '^-[\w-]+:$' -and $i + 1 -lt $args.Count) {
        $prefix = $args[$i]
        $i++
        $prefix + $args[$i]
    } else {
        $args[$i]
    }
}
$result = 1
$previous = $env:MSBUILDDISABLENODEREUSE
$previousSharedCompilation = $env:UseSharedCompilation
$lockName = if ($env:OS -eq 'Windows_NT') { 'Global\DRepoDotnetBuildLock' } else { 'DRepoDotnetBuildLock' }
$lock = [Threading.Mutex]::new($false, $lockName)
try {
    try { [void]$lock.WaitOne() } catch [Threading.AbandonedMutexException] { }
    try {
        $env:MSBUILDDISABLENODEREUSE = '1'
        $env:UseSharedCompilation = 'false'
        & $dotnet @dotnetArgs
        $result = $LASTEXITCODE
    } finally {
        $env:MSBUILDDISABLENODEREUSE = $previous
        $env:UseSharedCompilation = $previousSharedCompilation
        $lock.ReleaseMutex()
    }
} finally {
    $lock.Dispose()
}
exit $result

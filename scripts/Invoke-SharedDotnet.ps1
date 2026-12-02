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
$previous = $env:MSBUILDDISABLENODEREUSE
$lock = [Threading.Mutex]::new($false, 'DRepoDotnetBuildLock')
try {
    try { [void]$lock.WaitOne() } catch [Threading.AbandonedMutexException] { }
    try {
        $env:MSBUILDDISABLENODEREUSE = '1'
        & $dotnet @dotnetArgs
        $result = $LASTEXITCODE
    } finally {
        $env:MSBUILDDISABLENODEREUSE = $previous
        $lock.ReleaseMutex()
    }
} finally {
    $lock.Dispose()
}
exit $result

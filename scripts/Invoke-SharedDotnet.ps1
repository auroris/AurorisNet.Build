# Run from the checkout that owns the project or solution.
param([Parameter(ValueFromRemainingArguments)][string[]] $DotnetArguments)

$lock = [Threading.Mutex]::new($false, 'DRepoDotnetBuildLock')
try {
    try { [void]$lock.WaitOne() } catch [Threading.AbandonedMutexException] { }
    try {
        & dotnet @DotnetArguments
        $result = $LASTEXITCODE
    } finally {
        $lock.ReleaseMutex()
    }
} finally {
    $lock.Dispose()
}
exit $result

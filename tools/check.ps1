param([string]$Odin = 'odin', [switch]$SkipNativeExample, [string]$CacheRoot)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\bootstrap.ps1" -CacheRoot $CacheRoot
Initialize-AccessKitMsvcEnvironment
$Root = (Resolve-Path "$PSScriptRoot\..").Path
$Dependency = Get-AccessKitDependency -CacheRoot $CacheRoot
$IntegrityCache = Join-Path ([IO.Path]::GetTempPath()) ('odin-accesskit-integrity-' + [guid]::NewGuid().ToString('N'))
try {
    [IO.Directory]::CreateDirectory($IntegrityCache) | Out-Null
    Copy-Item -LiteralPath $Dependency.Archive -Destination (Join-Path $IntegrityCache 'accesskit-c-0.23.1.zip')
    $IntegrityDependency = Get-AccessKitDependency -CacheRoot $IntegrityCache
    $Manifest = Join-Path $PSScriptRoot 'accesskit-c-0.23.1-files.sha256'
    $ManifestRecord = @(Get-Content -LiteralPath $Manifest | Where-Object { $_.EndsWith('  lib/windows/x86_64/msvc/static/accesskit.lib', [StringComparison]::Ordinal) })
    if ($ManifestRecord.Count -ne 1 -or $ManifestRecord[0] -notmatch '^([0-9a-fA-F]{64})  ') {
        throw 'AccessKit extracted-file manifest is missing the Windows library hash.'
    }
    $ExpectedLibraryHash = $Matches[1].ToLowerInvariant()
    $LibraryStream = [IO.File]::Open($IntegrityDependency.Library, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try {
        $OriginalByte = $LibraryStream.ReadByte()
        if ($OriginalByte -lt 0) { throw 'AccessKit library unexpectedly has no bytes.' }
        $LibraryStream.Position = 0
        $LibraryStream.WriteByte([byte]($OriginalByte -bxor 0xff))
        $LibraryStream.Flush($true)
    } finally { $LibraryStream.Dispose() }
    $null = Get-AccessKitDependency -CacheRoot $IntegrityCache
    $ActualLibraryHash = (Get-FileHash -LiteralPath $IntegrityDependency.Library -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($ActualLibraryHash -ne $ExpectedLibraryHash) {
        throw 'AccessKit extracted-library corruption was not repaired from the verified archive.'
    }
    Write-Host 'AccessKit extracted-library corruption repaired from verified archive.'
} finally {
    $ResolvedIntegrityCache = [IO.Path]::GetFullPath($IntegrityCache)
    $TempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if (-not $ResolvedIntegrityCache.StartsWith($TempRoot, [StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid temporary AccessKit integrity cleanup path.' }
    Remove-Item -LiteralPath $ResolvedIntegrityCache -Recurse -Force
}
$Odin = (Get-Command $Odin -CommandType Application -ErrorAction Stop).Source
$Out = Join-Path $Root 'out'
New-Item -ItemType Directory -Force $Out | Out-Null
$PreviousLib = $env:LIB
$env:LIB = "$Out;$env:LIB"
Push-Location $Root
try {
    & cl /nologo /std:c11 /W4 /WX "/I$($Dependency.Root)\include" tests\abi_contract\accesskit_abi_contract.c "/Fo$Out\contract.obj" "/Fe$Out\contract.exe"
    if ($LASTEXITCODE) { throw 'C header contract compile failed' }
    & "$Out\contract.exe"
    if ($LASTEXITCODE) { throw 'C header contract failed' }
    & cl /nologo /std:c11 /W4 /WX "/I$($Dependency.Root)\include" /c tests\abi_contract\accesskit_abi_round_trip.c "/Fo$Out\round_trip.obj"
    if ($LASTEXITCODE) { throw 'C aggregate probe compile failed' }
    & lib /nologo "/OUT:$Out\odin_accesskit_abi_probe.lib" "$Out\round_trip.obj"
    if ($LASTEXITCODE) { throw 'C aggregate probe archive failed' }
    $GeneratorArguments = @('--check')
    if ($CacheRoot) { $GeneratorArguments += @('--cache-root', $CacheRoot) }
    & python tools/generate_constants.py @GeneratorArguments
    if ($LASTEXITCODE) { throw 'Generated enum coverage check failed' }
    $Arguments = @($Dependency.CompilerArguments)
    & $Odin check accesskit -no-entry-point "-collection:accesskit_c=$($Dependency.LibraryDirectory)"
    if ($LASTEXITCODE) { throw 'Binding check failed' }
    & $Odin test accesskit @Arguments "-out:$Out\accesskit_tests.exe"
    if ($LASTEXITCODE) { throw 'Binding tests failed' }
    # Build from outside this repository to detect hidden relative imports.
    $External = Join-Path ([IO.Path]::GetTempPath()) ('odin-accesskit-consumer-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $External | Out-Null
    try {
        Copy-Item examples\minimal_tree\main.odin $External
        Push-Location $External
        try {
            & $Odin build . "-collection:accesskit=$Root" @($Dependency.CompilerArguments) "-out:$External\consumer.exe"
            if ($LASTEXITCODE) { throw 'External consumer build failed' }
            & "$External\consumer.exe"
            if ($LASTEXITCODE) { throw 'External consumer failed' }
        } finally { Pop-Location; $env:LIB = $PreviousLib }
    } finally {
        $Resolved = [IO.Path]::GetFullPath($External)
        if (-not $Resolved.StartsWith([IO.Path]::GetFullPath([IO.Path]::GetTempPath()), [StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid temporary consumer cleanup path' }
        Remove-Item -LiteralPath $Resolved -Recurse -Force
    }
    if (-not $SkipNativeExample) {
        & $Odin build examples\windows "-collection:accesskit=$Root" @($Dependency.CompilerArguments) "-out:$Out\accesskit_windows.exe"
        if ($LASTEXITCODE) { throw 'Native example build failed' }
        & "$Out\accesskit_windows.exe" --smoke
        if ($LASTEXITCODE) { throw 'Native example smoke failed' }
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File examples/windows/verify-uia.ps1 -Executable "$Out\accesskit_windows.exe"
        if ($LASTEXITCODE) { throw 'Native UIA contract failed' }
    }
} finally { Pop-Location; $env:LIB = $PreviousLib }

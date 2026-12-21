param([string]$Odin = 'odin', [switch]$SkipNativeExample, [string]$CacheRoot, [ValidateRange(1, 100)][int]$UiaRuns = 3)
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
$Odin = (Get-Command $Odin -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$Out = Join-Path $Root 'out'
$SharedOut = Join-Path $Out 'shared'
New-Item -ItemType Directory -Force $Out | Out-Null
$PreviousLib = $env:LIB

# Report a missing DLL through the exit code instead of a system dialog. Child
# processes inherit this error mode.
Add-Type -Namespace OdinAccessKitCheck -Name NativeMethods -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetErrorMode(uint mode);'
$PreviousErrorMode = [OdinAccessKitCheck.NativeMethods]::SetErrorMode(0x8003)
$StatusDllNotFound = -1073741515 # 0xC0000135

function Assert-AccessKitImport {
    param([string]$Executable, [bool]$Shared)
    $Dependents = & dumpbin /nologo /dependents $Executable
    if ($LASTEXITCODE) { throw "dumpbin failed for '$Executable'" }
    $ImportsAccessKit = [bool]($Dependents | Where-Object { $_.Trim() -ieq 'accesskit.dll' })
    if ($ImportsAccessKit -ne $Shared) {
        $Expected = if ($Shared) { 'imports accesskit.dll' } else { 'links AccessKit statically' }
        throw "Expected '$Executable' to be built so it $Expected."
    }
}

# Build from outside this repository to detect hidden relative imports.
# Shared builds must fail to start without accesskit.dll beside them, which
# proves the DLL is resolved at load time, then run once it is copied there.
function Test-AccessKitExternalConsumer {
    param($Dependency)
    $External = Join-Path ([IO.Path]::GetTempPath()) ('odin-accesskit-consumer-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $External | Out-Null
    try {
        Copy-Item (Join-Path $Root 'examples\minimal_tree\main.odin') $External
        Push-Location $External
        try {
            $Consumer = Join-Path $External 'consumer.exe'
            & $Odin build . "-collection:accesskit=$Root" @($Dependency.CompilerArguments) "-out:$Consumer"
            if ($LASTEXITCODE) { throw "$($Dependency.Linkage) external consumer build failed" }
            Assert-AccessKitImport $Consumer ($Dependency.Linkage -eq 'Shared')
            if ($Dependency.Linkage -eq 'Shared') {
                & $Consumer
                if ($LASTEXITCODE -ne $StatusDllNotFound) {
                    throw "Shared external consumer started without accesskit.dll (exit $LASTEXITCODE)"
                }
                Copy-Item -LiteralPath $Dependency.RuntimeLibrary -Destination $External
                Write-Host 'Shared external consumer requires accesskit.dll at load time.'
            }
            & $Consumer
            if ($LASTEXITCODE) { throw "$($Dependency.Linkage) external consumer failed" }
        } finally { Pop-Location }
    } finally {
        $Resolved = [IO.Path]::GetFullPath($External)
        if (-not $Resolved.StartsWith([IO.Path]::GetFullPath([IO.Path]::GetTempPath()), [StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid temporary consumer cleanup path' }
        Remove-Item -LiteralPath $Resolved -Recurse -Force
    }
}

function Test-AccessKitNativeExample {
    param($Dependency, [string]$Directory)
    $Example = Join-Path $Directory 'accesskit_windows.exe'
    & $Odin build (Join-Path $Root 'examples\windows') "-collection:accesskit=$Root" @($Dependency.CompilerArguments) "-out:$Example"
    if ($LASTEXITCODE) { throw "$($Dependency.Linkage) native example build failed" }
    Assert-AccessKitImport $Example ($Dependency.Linkage -eq 'Shared')
    & $Example --smoke
    if ($LASTEXITCODE) { throw "$($Dependency.Linkage) native example smoke failed" }
    # UIA verification launches the example afresh each run; repeating it
    # catches intermittent failures that one run can miss.
    for ($Run = 1; $Run -le $UiaRuns; $Run++) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'examples\windows\verify-uia.ps1') -Executable $Example
        if ($LASTEXITCODE) { throw "$($Dependency.Linkage) native UIA contract failed on run $Run of $UiaRuns" }
    }
}

Push-Location $Root
try {
    $env:LIB = "$Out;$PreviousLib"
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
    & $Odin check accesskit -no-entry-point "-collection:accesskit_c=$($Dependency.LibraryDirectory)"
    if ($LASTEXITCODE) { throw 'Binding check failed' }

    # Static linkage, the default.
    & $Odin test accesskit @($Dependency.CompilerArguments) -keep-executable "-out:$Out\accesskit_tests.exe"
    if ($LASTEXITCODE) { throw 'Static binding tests failed' }
    Assert-AccessKitImport "$Out\accesskit_tests.exe" $false
    Test-AccessKitExternalConsumer $Dependency
    if (-not $SkipNativeExample) { Test-AccessKitNativeExample $Dependency $Out }

    # Shared linkage: the same tests against accesskit.dll, which is copied
    # beside each executable before it runs.
    $SharedDependency = Get-AccessKitDependency -CacheRoot $CacheRoot -Linkage Shared
    New-Item -ItemType Directory -Force $SharedOut | Out-Null
    Copy-Item -LiteralPath $SharedDependency.RuntimeLibrary -Destination $SharedOut -Force
    & $Odin check accesskit -no-entry-point @($SharedDependency.CompilerArguments)
    if ($LASTEXITCODE) { throw 'Shared binding check failed' }
    & $Odin test accesskit @($SharedDependency.CompilerArguments) -keep-executable "-out:$SharedOut\accesskit_tests.exe"
    if ($LASTEXITCODE) { throw 'Shared binding tests failed' }
    Assert-AccessKitImport "$SharedOut\accesskit_tests.exe" $true
    Test-AccessKitExternalConsumer $SharedDependency
    if (-not $SkipNativeExample) { Test-AccessKitNativeExample $SharedDependency $SharedOut }
} finally {
    Pop-Location
    $env:LIB = $PreviousLib
    [void][OdinAccessKitCheck.NativeMethods]::SetErrorMode($PreviousErrorMode)
}

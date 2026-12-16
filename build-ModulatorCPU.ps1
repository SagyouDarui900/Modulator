param(
    [string]$SdkPath = ""
)

$ErrorActionPreference = "Stop"

$SdkCommit = "a2bc80863d3a775e33b6bfeb9e3e0f1915a7f12e"

function Test-SdkDir {
    param([string]$Dir)
    if (-not $Dir) { return $false }
    return (Test-Path (Join-Path $Dir "filter2.h")) -and (Test-Path (Join-Path $Dir "module2.h"))
}

function Resolve-SdkDir {
    param([string]$Dir)
    if (-not $Dir) { return $null }
    if (Test-SdkDir $Dir) { return $Dir }
    $nested = Join-Path $Dir "include\aviutl2_sdk"
    if (Test-SdkDir $nested) { return $nested }
    return $null
}

$repoRoot = $PSScriptRoot
if (-not $repoRoot) {
    throw "PSScriptRoot is empty. Run this script from a file."
}

$sdk = Resolve-SdkDir $SdkPath
if (-not $sdk) { $sdk = Resolve-SdkDir $env:AVIUTL2_SDK }
if (-not $sdk) { $sdk = Resolve-SdkDir (Join-Path $repoRoot "aviutl2_sdk") }
if (-not $sdk) { $sdk = Resolve-SdkDir (Join-Path $repoRoot "external\aviutl2_sdk") }

if (-not $sdk) {
    $externalRoot = Join-Path $repoRoot "external"
    $mirrorDir = Join-Path $externalRoot "aviutl2_sdk_mirror"
    New-Item -ItemType Directory -Path $externalRoot -Force | Out-Null
    if (Test-Path (Join-Path $mirrorDir ".git")) {
        & git -C $mirrorDir fetch --quiet origin $SdkCommit
        if ($LASTEXITCODE -ne 0) { throw "Failed to fetch aviutl2_sdk_mirror." }
        & git -C $mirrorDir checkout --quiet $SdkCommit
        if ($LASTEXITCODE -ne 0) { throw "Failed to check out the pinned SDK commit." }
    } else {
        & git clone --quiet https://github.com/aviutl2/aviutl2_sdk_mirror.git $mirrorDir
        if ($LASTEXITCODE -ne 0) { throw "Failed to clone aviutl2_sdk_mirror." }
        & git -C $mirrorDir checkout --quiet $SdkCommit
        if ($LASTEXITCODE -ne 0) { throw "Failed to check out the pinned SDK commit." }
    }
    $sdk = Resolve-SdkDir $mirrorDir
}

if (-not $sdk) {
    throw "aviutl2_sdk was not found. Pass -SdkPath or set the AVIUTL2_SDK environment variable."
}

Write-Host "Using aviutl2_sdk at: $sdk" -ForegroundColor Cyan

if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) {
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $vcvars = $null
    if (Test-Path $vswhere) {
        $vsPath = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        if ($vsPath) {
            $candidate = Join-Path $vsPath "VC\Auxiliary\Build\vcvars64.bat"
            if (Test-Path $candidate) { $vcvars = $candidate }
        }
    }

    if ($vcvars) {
        Write-Host "Setting up MSVC environment using: $vcvars" -ForegroundColor Cyan
        $tempScript = Join-Path ([System.IO.Path]::GetTempPath()) ("ModulatorVcvars-" + [System.Guid]::NewGuid().ToString("N") + ".cmd")
        try {
            "@echo off`r`ncall `"$vcvars`" > nul`r`nset" | Out-File -FilePath $tempScript -Encoding ascii
            cmd.exe /c $tempScript | ForEach-Object {
                if ($_ -match '^(.*?)=(.*)$') {
                    [System.Environment]::SetEnvironmentVariable($matches[1], $matches[2], "Process")
                }
            }
        } finally {
            Remove-Item -LiteralPath $tempScript -Force -ErrorAction SilentlyContinue
        }
    }
}

if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) {
    throw "cl.exe was not found. Install Visual Studio C++ build tools or run in a Visual Studio x64 command prompt."
}

$source = Join-Path $repoRoot "Modulator.cpp"
$output = Join-Path $repoRoot "Modulator.mod2"
$build = Join-Path ([System.IO.Path]::GetTempPath()) ("ModulatorBuild-" + [System.Guid]::NewGuid().ToString("N"))

New-Item -ItemType Directory -Path $build | Out-Null

try {
    & cl.exe /nologo /std:c++17 /EHsc /utf-8 /DUNICODE /D_UNICODE /O2 /Oi /Gy /MT /W4 /permissive- /LD `
        ("/I" + $sdk) `
        ("/Fo" + (Join-Path $build "Modulator.obj")) `
        $source `
        /link `
        /OPT:REF /OPT:ICF `
        ("/OUT:" + (Join-Path $build "Modulator.mod2")) `
        ("/IMPLIB:" + (Join-Path $build "Modulator.lib"))

    if ($LASTEXITCODE -ne 0) {
        throw "Modulator.mod2 build failed."
    }

    $built = Join-Path $build "Modulator.mod2"
    if (-not (Test-Path $built) -or (Get-Item $built).Length -eq 0) {
        throw "Build output Modulator.mod2 was not created."
    }

    Copy-Item -LiteralPath $built -Destination $output -Force
    Write-Host "Build succeeded -> $output" -ForegroundColor Green
}
finally {
    Remove-Item -LiteralPath $build -Recurse -Force -ErrorAction SilentlyContinue
}

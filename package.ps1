$ErrorActionPreference = "Stop"

$repoRoot = $PSScriptRoot
if (-not $repoRoot) {
    throw "PSScriptRoot is empty. Run this script from a file."
}

$mod2 = Join-Path $repoRoot "Modulator.mod2"
$cpp = Join-Path $repoRoot "Modulator.cpp"
$needBuild = $false
if (-not (Test-Path $mod2)) {
    $needBuild = $true
} elseif ((Get-Item $cpp).LastWriteTimeUtc -gt (Get-Item $mod2).LastWriteTimeUtc) {
    $needBuild = $true
}

if ($needBuild) {
    & (Join-Path $repoRoot "build-ModulatorCPU.ps1")
}

$distDir = Join-Path $repoRoot "dist"
$zipPath = Join-Path $distDir "Modulator.zip"
$staging = Join-Path $distDir "staging"

if (Test-Path $staging) {
    Remove-Item -LiteralPath $staging -Recurse -Force
}
New-Item -ItemType Directory -Path $staging -Force | Out-Null

$files = @("Modulator.anm2", "Modulator.mod2", "LICENSE", "Modulator_LICENSE.txt", "README.md")
foreach ($name in $files) {
    $src = Join-Path $repoRoot $name
    if (-not (Test-Path $src)) {
        throw "Required file was not found: $name"
    }
    Copy-Item -LiteralPath $src -Destination (Join-Path $staging $name)
}

if (Test-Path $zipPath) {
    Remove-Item -LiteralPath $zipPath -Force
}

Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::Open($zipPath, [System.IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($name in $files) {
        [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $zip, (Join-Path $staging $name), $name,
            [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null
    }
} finally {
    $zip.Dispose()
}

$check = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
try {
    $entries = @($check.Entries | ForEach-Object { $_.FullName })
} finally {
    $check.Dispose()
}
if (($entries -join ",") -ne ($files -join ",")) {
    throw "Zip entries do not match the expected file list: $($entries -join ', ')"
}

Remove-Item -LiteralPath $staging -Recurse -Force

$hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
Write-Host "Package created: $zipPath" -ForegroundColor Green
Write-Host "SHA256: $hash"
Write-Host "Contents:"
$entries | ForEach-Object { Write-Host "  $_" }

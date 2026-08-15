[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BundleDir,
    [Parameter(Mandatory = $true)]
    [string]$CliPath,
    [Parameter(Mandatory = $true)]
    [string]$OutputDir,
    [Parameter(Mandatory = $true)]
    [string]$Version,
    [Parameter(Mandatory = $true)]
    [string]$Architecture,
    [Parameter(Mandatory = $true)]
    [long]$SourceDateEpoch,
    [Parameter(Mandatory = $true)]
    [string]$GitSha,
    [Parameter(Mandatory = $true)]
    [string]$FlutterVersion
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ($Version -notmatch '^[0-9A-Za-z][0-9A-Za-z._+-]*$') {
    throw "Unsafe package version: $Version"
}
if ($Architecture -notmatch '^[0-9A-Za-z_-]+$') {
    throw "Unsafe package architecture: $Architecture"
}

$resolvedBundle = (Resolve-Path -LiteralPath $BundleDir).Path
$resolvedCli = (Resolve-Path -LiteralPath $CliPath).Path
if (-not (Test-Path -LiteralPath (Join-Path $resolvedBundle "stitcher.exe") -PathType Leaf)) {
    throw "The Flutter Windows bundle does not contain stitcher.exe: $resolvedBundle"
}
if (-not (Test-Path -LiteralPath (Join-Path $resolvedBundle "data") -PathType Container)) {
    throw "The Flutter Windows bundle does not contain its data directory: $resolvedBundle"
}
if (-not (Test-Path -LiteralPath $resolvedCli -PathType Leaf)) {
    throw "The release CLI does not exist: $resolvedCli"
}

# 7-Zip 26 ships 7zz.exe as the full console tool while its 7z.exe wrapper
# only supports a limited command set, and runner images may ship only the
# wrapper. bsdtar (tar.exe) ships with Windows Server and creates zip
# archives with full control, so it is the one archiver this recipe needs.
$tar = Get-Command tar.exe -ErrorAction Stop
$resolvedOutput = [System.IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Force -Path $resolvedOutput | Out-Null

$stageRoot = Join-Path $env:RUNNER_TEMP "stitcher-package-$PID"
$packageRoot = Join-Path $stageRoot "CrossPlatformStitch"
$archiveName = "stitcher-$Version-windows-$Architecture.zip"
$archivePath = Join-Path $resolvedOutput $archiveName
$temporaryArchive = "$archivePath.tmp"
$timestamp = [DateTimeOffset]::FromUnixTimeSeconds($SourceDateEpoch).UtcDateTime
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

try {
    New-Item -ItemType Directory -Force -Path $packageRoot | Out-Null
    Copy-Item -Path (Join-Path $resolvedBundle "*") -Destination $packageRoot -Recurse -Force
    Copy-Item -LiteralPath $resolvedCli -Destination (Join-Path $packageRoot "stitch-cli.exe") -Force
    $repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
    Copy-Item -LiteralPath (Join-Path $repoRoot "LICENSE") -Destination (Join-Path $packageRoot "LICENSE") -Force

    $metadata = @(
        "Product: Cross-Platform Stitch"
        "Version: $Version"
        "Commit: $GitSha"
        "Platform: windows-$Architecture"
        "Source-Date-Epoch: $SourceDateEpoch"
        "Flutter: $FlutterVersion"
        "Privacy-Policy: https://github.com/fs10102020/stitcher/blob/main/PRIVACY.md"
        "Checksum-Manifest: https://github.com/fs10102020/stitcher/releases/download/v$Version/stitcher-$Version-SHA256SUMS.txt"
        "SBOM: https://github.com/fs10102020/stitcher/releases/download/v$Version/stitcher-$Version-sbom.cdx.json"
        "Provenance: https://github.com/fs10102020/stitcher/releases/download/v$Version/stitcher-$Version-provenance.json"
        ""
    ) -join "`n"
    [System.IO.File]::WriteAllText(
        (Join-Path $packageRoot "BUILD-METADATA.txt"),
        $metadata,
        $utf8NoBom
    )

    Get-ChildItem -LiteralPath $stageRoot -Recurse -Force | ForEach-Object {
        $_.CreationTimeUtc = $timestamp
        $_.LastAccessTimeUtc = $timestamp
        $_.LastWriteTimeUtc = $timestamp
    }
    (Get-Item -LiteralPath $stageRoot).CreationTimeUtc = $timestamp
    (Get-Item -LiteralPath $stageRoot).LastAccessTimeUtc = $timestamp
    (Get-Item -LiteralPath $stageRoot).LastWriteTimeUtc = $timestamp

    Remove-Item -LiteralPath $temporaryArchive -Force -ErrorAction SilentlyContinue
    Push-Location $stageRoot
    try {
        & $tar.Source --format zip -c -f $temporaryArchive CrossPlatformStitch
        if ($LASTEXITCODE -ne 0) {
            throw "tar failed to create the release package."
        }
    }
    finally {
        Pop-Location
    }

    Move-Item -LiteralPath $temporaryArchive -Destination $archivePath -Force
    $hash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
    [System.IO.File]::WriteAllText(
        "$archivePath.sha256",
        "$hash  $archiveName`n",
        $utf8NoBom
    )

    & $tar.Source -t -f $archivePath *> $null
    if ($LASTEXITCODE -ne 0) {
        throw "tar validation failed for $archivePath."
    }
    Write-Host "Created $archivePath"
}
finally {
    if (Test-Path -LiteralPath $stageRoot) {
        Remove-Item -LiteralPath $stageRoot -Recurse -Force
    }
    if (Test-Path -LiteralPath $temporaryArchive) {
        Remove-Item -LiteralPath $temporaryArchive -Force
    }
}

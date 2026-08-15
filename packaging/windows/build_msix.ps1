[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)] [string]$BundleDir,
    [Parameter(Mandatory = $true)] [string]$CliPath,
    [Parameter(Mandatory = $true)] [string]$OutputDir,
    [Parameter(Mandatory = $true)] [string]$Version,
    [Parameter(Mandatory = $true)] [string]$Architecture,
    [Parameter(Mandatory = $true)] [long]$SourceDateEpoch,
    [Parameter(Mandatory = $true)] [string]$GitSha,
    [Parameter(Mandatory = $true)] [string]$FlutterVersion,
    [Parameter(Mandatory = $true)] [string]$IdentityName,
    [Parameter(Mandatory = $true)] [string]$CertificatePath,
    [Parameter(Mandatory = $true)] [string]$CertificatePassword,
    [string]$PublisherDisplayName = "",
    [string]$TimestampUrl = "https://timestamp.digicert.com",
    [string]$MakeAppxPath = "",
    [string]$SignToolPath = "",
    [string]$IconPath = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Resolve-WindowsSdkTool([string]$ToolName, [string]$ExplicitPath) {
    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath)) {
        $resolved = (Resolve-Path -LiteralPath $ExplicitPath).Path
        if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
            throw "$ToolName does not exist: $resolved"
        }
        return $resolved
    }

    $sdkRoot = Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\bin"
    if (-not (Test-Path -LiteralPath $sdkRoot -PathType Container)) {
        throw "The Windows SDK bin directory is unavailable: $sdkRoot"
    }
    $candidates = @(
        Get-ChildItem -LiteralPath $sdkRoot -Filter $ToolName -File -Recurse |
            Where-Object { $_.DirectoryName -match '[\\/]x64$' } |
            Sort-Object -Property @{ Expression = {
                try { [version]$_.Directory.Parent.Name } catch { [version]'0.0' }
            } } -Descending
    )
    if ($candidates.Count -eq 0) {
        throw "$ToolName was not found in the installed Windows SDK."
    }
    return $candidates[0].FullName
}

function ConvertTo-XmlAttribute([string]$Value) {
    return [System.Security.SecurityElement]::Escape($Value)
}

function Write-Logo(
    [System.Drawing.Image]$Source,
    [int]$Width,
    [int]$Height,
    [string]$Path
) {
    $bitmap = [System.Drawing.Bitmap]::new(
        $Width,
        $Height,
        [System.Drawing.Imaging.PixelFormat]::Format32bppArgb
    )
    try {
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        try {
            $graphics.Clear([System.Drawing.Color]::Transparent)
            $graphics.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
            $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
            $size = [Math]::Min($Width, $Height)
            $x = [int](($Width - $size) / 2)
            $y = [int](($Height - $size) / 2)
            $graphics.DrawImage($Source, $x, $y, $size, $size)
        }
        finally {
            $graphics.Dispose()
        }
        $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    }
    finally {
        $bitmap.Dispose()
    }
}

if ($Version -notmatch '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$') {
    throw "Version must be semantic version syntax without a leading v: $Version"
}
$major = [int]$Matches[1]
$minor = [int]$Matches[2]
$patch = [int]$Matches[3]
$suffix = if ($Matches[4]) { $Matches[4] } elseif ($Matches[5]) { "+$($Matches[5])" } else { "" }
foreach ($component in @($major, $minor, $patch)) {
    if ($component -gt 65535) {
        throw "MSIX version components must be no greater than 65535: $Version"
    }
}
if ([string]::IsNullOrEmpty($suffix)) {
    $revision = 65535
}
else {
    if ($suffix -notmatch '^(alpha|beta|rc)(?:\.([0-9]+))?$') {
        throw "MSIX prerelease suffix must be alpha, beta, or rc with an optional numeric sequence: $suffix"
    }
    $stage = $Matches[1]
    $sequence = if ($Matches[2]) { [int]$Matches[2] } else { 0 }
    if ($sequence -gt 9999) { throw "MSIX prerelease sequence must be no greater than 9999: $suffix" }
    $base = switch ($stage) {
        "alpha" { 1 }
        "beta" { 10001 }
        "rc" { 20001 }
        default { throw "Unsupported MSIX prerelease stage: $stage" }
    }
    $revision = $base + $sequence
}
$packageVersion = "$major.$minor.$patch.$revision"

if ($Architecture -ne "x86_64") { throw "MSIX release packaging currently supports x86_64 only." }
if ($SourceDateEpoch -lt 0) { throw "SourceDateEpoch must be non-negative." }
if ($IdentityName -notmatch '^[A-Za-z0-9.-]{3,50}$') {
    throw "IdentityName must be the reserved 3-50 character MSIX package identity."
}
if ($TimestampUrl -notmatch '^https://') { throw "TimestampUrl must use HTTPS." }

$resolvedBundle = (Resolve-Path -LiteralPath $BundleDir).Path
$resolvedCli = (Resolve-Path -LiteralPath $CliPath).Path
$resolvedCertificate = (Resolve-Path -LiteralPath $CertificatePath).Path
if (-not (Test-Path -LiteralPath (Join-Path $resolvedBundle "stitcher.exe") -PathType Leaf)) { throw "Flutter Windows bundle is missing stitcher.exe." }
if (-not (Test-Path -LiteralPath (Join-Path $resolvedBundle "data") -PathType Container)) { throw "Flutter Windows bundle is missing data/." }
if (-not (Test-Path -LiteralPath $resolvedCli -PathType Leaf)) { throw "Release CLI is missing: $resolvedCli" }
if (-not (Test-Path -LiteralPath $resolvedCertificate -PathType Leaf)) { throw "Signing certificate is missing: $resolvedCertificate" }

if ([string]::IsNullOrWhiteSpace($IconPath)) {
    $IconPath = Join-Path $PSScriptRoot "..\..\apps\stitcher\windows\runner\resources\app_icon.ico"
}
$resolvedIcon = (Resolve-Path -LiteralPath $IconPath).Path
$makeAppx = Resolve-WindowsSdkTool "makeappx.exe" $MakeAppxPath
$signTool = Resolve-WindowsSdkTool "signtool.exe" $SignToolPath

$certificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new(
    $resolvedCertificate,
    $CertificatePassword,
    [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet
)
try {
    if (-not $certificate.HasPrivateKey) { throw "The MSIX signing certificate has no private key." }
    $now = [DateTime]::UtcNow
    if ($now -lt $certificate.NotBefore.ToUniversalTime() -or $now -gt $certificate.NotAfter.ToUniversalTime()) {
        throw "The MSIX signing certificate is not currently valid."
    }
    $codeSigningOid = "1.3.6.1.5.5.7.3.3"
    $ekuExtensions = @($certificate.Extensions | Where-Object {
        $_ -is [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]
    })
    if ($ekuExtensions.Count -gt 0) {
        $hasCodeSigning = $false
        foreach ($eku in $ekuExtensions) {
            if (@($eku.EnhancedKeyUsages | Where-Object { $_.Value -eq $codeSigningOid }).Count -gt 0) {
                $hasCodeSigning = $true
            }
        }
        if (-not $hasCodeSigning) { throw "The MSIX certificate is not valid for code signing." }
    }
    $publisher = $certificate.Subject
    if ([string]::IsNullOrWhiteSpace($PublisherDisplayName)) {
        $PublisherDisplayName = $certificate.GetNameInfo(
            [System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName,
            $false
        )
    }
}
finally {
    $certificate.Dispose()
}

$resolvedOutput = [System.IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Force -Path $resolvedOutput | Out-Null
$stageRoot = Join-Path $env:RUNNER_TEMP "stitcher-msix-$PID"
$packageRoot = Join-Path $stageRoot "package"
$assetsDir = Join-Path $packageRoot "Assets"
$validationRoot = Join-Path $stageRoot "validation"
$packageName = "stitcher-$Version-windows-$Architecture.msix"
$packagePath = Join-Path $resolvedOutput $packageName
$temporaryPackage = Join-Path $resolvedOutput ".$packageName.unsigned.msix"
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$timestamp = [DateTimeOffset]::FromUnixTimeSeconds($SourceDateEpoch).UtcDateTime

try {
    New-Item -ItemType Directory -Force -Path $packageRoot, $assetsDir | Out-Null
    Copy-Item -Path (Join-Path $resolvedBundle "*") -Destination $packageRoot -Recurse -Force
    Copy-Item -LiteralPath $resolvedCli -Destination (Join-Path $packageRoot "stitch-cli.exe") -Force

    Add-Type -AssemblyName System.Drawing
    $icon = [System.Drawing.Icon]::new($resolvedIcon, 256, 256)
    try {
        $sourceImage = $icon.ToBitmap()
        try {
            Write-Logo $sourceImage 44 44 (Join-Path $assetsDir "Square44x44Logo.png")
            Write-Logo $sourceImage 150 150 (Join-Path $assetsDir "Square150x150Logo.png")
            Write-Logo $sourceImage 310 150 (Join-Path $assetsDir "Wide310x150Logo.png")
            Write-Logo $sourceImage 310 310 (Join-Path $assetsDir "Square310x310Logo.png")
            Write-Logo $sourceImage 50 50 (Join-Path $assetsDir "StoreLogo.png")
        }
        finally { $sourceImage.Dispose() }
    }
    finally { $icon.Dispose() }

    $templatePath = Join-Path $PSScriptRoot "AppxManifest.xml.in"
    $manifest = [System.IO.File]::ReadAllText($templatePath)
    $manifest = $manifest.Replace("@@IDENTITY_NAME@@", (ConvertTo-XmlAttribute $IdentityName))
    $manifest = $manifest.Replace("@@PUBLISHER@@", (ConvertTo-XmlAttribute $publisher))
    $manifest = $manifest.Replace("@@PACKAGE_VERSION@@", $packageVersion)
    $manifest = $manifest.Replace("@@PUBLISHER_DISPLAY_NAME@@", (ConvertTo-XmlAttribute $PublisherDisplayName))
    if ($manifest.Contains("@@")) { throw "The generated AppxManifest still contains a template token." }
    [System.IO.File]::WriteAllText((Join-Path $packageRoot "AppxManifest.xml"), $manifest, $utf8NoBom)

    $metadata = @(
        "Product: Cross-Platform Stitch"
        "Version: $Version"
        "MSIX-Version: $packageVersion"
        "Identity: $IdentityName"
        "Publisher: $publisher"
        "Commit: $GitSha"
        "Platform: windows-$Architecture-msix"
        "Source-Date-Epoch: $SourceDateEpoch"
        "Flutter: $FlutterVersion"
        "Privacy-Policy: https://github.com/fs10102020/stitcher/blob/main/PRIVACY.md"
        "Checksum-Manifest: https://github.com/fs10102020/stitcher/releases/download/v$Version/stitcher-$Version-SHA256SUMS.txt"
        "SBOM: https://github.com/fs10102020/stitcher/releases/download/v$Version/stitcher-$Version-sbom.cdx.json"
        "Provenance: https://github.com/fs10102020/stitcher/releases/download/v$Version/stitcher-$Version-provenance.json"
        ""
    ) -join "`n"
    [System.IO.File]::WriteAllText((Join-Path $packageRoot "BUILD-METADATA.txt"), $metadata, $utf8NoBom)

    Get-ChildItem -LiteralPath $packageRoot -Recurse -Force | ForEach-Object {
        $_.CreationTimeUtc = $timestamp
        $_.LastAccessTimeUtc = $timestamp
        $_.LastWriteTimeUtc = $timestamp
    }
    (Get-Item -LiteralPath $packageRoot).CreationTimeUtc = $timestamp
    (Get-Item -LiteralPath $packageRoot).LastAccessTimeUtc = $timestamp
    (Get-Item -LiteralPath $packageRoot).LastWriteTimeUtc = $timestamp

    Remove-Item -LiteralPath $temporaryPackage, $packagePath -Force -ErrorAction SilentlyContinue
    # /nv is deliberately omitted so MakeAppx performs its full semantic validation.
    & $makeAppx pack /v /o /h SHA256 /d $packageRoot /p $temporaryPackage
    if ($LASTEXITCODE -ne 0) { throw "MakeAppx failed to create the MSIX package." }

    & $signTool sign /fd SHA256 /f $resolvedCertificate /p $CertificatePassword /tr $TimestampUrl /td SHA256 /v $temporaryPackage
    if ($LASTEXITCODE -ne 0) { throw "SignTool failed to sign the MSIX package." }
    & $signTool verify /pa /all /v $temporaryPackage
    if ($LASTEXITCODE -ne 0) { throw "SignTool could not verify the signed MSIX package." }

    New-Item -ItemType Directory -Force -Path $validationRoot | Out-Null
    & $makeAppx unpack /o /p $temporaryPackage /d $validationRoot
    if ($LASTEXITCODE -ne 0) { throw "MakeAppx could not unpack the signed MSIX package." }
    foreach ($required in @(
        "AppxManifest.xml",
        "AppxSignature.p7x",
        "stitcher.exe",
        "stitch-cli.exe",
        "Assets\Square44x44Logo.png",
        "Assets\Square150x150Logo.png"
    )) {
        if (-not (Test-Path -LiteralPath (Join-Path $validationRoot $required) -PathType Leaf)) {
            throw "The generated MSIX package is missing $required."
        }
    }
    [xml]$unpackedManifest = Get-Content -LiteralPath (Join-Path $validationRoot "AppxManifest.xml") -Raw
    $identity = $unpackedManifest.Package.Identity
    if ($identity.Name -ne $IdentityName -or $identity.Publisher -ne $publisher -or $identity.Version -ne $packageVersion) {
        throw "The packed MSIX identity does not match the requested release identity."
    }

    Move-Item -LiteralPath $temporaryPackage -Destination $packagePath -Force
    $hash = (Get-FileHash -LiteralPath $packagePath -Algorithm SHA256).Hash.ToLowerInvariant()
    [System.IO.File]::WriteAllText("$packagePath.sha256", "$hash  $packageName`n", $utf8NoBom)
    Write-Host "Created signed MSIX package $packagePath"
}
finally {
    if (Test-Path -LiteralPath $stageRoot) { Remove-Item -LiteralPath $stageRoot -Recurse -Force }
    if (Test-Path -LiteralPath $temporaryPackage) { Remove-Item -LiteralPath $temporaryPackage -Force }
}

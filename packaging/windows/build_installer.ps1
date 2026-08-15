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
    [Parameter(Mandatory = $true)] [string]$CertificatePath,
    [Parameter(Mandatory = $true)] [string]$CertificatePassword,
    [string]$TimestampUrl = "https://timestamp.digicert.com",
    [string]$InnoSetupPath = "",
    [string]$SignToolPath = ""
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

if ($Version -notmatch '^[0-9A-Za-z][0-9A-Za-z._+-]*$') { throw "Unsafe package version: $Version" }
if ($Architecture -notmatch '^[0-9A-Za-z_-]+$') { throw "Unsafe package architecture: $Architecture" }
if ($SourceDateEpoch -lt 0) { throw "SourceDateEpoch must be non-negative." }
if ($TimestampUrl -notmatch '^https://') { throw "TimestampUrl must use HTTPS." }

$resolvedBundle = (Resolve-Path -LiteralPath $BundleDir).Path
$resolvedCli = (Resolve-Path -LiteralPath $CliPath).Path
$resolvedCertificate = (Resolve-Path -LiteralPath $CertificatePath).Path
if (-not (Test-Path -LiteralPath (Join-Path $resolvedBundle "stitcher.exe") -PathType Leaf)) { throw "Flutter Windows bundle is missing stitcher.exe." }
if (-not (Test-Path -LiteralPath (Join-Path $resolvedBundle "data") -PathType Container)) { throw "Flutter Windows bundle is missing data/." }
if (-not (Test-Path -LiteralPath $resolvedCli -PathType Leaf)) { throw "Release CLI is missing: $resolvedCli" }
if (-not (Test-Path -LiteralPath $resolvedCertificate -PathType Leaf)) { throw "Signing certificate is missing: $resolvedCertificate" }

if ([string]::IsNullOrWhiteSpace($InnoSetupPath)) {
    $candidate = Get-Command iscc -ErrorAction SilentlyContinue
    if ($null -ne $candidate) { $InnoSetupPath = $candidate.Source }
    else {
        $default = Join-Path ${env:ProgramFiles(x86)} "Inno Setup 6\ISCC.exe"
        if (Test-Path -LiteralPath $default) { $InnoSetupPath = $default }
    }
}
if ([string]::IsNullOrWhiteSpace($InnoSetupPath) -or -not (Test-Path -LiteralPath $InnoSetupPath -PathType Leaf)) {
    throw "Inno Setup ISCC.exe was not found. Install Inno Setup or pass -InnoSetupPath."
}
$signTool = Resolve-WindowsSdkTool "signtool.exe" $SignToolPath

$certificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new(
    $resolvedCertificate,
    $CertificatePassword,
    [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet
)
try {
    if (-not $certificate.HasPrivateKey) { throw "The installer signing certificate has no private key." }
    $now = [DateTime]::UtcNow
    if ($now -lt $certificate.NotBefore.ToUniversalTime() -or $now -gt $certificate.NotAfter.ToUniversalTime()) {
        throw "The installer signing certificate is not currently valid."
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
        if (-not $hasCodeSigning) { throw "The installer certificate is not valid for code signing." }
    }
}
finally {
    $certificate.Dispose()
}

$resolvedOutput = [System.IO.Path]::GetFullPath($OutputDir)
$stageRoot = Join-Path $env:RUNNER_TEMP "stitcher-installer-$PID"
$stageDir = Join-Path $stageRoot "source"
$installerScript = Join-Path $PSScriptRoot "installer.iss"
$archiveName = "stitcher-$Version-windows-$Architecture-setup.exe"
$archivePath = Join-Path $resolvedOutput $archiveName
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

try {
    New-Item -ItemType Directory -Force -Path $stageDir, $resolvedOutput | Out-Null
    Copy-Item -Path (Join-Path $resolvedBundle "*") -Destination $stageDir -Recurse -Force
    Copy-Item -LiteralPath $resolvedCli -Destination (Join-Path $stageDir "stitch-cli.exe") -Force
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
        "Installer: Inno Setup (Authenticode signed)"
        ""
    ) -join "`n"
    [System.IO.File]::WriteAllText((Join-Path $stageDir "BUILD-METADATA.txt"), $metadata, $utf8NoBom)

    Remove-Item -LiteralPath $archivePath -Force -ErrorAction SilentlyContinue
    & $InnoSetupPath "/DAppVersion=$Version" "/DSourceDir=$stageDir" "/DOutputDir=$resolvedOutput" $installerScript
    if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed with exit code $LASTEXITCODE." }
    if (-not (Test-Path -LiteralPath $archivePath -PathType Leaf)) { throw "Installer was not created: $archivePath" }

    & $signTool sign /fd SHA256 /f $resolvedCertificate /p $CertificatePassword /tr $TimestampUrl /td SHA256 /v $archivePath
    if ($LASTEXITCODE -ne 0) { throw "SignTool failed to sign and timestamp the installer." }
    & $signTool verify /pa /all /v $archivePath
    if ($LASTEXITCODE -ne 0) { throw "SignTool could not verify the signed installer." }
    $authenticode = Get-AuthenticodeSignature -LiteralPath $archivePath
    if ($authenticode.SignatureType -ne "Authenticode") {
        throw "The installer does not contain an embedded Authenticode signature."
    }
    if ($null -eq $authenticode.TimeStamperCertificate) {
        throw "The installer Authenticode signature is not timestamped."
    }

    $hash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
    [System.IO.File]::WriteAllText("$archivePath.sha256", "$hash  $archiveName`n", $utf8NoBom)
    Write-Host "Created signed and timestamped installer $archivePath"
}
finally {
    if (Test-Path -LiteralPath $stageRoot) { Remove-Item -LiteralPath $stageRoot -Recurse -Force }
}

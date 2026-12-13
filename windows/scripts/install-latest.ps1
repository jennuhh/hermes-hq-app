<#
.SYNOPSIS
Installs or updates Hermes HQ for Windows from the latest GitHub Release.

.DESCRIPTION
Downloads the matching architecture zip (win-x64 or win-arm64) from
mrcharlesiv/hermes-hq-app GitHub Releases, enforces mandatory SHA-256 checksum
verification against SHA256SUMS.txt, safely extracts the archive with Zip Slip /
size / symlink checks, verifies the Windows Authenticode signature on HermesHQ.exe,
installs into %LOCALAPPDATA%\Programs\HermesHQ (so future in-app updates work
without admin rights), and creates a Start Menu shortcut.

.EXAMPLE
Invoke-WebRequest -Uri https://raw.githubusercontent.com/mrcharlesiv/hermes-hq-app/main/windows/scripts/install-latest.ps1 -OutFile install-latest.ps1
# Inspect install-latest.ps1 before running:
.\install-latest.ps1
#>
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Programs\HermesHQ'),
    [string]$Tag = '',
    [switch]$NoLaunch
)

$ErrorActionPreference = 'Stop'
$repo = 'mrcharlesiv/hermes-hq-app'
$arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'win-arm64' } else { 'win-x64' }
$assetName = "HermesHQ-$arch.zip"
$headers = @{
    'User-Agent' = 'HermesHQ-Windows-Installer'
    'Accept'     = 'application/vnd.github+json'
}

$allowedHosts = @(
    'github.com',
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
    'api.github.com'
)

function Assert-AllowedGitHubUrl {
    param([string]$Url, [string]$Label)
    if ([string]::IsNullOrWhiteSpace($Url)) {
        throw "Missing $Label URL."
    }
    $trimmed = $Url.Trim()
    $uri = $null
    if (-not [Uri]::TryCreate($trimmed, [UriKind]::Absolute, [ref]$uri)) {
        throw "Invalid $Label URL."
    }
    if ($uri.Scheme -ine 'https') {
        throw "Refusing insecure non-HTTPS $Label URL."
    }
    if (-not [string]::IsNullOrEmpty($uri.UserInfo)) {
        throw "Refusing $Label URL with embedded credentials."
    }
    $schemeEnd = $trimmed.IndexOf('://')
    if ($schemeEnd -ge 0) {
        $authStart = $schemeEnd + 3
        $authEnd = $trimmed.IndexOfAny([char[]]@('/', '?', '#'), $authStart)
        $rawAuth = if ($authEnd -ge 0) { $trimmed.Substring($authStart, $authEnd - $authStart) } else { $trimmed.Substring($authStart) }
        if ($rawAuth.Contains('@')) {
            throw "Refusing $Label URL with '@' in authority."
        }
    }
    if ($allowedHosts -notcontains $uri.Host.ToLowerInvariant()) {
        throw "Refusing $Label URL on untrusted host '$($uri.Host)'."
    }
}

function Assert-NoReparsePointsOnPath {
    param([string]$RootFull, [string]$TargetFull)
    $current = $TargetFull
    while (-not [string]::IsNullOrEmpty($current)) {
        if ([System.IO.Directory]::Exists($current) -or [System.IO.File]::Exists($current)) {
            if (([System.IO.File]::GetAttributes($current) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw "Refusing extraction through a symbolic link or reparse point: '$current'."
            }
        }
        if ($current.Equals($RootFull, [System.StringComparison]::OrdinalIgnoreCase)) { break }
        $parent = [System.IO.Path]::GetDirectoryName($current)
        if ([string]::IsNullOrEmpty($parent) -or $parent.Equals($current, [System.StringComparison]::OrdinalIgnoreCase)) { break }
        $current = $parent
    }
}

function Expand-ZipSafely {
    param(
        [string]$ZipPath,
        [string]$DestinationDir,
        [long]$MaxTotalBytes = 536870912, # 512 MiB
        [int]$MaxEntries = 5000
    )

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    New-Item -ItemType Directory -Force -Path $DestinationDir | Out-Null
    $rootFull = [System.IO.Path]::GetFullPath($DestinationDir)
    Assert-NoReparsePointsOnPath -RootFull $rootFull -TargetFull $rootFull
    $rootWithSep = if ($rootFull.EndsWith([System.IO.Path]::DirectorySeparatorChar)) { $rootFull } else { $rootFull + [System.IO.Path]::DirectorySeparatorChar }

    $archive = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        if ($archive.Entries.Count -gt $MaxEntries) {
            throw "Archive exceeds maximum allowed entry count ($MaxEntries)."
        }

        [long]$totalWritten = 0
        $buffer = New-Object byte[] 81920

        foreach ($entry in $archive.Entries) {
            # ExternalAttributes is signed Int32; Unix mode bits (e.g. S_IFREG 0x81A4<<16) have bit 31 set and are negative.
            $ext = [uint32]([int64]$entry.ExternalAttributes -band [int64]0xFFFFFFFF)
            $unixMode = (($ext -shr 16) -band 0xF000)
            if ($unixMode -eq 0xA000 -or (($ext -band 0x0400) -ne 0)) {
                throw "Archive contains a disallowed symbolic link or reparse entry: '$($entry.FullName)'."
            }

            $rawName = $entry.FullName
            if ([string]::IsNullOrEmpty($rawName) -or $rawName.Contains([char]0) -or $rawName.Contains(':')) {
                throw "Archive contains an invalid entry path: '$rawName'."
            }
            if ($rawName.StartsWith('/') -or $rawName.StartsWith('\')) {
                throw "Archive contains a rooted entry path: '$rawName'."
            }

            $normalized = $rawName.Replace('\', '/')
            $isDirectory = $normalized.EndsWith('/')
            $segments = @($normalized.Split('/') | Where-Object { $_ -ne '' })
            foreach ($seg in $segments) {
                if ($seg -eq '..') {
                    throw "Archive contains a path traversal entry: '$rawName'."
                }
            }
            if ($segments.Count -eq 0) {
                if ($isDirectory) { continue }
                throw "Archive contains an empty file entry."
            }

            $relative = [System.IO.Path]::Combine([string[]]$segments)
            $destFull = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($rootFull, $relative))
            $inside = $destFull.StartsWith($rootWithSep, [System.StringComparison]::OrdinalIgnoreCase)
            if (-not $inside -and -not ($isDirectory -and $destFull.Equals($rootFull, [System.StringComparison]::OrdinalIgnoreCase))) {
                throw "Archive entry escapes destination root: '$rawName'."
            }

            if ($isDirectory) {
                Assert-NoReparsePointsOnPath -RootFull $rootFull -TargetFull $destFull
                New-Item -ItemType Directory -Force -Path $destFull | Out-Null
                Assert-NoReparsePointsOnPath -RootFull $rootFull -TargetFull $destFull
                continue
            }

            if ($entry.Length -lt 0 -or ($totalWritten + $entry.Length) -gt $MaxTotalBytes) {
                throw "Archive exceeds maximum allowed uncompressed size ($MaxTotalBytes bytes)."
            }

            $parentDir = [System.IO.Path]::GetDirectoryName($destFull)
            Assert-NoReparsePointsOnPath -RootFull $rootFull -TargetFull $parentDir
            New-Item -ItemType Directory -Force -Path $parentDir | Out-Null
            Assert-NoReparsePointsOnPath -RootFull $rootFull -TargetFull $parentDir
            if ([System.IO.File]::Exists($destFull) -and (([System.IO.File]::GetAttributes($destFull) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)) {
                throw "Refusing to overwrite symbolic link or reparse point: '$rawName'."
            }

            $inStream = $entry.Open()
            try {
                $outStream = [System.IO.File]::Open($destFull, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
                try {
                    while (($read = $inStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                        $totalWritten += $read
                        if ($totalWritten -gt $MaxTotalBytes) {
                            throw "Archive exceeds maximum allowed uncompressed size ($MaxTotalBytes bytes)."
                        }
                        $outStream.Write($buffer, 0, $read)
                    }
                }
                finally {
                    $outStream.Dispose()
                }
            }
            finally {
                $inStream.Dispose()
            }
        }
    }
    finally {
        $archive.Dispose()
    }
}

Write-Host "Checking GitHub Releases for Hermes HQ ($arch)..."
$releases = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases?per_page=20" -Headers $headers
if ($releases -isnot [System.Array]) { $releases = @($releases) }

$release = $null
foreach ($r in $releases) {
    if ($r.draft -or $r.prerelease) { continue }
    if ($Tag -and ($r.tag_name -ne $Tag)) { continue }
    $match = $r.assets | Where-Object { $_.name -eq $assetName } | Select-Object -First 1
    if ($match) { $release = $r; break }
}

if (-not $release) {
    throw "No published Windows release containing $assetName was found on github.com/$repo/releases."
}

$zipAsset = $release.assets | Where-Object { $_.name -eq $assetName } | Select-Object -First 1
$sumAsset = $release.assets | Where-Object { $_.name -eq 'SHA256SUMS.txt' } | Select-Object -First 1
if (-not $sumAsset) {
    throw "Release $($release.tag_name) is missing SHA256SUMS.txt; refusing unverified installation."
}

Assert-AllowedGitHubUrl -Url $zipAsset.browser_download_url -Label $assetName
Assert-AllowedGitHubUrl -Url $sumAsset.browser_download_url -Label 'SHA256SUMS.txt'

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("hermes-hq-install-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null

try {
    $zipPath = Join-Path $tempRoot $assetName
    Write-Host "Downloading $($release.tag_name) ($assetName)..."
    Invoke-WebRequest -Uri $zipAsset.browser_download_url -OutFile $zipPath -Headers @{ 'User-Agent' = 'HermesHQ-Windows-Installer' }

    Write-Host "Verifying SHA-256 checksum..."
    $sumsText = (Invoke-WebRequest -Uri $sumAsset.browser_download_url -Headers @{ 'User-Agent' = 'HermesHQ-Windows-Installer' }).Content
    $expected = $null
    foreach ($line in ($sumsText -split "`r?`n")) {
        if ($line -match '^\s*([0-9a-fA-F]{64})\s+\*?(.+)$') {
            if ([System.IO.Path]::GetFileName($Matches[2].Trim()) -ieq $assetName) {
                $expected = $Matches[1].ToLowerInvariant()
                break
            }
        }
    }
    if (-not $expected) { throw "SHA256SUMS.txt did not include an entry for $assetName." }
    $actual = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected) {
        throw "SHA-256 verification failed for $assetName (expected $expected, got $actual)."
    }

    $extractDir = Join-Path $tempRoot 'extracted'
    Write-Host "Extracting..."
    Expand-ZipSafely -ZipPath $zipPath -DestinationDir $extractDir

    $sourceDir = $extractDir
    if (-not (Test-Path -LiteralPath (Join-Path $sourceDir 'HermesHQ.exe'))) {
        $sub = Get-ChildItem -LiteralPath $extractDir -Directory | Select-Object -First 1
        if ($sub -and $sub.Name -match '^[A-Za-z0-9._-]+$' -and $sub.Name -ne '.' -and $sub.Name -ne '..' -and (($sub.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) -and (Test-Path -LiteralPath (Join-Path $sub.FullName 'HermesHQ.exe'))) {
            $sourceDir = $sub.FullName
        } else {
            throw "Archive did not contain HermesHQ.exe."
        }
    }

    $stagedExe = Join-Path $sourceDir 'HermesHQ.exe'
    Write-Host "Verifying Authenticode signature..."
    $sig = Get-AuthenticodeSignature -LiteralPath $stagedExe
    if (-not $sig -or $sig.Status -ne 'Valid' -or -not $sig.SignerCertificate) {
        $status = if ($sig) { $sig.Status } else { 'Missing' }
        throw "Authenticode signature verification failed for HermesHQ.exe (status: $status)."
    }

    # Close any running HermesHQ instance before replacing files
    $running = Get-Process -Name 'HermesHQ' -ErrorAction SilentlyContinue
    if ($running) {
        Write-Host "Closing running Hermes HQ..."
        $running | ForEach-Object { $_.CloseMainWindow() | Out-Null }
        Start-Sleep -Seconds 2
        Get-Process -Name 'HermesHQ' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 500
    }

    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    Write-Host "Installing to $InstallDir..."
    foreach ($item in Get-ChildItem -LiteralPath $sourceDir -Force) {
        Copy-Item -LiteralPath $item.FullName -Destination $InstallDir -Recurse -Force
    }

    # Create or refresh Start Menu shortcut
    $exePath = Join-Path $InstallDir 'HermesHQ.exe'
    $startMenu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
    if (Test-Path -LiteralPath $startMenu) {
        $shell = New-Object -ComObject WScript.Shell
        $lnk = $shell.CreateShortcut((Join-Path $startMenu 'Hermes HQ.lnk'))
        $lnk.TargetPath = $exePath
        $lnk.WorkingDirectory = $InstallDir
        $lnk.Description = 'Hermes HQ'
        $lnk.Save()
    }

    Write-Host "Installed Hermes HQ $($release.tag_name) to $InstallDir."
    if (-not $NoLaunch) {
        Start-Process -FilePath $exePath -WorkingDirectory $InstallDir
    }
}
finally {
    Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
}

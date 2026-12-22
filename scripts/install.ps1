$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$Repository = 'longbridge/nsh'

function Fail([string]$Message) {
    Write-Output "::error::setup-nsh: $Message"
    exit 1
}

$Utf8NoBom = New-Object Text.UTF8Encoding($false)

function Emit-Output([string]$Key, [string]$Value) {
    if ($env:GITHUB_OUTPUT) {
        [IO.File]::AppendAllText($env:GITHUB_OUTPUT, "$Key=$Value`n", $Utf8NoBom)
    }
}

$tag = $env:NSH_TAG
$asset = $env:NSH_ASSET
$installDir = $env:NSH_INSTALL_DIR
$components = if ($env:NSH_COMPONENTS) { $env:NSH_COMPONENTS.Trim() } else { '' }
$localHit = if ($env:NSH_LOCAL_HIT) { $env:NSH_LOCAL_HIT } else { 'false' }
$cacheHit = if ($env:NSH_CACHE_HIT) { $env:NSH_CACHE_HIT } else { 'false' }

if (-not $tag -or -not $asset -or -not $installDir) {
    Fail 'NSH_TAG, NSH_ASSET, and NSH_INSTALL_DIR are required'
}

$binDir = Join-Path $installDir 'bin'
$nshBin = Join-Path $binDir 'nsh.exe'

function Download-Files([string]$ArchiveUrl, [string]$ArchivePath, [string]$ShaUrl, [string]$ShaPath) {
    $curlExe = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
    if ($curlExe) {
        # Single curl.exe call reuses the HTTP/2 TLS connection and is much faster than PowerShell 5.1 Invoke-WebRequest.
        & $curlExe.Source --proto '=https' --tlsv1.2 -fsSL --retry 5 --retry-delay 2 --retry-connrefused --connect-timeout 15 `
            $ArchiveUrl -o $ArchivePath `
            $ShaUrl -o $ShaPath
        if ($LASTEXITCODE -eq 0) { return }
        if ($LASTEXITCODE -ne 2) {
            Fail "failed to download $ArchiveUrl (curl exit code $LASTEXITCODE)"
        }
    }

    for ($attempt = 1; $attempt -le 5; $attempt++) {
        try {
            Invoke-WebRequest -UseBasicParsing -Uri $ArchiveUrl -OutFile $ArchivePath
            Invoke-WebRequest -UseBasicParsing -Uri $ShaUrl -OutFile $ShaPath
            return
        } catch {
            if ($attempt -eq 5) {
                Fail "failed to download ${ArchiveUrl}: $_"
            }
            Start-Sleep -Seconds ($attempt * 2)
        }
    }
}

if (-not (Test-Path -Path $nshBin -PathType Leaf)) {
    $url = "https://github.com/$Repository/releases/download/$tag/$asset"
    $tempRoot = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
    $work = Join-Path $tempRoot ("setup-nsh-" + [IO.Path]::GetRandomFileName())
    New-Item -ItemType Directory -Path $work -Force | Out-Null

    try {
        $archive = Join-Path $work $asset
        $checksumFile = Join-Path $work "$asset.sha256"

        Write-Host "Downloading $url"
        Download-Files $url $archive "$url.sha256" $checksumFile

        $sumText = Get-Content -Path $checksumFile -Raw
        $expected = (($sumText.Trim() -split '\s+')[0]).ToLowerInvariant()
        $actual = (Get-FileHash -Algorithm SHA256 -Path $archive).Hash.ToLowerInvariant()
        if (-not $expected -or $actual -ne $expected) {
            Fail "SHA-256 mismatch for ${asset}: expected '$expected', got '$actual'"
        }

        $extractDir = Join-Path $work 'extract'
        New-Item -ItemType Directory -Path $extractDir -Force | Out-Null

        # Windows 10 1803+ / Server 2019+ ships bsdtar (tar.exe), which extracts .zip 10-20x faster than Expand-Archive.
        $tarExe = Get-Command 'tar.exe' -ErrorAction SilentlyContinue
        $extractedOk = $false
        if ($tarExe) {
            & $tarExe.Source -xf $archive -C $extractDir
            if ($LASTEXITCODE -eq 0) { $extractedOk = $true }
        }
        if (-not $extractedOk) {
            Expand-Archive -Path $archive -DestinationPath $extractDir -Force
        }

        $extracted = Join-Path $extractDir 'nsh'
        if (-not (Test-Path -Path (Join-Path $extracted 'bin\nsh.exe') -PathType Leaf)) {
            Fail "$asset does not contain nsh\bin\nsh.exe"
        }

        $parent = Split-Path -Parent $installDir
        if (-not (Test-Path -Path $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        if (Test-Path -Path $installDir) {
            Remove-Item -Recurse -Force -Path $installDir
        }
        try {
            Move-Item -Path $extracted -Destination $installDir
        } catch {
            if (-not (Test-Path -Path $nshBin -PathType Leaf)) {
                Fail "failed to install NSH into ${installDir}: $_"
            }
        }
    } finally {
        Remove-Item -Recurse -Force -Path $work -ErrorAction SilentlyContinue
    }
} else {
    Write-Host "Using cached NSH at $installDir"
}

if ($env:GITHUB_PATH) {
    [IO.File]::AppendAllText($env:GITHUB_PATH, "$binDir`n", $Utf8NoBom)
}

# Install requested components unless we got an exact cache hit (local or Actions cache).
if ($components -and $localHit -ne 'true' -and $cacheHit -ne 'true') {
    # @(): a single component would otherwise be a string, which splats as its letters.
    $compArgs = @($components -split '\s+' | Where-Object { $_ })
    Write-Host "Installing NSH components: $components"
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        & $nshBin component add @compArgs
        if ($LASTEXITCODE -eq 0) { break }
        if ($attempt -eq 3) {
            Fail "failed to install NSH components: $components"
        }
        Write-Host "Retrying nsh component add (attempt $($attempt + 1) of 3)..."
        Start-Sleep -Seconds ($attempt * 2)
    }
}

$fullVersion = (& $nshBin --version) | Out-String
$fullVersion = $fullVersion.Trim()
if ($LASTEXITCODE -ne 0) {
    Fail "nsh --version failed with exit code $LASTEXITCODE"
}
Write-Host $fullVersion

$parts = $fullVersion -split '\s+'
$shortVersion = if ($parts.Count -ge 2) { $parts[1] } else { $fullVersion }

$effectiveCacheHit = if ($localHit -eq 'true' -or $cacheHit -eq 'true') { 'true' } else { 'false' }

Emit-Output 'version' $shortVersion
Emit-Output 'nsh-version' $fullVersion
Emit-Output 'cache-hit' $effectiveCacheHit

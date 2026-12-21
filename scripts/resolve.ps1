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

# 1. Detect host platform
$arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
switch ($arch) {
    'AMD64' { $platform = 'windows-x86_64' }
    'ARM64' { $platform = 'windows-arm64' }
    default { Fail "no prebuilt NSH distribution for Windows $arch" }
}
$asset = "nsh-$platform.zip"

# 2. Resolve requested version / channel
$rawVersion = if ($env:NSH_INPUT_VERSION) { $env:NSH_INPUT_VERSION.Trim() } else { '' }
if (-not $rawVersion) {
    $workspaceRoot = if ($env:GITHUB_WORKSPACE) { $env:GITHUB_WORKSPACE } else { (Get-Location).Path }
    $versionFile = Join-Path $workspaceRoot '.nsh_version'
    if (Test-Path -Path $versionFile -PathType Leaf) {
        $fileContent = [IO.File]::ReadAllText($versionFile, [Text.Encoding]::UTF8)
        $rawVersion = $fileContent.TrimStart([char]0xFEFF).Trim()
        if (-not $rawVersion) {
            Fail "invalid version spec in '$versionFile': file is empty"
        }
        if ($rawVersion -match '[\r\n]') {
            Fail "invalid version spec in '$versionFile': expected a single line"
        }
    } elseif ($env:NSH_ACTION_REF -eq 'nightly') {
        $rawVersion = 'nightly'
    } else {
        $rawVersion = 'stable'
    }
}

function Resolve-LatestStable {
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        try {
            $request = [Net.HttpWebRequest]::Create("https://github.com/$Repository/releases/latest")
            $request.Method = 'HEAD'
            $request.AllowAutoRedirect = $false
            $request.Timeout = 15000
            $response = $request.GetResponse()
            try {
                $location = $response.Headers['Location']
            } finally {
                $response.Close()
            }
            if ($location -match '/releases/tag/([^/?#]+)$') {
                return $Matches[1]
            }
        } catch {
            if ($_.Exception.Response) {
                $location = $_.Exception.Response.Headers['Location']
                if ($location -match '/releases/tag/([^/?#]+)$') {
                    return $Matches[1]
                }
            }
        }
        if ($attempt -lt 5) { Start-Sleep -Seconds $attempt }
    }
    Fail "could not resolve latest stable NSH release from https://github.com/$Repository/releases/latest"
}

function Resolve-NightlyCacheKey {
    $uri = "https://github.com/$Repository/releases/download/nightly/nsh-release.json"
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        try {
            $resp = Invoke-WebRequest -UseBasicParsing -Uri $uri -TimeoutSec 15
            $content = $resp.Content
            if ($content -is [byte[]]) {
                $content = [Text.Encoding]::UTF8.GetString($content)
            }
            $json = $content | ConvertFrom-Json
            if ($json.commit) {
                $shortCommit = $json.commit.Substring(0, [Math]::Min(7, $json.commit.Length))
                if ($json.date) {
                    $dateStr = $json.date -replace '-', ''
                    return "nightly-$dateStr-$shortCommit"
                }
                return "nightly-$shortCommit"
            }
        } catch {
        }
        if ($attempt -lt 5) { Start-Sleep -Seconds $attempt }
    }
    Fail 'could not resolve nightly build metadata from nsh-release.json'
}

function Resolve-PartialVersion([string]$Prefix) {
    $headers = @{
        'Accept'               = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2022-11-28'
        'User-Agent'           = 'native-shell/setup-nsh'
    }
    if ($env:NSH_GITHUB_TOKEN) {
        $headers['Authorization'] = "Bearer $($env:NSH_GITHUB_TOKEN)"
    }

    $escapedPrefix = [Regex]::Escape($Prefix)
    $pattern = "^v$escapedPrefix\.\d+(\.\d+)?$"

    for ($page = 1; $page -le 5; $page++) {
        $uri = "https://api.github.com/repos/$Repository/releases?per_page=100&page=$page"
        $releases = $null
        for ($attempt = 1; $attempt -le 5; $attempt++) {
            try {
                $releases = Invoke-RestMethod -Uri $uri -Headers $headers -TimeoutSec 15
                break
            } catch {
                if ($attempt -eq 5) {
                    Fail "failed to query GitHub releases API while resolving version '$rawVersion': $_"
                }
                Start-Sleep -Seconds $attempt
            }
        }

        if (-not $releases -or $releases.Count -eq 0) { break }

        $candidates = @()
        foreach ($r in $releases) {
            if (-not $r.draft -and -not $r.prerelease -and $r.tag_name -match $pattern) {
                $candidates += $r.tag_name
            }
        }

        if ($candidates.Count -gt 0) {
            $best = $candidates | Sort-Object { [Version]($_ -replace '^v', '') } -Descending | Select-Object -First 1
            return $best
        }

        if ($releases.Count -lt 100) { break }
    }

    Fail "no stable NSH release found matching '$rawVersion'"
}

$tag = ''
$channel = ''
$shortCacheKey = ''

if ($rawVersion -eq 'stable' -or $rawVersion -eq 'latest') {
    $channel = 'stable'
    $tag = Resolve-LatestStable
    $shortCacheKey = $tag
} elseif ($rawVersion -eq 'nightly') {
    $channel = 'nightly'
    $tag = 'nightly'
    $shortCacheKey = Resolve-NightlyCacheKey
} elseif ($rawVersion -match '^v?\d+\.\d+\.\d+([+-][0-9A-Za-z.-]+)?$') {
    # Exact version: zero network calls required to resolve.
    $channel = 'stable'
    $tag = if ($rawVersion.StartsWith('v')) { $rawVersion } else { "v$rawVersion" }
    $shortCacheKey = $tag
} elseif ($rawVersion -match '^v?\d+(\.\d+)?$') {
    $channel = 'stable'
    $prefix = $rawVersion -replace '^v', ''
    $tag = Resolve-PartialVersion $prefix
    $shortCacheKey = $tag
} else {
    Fail "invalid version '$rawVersion'. Expected 'stable', 'nightly', a partial version (e.g. '0.8'), or a release tag (e.g. 'v0.9.0' or '0.9.0')."
}

# 3. Normalize & validate components
$rawComponents = if ($env:NSH_INPUT_COMPONENTS) { $env:NSH_INPUT_COMPONENTS } else { '' }
$componentList = @()
if ($rawComponents.Trim()) {
    $tokens = $rawComponents -split '[,\s]+' | Where-Object { $_ } | Sort-Object -Unique
    foreach ($comp in $tokens) {
        if ($comp -notmatch '^[a-zA-Z0-9._-]+$') {
            Fail "invalid component name '$comp'"
        }
        $componentList += $comp
    }
}
$normalizedComponents = $componentList -join ' '
$componentsKey = $componentList -join '+'

# 4. Determine install directory and cache keys
$toolCache = if ($env:RUNNER_TOOL_CACHE) {
    $env:RUNNER_TOOL_CACHE
} elseif ($env:RUNNER_TEMP) {
    $env:RUNNER_TEMP
} else {
    [IO.Path]::GetTempPath()
}
$installDir = Join-Path (Join-Path (Join-Path $toolCache 'nsh') $shortCacheKey) $platform

if ($componentsKey) {
    $fullCacheKey = "setup-nsh-$platform@$shortCacheKey@c:$componentsKey"
    $restoreCacheKey = "setup-nsh-$platform@$shortCacheKey@"
} else {
    $fullCacheKey = "setup-nsh-$platform@$shortCacheKey@base"
    $restoreCacheKey = ''
}

# 5. Check for an existing complete local installation
$localHit = 'false'
$nshExe = Join-Path (Join-Path $installDir 'bin') 'nsh.exe'
if (Test-Path -Path $nshExe -PathType Leaf) {
    $localHit = 'true'
    foreach ($comp in $componentList) {
        $compJson = Join-Path (Join-Path $installDir 'components') "$comp.json"
        if (-not (Test-Path -Path $compJson -PathType Leaf)) {
            $localHit = 'false'
            break
        }
    }
}

$compSuffix = if ($normalizedComponents) { ", components=$normalizedComponents" } else { '' }
Write-Host "Resolved NSH $tag ($channel, $platform, cachekey=$shortCacheKey$compSuffix)"

Emit-Output 'tag' $tag
Emit-Output 'channel' $channel
Emit-Output 'platform' $platform
Emit-Output 'asset' $asset
Emit-Output 'cachekey' $shortCacheKey
Emit-Output 'install-dir' $installDir
Emit-Output 'components' $normalizedComponents
Emit-Output 'cache-key' $fullCacheKey
Emit-Output 'cache-restore-key' $restoreCacheKey
Emit-Output 'local-hit' $localHit

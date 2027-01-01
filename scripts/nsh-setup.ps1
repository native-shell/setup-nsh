# Installs NSH Setup, whose ISCC `nsh package --target windows` makes an installer with.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$Repository = 'huacnlee/nsh-setup'
$Utf8NoBom = New-Object Text.UTF8Encoding($false)
$requested = if ($env:NSH_SETUP_VERSION) { $env:NSH_SETUP_VERSION } else { 'auto' }
if ($requested -in 'false', 'none') { exit 0 }

# Nobody asked for it with `auto`, so a failure leaves the job with the Inno Setup that it may have.
$level = if ($requested -eq 'auto') { 'warning' } else { 'error' }
$work = $null
try {
    if ($requested -in 'auto', 'latest', 'true') {
        # The page of the latest release redirects to that of its tag, with no API rate limit.
        $request = [Net.WebRequest]::Create("https://github.com/$Repository/releases/latest")
        $request.Method = 'HEAD'
        $request.UserAgent = 'setup-nsh'
        $response = $request.GetResponse()
        $requested = $response.ResponseUri.Segments[-1]
        $response.Dispose()
    }
    $version = $requested -replace '^v'
    if ($version -notmatch '^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$') { throw "invalid nsh-setup version '$requested'" }

    $tempRoot = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
    $toolRoot = if ($env:RUNNER_TOOL_CACHE) { $env:RUNNER_TOOL_CACHE } else { $tempRoot }
    $installDir = Join-Path $toolRoot "nsh-setup\$version"
    $compiler = Join-Path $installDir 'ISCC.exe'
    if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) {
        $asset = 'nsh-setup-windows-x86_64.zip'
        $url = "https://github.com/$Repository/releases/download/v$version"
        $work = Join-Path $tempRoot ('setup-nsh-' + [IO.Path]::GetRandomFileName())
        New-Item -ItemType Directory -Path $work -Force | Out-Null
        Write-Host "Downloading $url/$asset"
        foreach ($file in $asset, 'SHA256SUMS') {
            for ($attempt = 1; ; $attempt++) {
                try { Invoke-WebRequest -UseBasicParsing -Uri "$url/$file" -OutFile (Join-Path $work $file); break }
                catch { if ($attempt -ge 5) { throw "failed to download $url/${file}: $_" } }
                Start-Sleep -Seconds ($attempt * 2)
            }
        }
        $line = Get-Content -LiteralPath (Join-Path $work 'SHA256SUMS') |
            Where-Object { ($_ -split '\s+')[1] -replace '^(\*|\./)' -eq $asset } | Select-Object -First 1
        $expected = if ($line) { ($line -split '\s+')[0] } else { '' }
        $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $work $asset)).Hash
        if ($actual -ne $expected) { throw "SHA-256 mismatch for ${asset}: expected '$expected', got '$actual'" }

        Expand-Archive -LiteralPath (Join-Path $work $asset) -DestinationPath $work
        $unpacked = Join-Path $work 'nsh-setup'
        if (-not (Test-Path -LiteralPath (Join-Path $unpacked 'ISCC.exe') -PathType Leaf)) { throw "$asset does not contain nsh-setup\ISCC.exe" }
        New-Item -ItemType Directory -Path (Split-Path -Parent $installDir) -Force | Out-Null
        if (Test-Path -LiteralPath $installDir) { Remove-Item -Recurse -Force -LiteralPath $installDir }
        try { Move-Item -LiteralPath $unpacked -Destination $installDir }
        catch {
            # A concurrent job may have put the same version there.
            if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) { throw }
        }
    }
} catch {
    Write-Output "::${level}::setup-nsh: NSH Setup is not installed: $_"
    if ($level -eq 'error') { exit 1 }
    exit 0
} finally {
    if ($work) { Remove-Item -Recurse -Force -LiteralPath $work -ErrorAction SilentlyContinue }
}

Write-Host "NSH Setup $version in $installDir"
if ($env:GITHUB_PATH) { [IO.File]::AppendAllText($env:GITHUB_PATH, "$installDir`n", $Utf8NoBom) }
if ($env:GITHUB_OUTPUT) { [IO.File]::AppendAllText($env:GITHUB_OUTPUT, "version=$version`n", $Utf8NoBom) }

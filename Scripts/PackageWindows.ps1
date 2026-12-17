$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $root 'dist'
$package = Join-Path $dist 'DevHarbor-windows-x64.zip'
$stage = Join-Path ([IO.Path]::GetTempPath()) ('DevHarbor-' + [guid]::NewGuid())
$original = @{ GOOS = $env:GOOS; GOARCH = $env:GOARCH; CGO_ENABLED = $env:CGO_ENABLED }

Push-Location -LiteralPath (Join-Path $root 'windows')
try {
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    New-Item -ItemType Directory -Path $stage | Out-Null
    Copy-Item -LiteralPath (Join-Path $root 'LICENSE') -Destination $stage
    Copy-Item -LiteralPath (Join-Path $root 'windows/web/LICENSE.lucide') -Destination $stage
    go build -trimpath -ldflags='-s -w -H=windowsgui' -o (Join-Path $stage 'DevHarbor.exe') .
    if ($LASTEXITCODE -ne 0) { throw "go build exited with $LASTEXITCODE" }

    New-Item -ItemType Directory -Force -Path $dist | Out-Null
    $files = 'DevHarbor.exe', 'LICENSE', 'LICENSE.lucide' | ForEach-Object { Join-Path $stage $_ }
    Compress-Archive -LiteralPath $files -DestinationPath $package -Force
    Get-Item -LiteralPath $package
}
finally {
    Pop-Location
    foreach ($key in $original.Keys) {
        [Environment]::SetEnvironmentVariable($key, $original[$key], 'Process')
    }
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}

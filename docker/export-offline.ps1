# ==============================================================================
# Export SnlEngineering Docker Images for Offline Linux (Ubuntu 24.04) Server
# Usage (from repo root): powershell -ExecutionPolicy Bypass -File docker/export-offline.ps1
# ==============================================================================

$ErrorActionPreference = "Stop"

# Windows PowerShell 5.1 turns native stderr output into terminating errors under "Stop",
# and docker writes progress to stderr, so exit codes are checked instead.
# No param block: an advanced function would bind docker flags like -o to common parameters.
function Invoke-Docker {
    $DockerArgs = $args
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & docker @DockerArgs
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prev
    }
    if ($code -ne 0) {
        throw "Docker command failed (exit code $code): docker $($DockerArgs -join ' ')"
    }
}

function Test-DockerEngine {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & docker info 2>&1 | Out-Null
        return ($LASTEXITCODE -eq 0)
    }
    finally {
        $ErrorActionPreference = $prev
    }
}

$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$DockerDir = Join-Path $RepoRoot "docker"
$OutDir = Join-Path $RepoRoot "offline-package"
$TarFile = Join-Path $OutDir "snl-images.tar"

$Images = @(
    "snl-api:latest",
    "snl-web:latest",
    "snl-admin:latest",
    "redis:7-alpine",
    "caddy:2-alpine"
)

function Test-ImageArchive {
    param([string]$Path)
    $entries = & tar -tf $Path
    if ($LASTEXITCODE -ne 0) { throw "Cannot read archive '$Path'." }
    $manifest = & tar -xOf $Path manifest.json | Out-String | ConvertFrom-Json
    foreach ($img in $manifest) {
        $missing = @($img.Layers | Where-Object { $entries -notcontains $_ })
        if ($missing.Count -gt 0) {
            throw "Archive '$Path' is incomplete: $($img.RepoTags -join ', ') is missing $($missing.Count) layer(s)."
        }
        Write-Host "  OK: $($img.RepoTags -join ', ') ($($img.Layers.Count) layers)"
    }
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  SnlEngineering Offline Container Package Exporter" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    throw "Docker is not installed or not in PATH. Please install Docker Desktop first."
}

if (-not (Test-DockerEngine)) {
    $DockerDesktopExe = Join-Path $env:ProgramFiles "Docker\Docker\Docker Desktop.exe"
    if (-not (Test-Path $DockerDesktopExe)) {
        throw "Docker engine is not running and Docker Desktop was not found at '$DockerDesktopExe'. Start Docker manually and re-run."
    }

    Write-Host "Docker engine is not running. Starting Docker Desktop..." -ForegroundColor Yellow
    Start-Process -FilePath $DockerDesktopExe

    $TimeoutSec = 300
    $Elapsed = 0
    while (-not (Test-DockerEngine)) {
        if ($Elapsed -ge $TimeoutSec) {
            throw "Docker engine did not become ready within $TimeoutSec seconds. Open Docker Desktop, make sure it is in Linux containers mode, and re-run."
        }
        Start-Sleep -Seconds 5
        $Elapsed += 5
        Write-Host "  Waiting for Docker engine... ($Elapsed s)"
    }
    Write-Host "Docker engine is ready." -ForegroundColor Green
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

Write-Host "[1/4] Building linux/amd64 application images..." -ForegroundColor Yellow
Push-Location $RepoRoot
try {
    Invoke-Docker build --platform linux/amd64 -f docker/Dockerfile.api   -t snl-api:latest   .
    Invoke-Docker build --platform linux/amd64 -f docker/Dockerfile.web   -t snl-web:latest   .
    Invoke-Docker build --platform linux/amd64 -f docker/Dockerfile.admin -t snl-admin:latest .
}
finally {
    Pop-Location
}

Write-Host "[2/4] Pulling Redis and Caddy images (linux/amd64)..." -ForegroundColor Yellow
Invoke-Docker pull --platform linux/amd64 redis:7-alpine
Invoke-Docker pull --platform linux/amd64 caddy:2-alpine

Write-Host "[3/4] Saving app, Redis and Caddy images to $TarFile ..." -ForegroundColor Yellow
if (Test-Path $TarFile) { Remove-Item $TarFile -Force }
Invoke-Docker save -o $TarFile @Images

Write-Host "Verifying image archive..." -ForegroundColor Yellow
Test-ImageArchive $TarFile

Write-Host "[4/4] Copying compose, Caddyfile, env template, and Linux import script..." -ForegroundColor Yellow
Copy-Item (Join-Path $DockerDir "docker-compose.yml") (Join-Path $OutDir "docker-compose.yml") -Force
Copy-Item (Join-Path $DockerDir "Caddyfile")               (Join-Path $OutDir "Caddyfile")               -Force
Copy-Item (Join-Path $DockerDir "nginx-snlengineers.conf") (Join-Path $OutDir "nginx-snlengineers.conf") -Force
Copy-Item (Join-Path $DockerDir ".env.example")       (Join-Path $OutDir ".env.example")       -Force
Copy-Item (Join-Path $DockerDir "import-offline.sh")  (Join-Path $OutDir "import-offline.sh")  -Force

$SizeMB = [math]::Round((Get-Item $TarFile).Length / 1MB, 1)
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  Offline package ready!" -ForegroundColor Green
Write-Host "  Folder : $OutDir"
Write-Host "  Images : $TarFile ($SizeMB MB)"
Write-Host "  Note   : SQL Server (mcr.microsoft.com/mssql/server:2022-latest) is pulled online by import-offline.sh"
Write-Host ""
Write-Host "  Next steps on your Linux server:" -ForegroundColor Cyan
Write-Host "    1. Copy '$OutDir' to the server (e.g. scp -r offline-package user@server:/opt/snlengineers)"
Write-Host "    2. Run: cd /opt/snlengineers && sudo bash import-offline.sh"
Write-Host "============================================================" -ForegroundColor Green

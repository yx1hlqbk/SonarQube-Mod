param(
    [Parameter(Mandatory=$true, HelpMessage="SonarQube user token (from My Account > Security)")]
    [string]$Token
)

$ErrorActionPreference = "Stop"

Write-Host "Checking SonarQube server..." -ForegroundColor Cyan
try {
    $resp = Invoke-RestMethod -Uri "http://localhost:9000/api/system/status" -TimeoutSec 5
    if ($resp.status -ne "UP") {
        Write-Host "SonarQube is not ready (status: $($resp.status)). Try again in a moment." -ForegroundColor Yellow
        exit 1
    }
    Write-Host "SonarQube is UP (version $($resp.version))" -ForegroundColor Green
} catch {
    Write-Host "Cannot reach http://localhost:9000. Run 'docker compose up -d' and wait ~1-2 minutes." -ForegroundColor Yellow
    exit 1
}

Write-Host "Running scanner..." -ForegroundColor Cyan
docker run --rm `
    --network sonarnet `
    -e SONAR_HOST_URL=http://sonarqube:9000 `
    -e SONAR_TOKEN=$Token `
    -v "${PWD}:/usr/src" `
    sonarsource/sonar-scanner-cli:latest

if ($LASTEXITCODE -eq 0) {
    $pk = ""
    $pf = Join-Path $PWD "sonar-project.properties"
    if (Test-Path $pf) { foreach ($l in Get-Content $pf) { if ($l -match '^\s*sonar\.projectKey\s*=\s*(.+?)\s*$') { $pk = $matches[1] } } }
    Write-Host "`nScan complete. Open http://localhost:9000/dashboard?id=$pk" -ForegroundColor Green
} else {
    Write-Host "`nScan failed with exit code $LASTEXITCODE" -ForegroundColor Red
    exit $LASTEXITCODE
}

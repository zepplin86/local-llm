# 처음 설치: .env 생성 -> 컨테이너 실행 -> 역할별 모델 다운로드 -> 검증
# 사용법:  powershell -ExecutionPolicy Bypass -File scripts\setup.ps1

. (Join-Path $PSScriptRoot 'common.ps1')
Set-Location $Root

# 1. Docker 엔진 확인
Write-Host "[1/4] Docker 엔진 확인" -ForegroundColor Cyan
docker info *> $null
if ($LASTEXITCODE -ne 0) {
    $exe = 'C:\Program Files\Docker\Docker\Docker Desktop.exe'
    if (Test-Path $exe) { Start-Process $exe }
    Write-Host "  Docker Desktop 시작을 기다리는 중..."
    $deadline = (Get-Date).AddMinutes(4)
    do { Start-Sleep -Seconds 5; docker info *> $null } while ($LASTEXITCODE -ne 0 -and (Get-Date) -lt $deadline)
    if ($LASTEXITCODE -ne 0) { throw "Docker 엔진이 실행되지 않습니다. Docker Desktop 을 직접 실행한 뒤 다시 시도하세요." }
}
Write-Host "  OK"

# 2. .env (비밀값) 생성
Write-Host "[2/4] .env 확인" -ForegroundColor Cyan
$envFile = Join-Path $Root '.env'
if (-not (Test-Path $envFile)) {
    function New-Secret {
        $b = New-Object byte[] 24
        [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
        ($b | ForEach-Object { $_.ToString('x2') }) -join ''
    }
    @(
        "POSTGRES_USER=llm"
        "POSTGRES_PASSWORD=$(New-Secret)"
        "LITELLM_MASTER_KEY=sk-$(New-Secret)"
        "N8N_ENCRYPTION_KEY=$(New-Secret)"
        "WEBUI_SECRET_KEY=$(New-Secret)"
        "QDRANT_API_KEY=$(New-Secret)"
    ) | Set-Content -Path $envFile -Encoding ascii
    Write-Host "  .env 를 새로 만들었습니다 (무작위 비밀값). 이 파일은 외부에 공유하지 마세요."
} else {
    Write-Host "  기존 .env 사용"
}

# 3. 컨테이너 실행
Write-Host "[3/4] 컨테이너 실행 (처음에는 이미지 다운로드로 시간이 걸립니다)" -ForegroundColor Cyan
docker compose up -d
if ($LASTEXITCODE -ne 0) { throw "docker compose up 실패" }
if (-not (Wait-Url 'http://127.0.0.1:11434/api/tags' 300)) { throw "Ollama 가 응답하지 않습니다: docker logs ollama 확인" }

# 4. 역할별 모델 다운로드
Write-Host "[4/4] 역할별 모델 다운로드" -ForegroundColor Cyan
$models = (Get-RoleModels).Values | Select-Object -Unique
foreach ($m in $models) {
    Write-Host "  -> $m"
    docker exec ollama ollama pull $m
    if ($LASTEXITCODE -ne 0) { throw "모델 다운로드 실패: $m" }
}

Write-Host ""
& (Join-Path $PSScriptRoot 'verify.ps1')

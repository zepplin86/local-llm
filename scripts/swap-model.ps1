# 역할별 모델 교체
# 사용법 예:
#   powershell -ExecutionPolicy Bypass -File scripts\swap-model.ps1 -Role brain -Model gpt-oss:20b
#   powershell -ExecutionPolicy Bypass -File scripts\swap-model.ps1 -Role router -Model gemma3:4b
#   powershell -ExecutionPolicy Bypass -File scripts\swap-model.ps1 -Role embedder -Model embeddinggemma -Force
#
# 순서: 새 모델 다운로드 -> 설정 백업 -> config.yaml 의 해당 역할 한 줄 교체 -> LiteLLM 재시작 -> 호출 테스트
# 테스트에 실패하면 이전 설정으로 자동 되돌립니다.

param(
    [Parameter(Mandatory = $true)][ValidateSet('brain', 'brain-think', 'router', 'summarizer', 'embedder')][string]$Role,
    [Parameter(Mandatory = $true)][string]$Model,
    [switch]$Force
)

. (Join-Path $PSScriptRoot 'common.ps1')
Set-Location $Root
$key = (Read-DotEnv)['LITELLM_MASTER_KEY']
$cfgPath = Join-Path $Root 'litellm\config.yaml'
$utf8 = New-Object Text.UTF8Encoding $false

if ($Role -eq 'embedder' -and -not $Force) {
    Write-Host "임베딩 모델을 바꾸면 기존에 저장한 문서 벡터와 호환되지 않습니다." -ForegroundColor Yellow
    Write-Host "교체 후 Qdrant 의 문서를 전부 다시 임베딩해야 합니다. 진행하려면 -Force 를 붙이세요." -ForegroundColor Yellow
    exit 1
}

# 1. 해당 역할의 model 줄 찾기
$lines = [IO.File]::ReadAllLines($cfgPath, $utf8)
$start = -1
for ($i = 0; $i -lt $lines.Length; $i++) { if ($lines[$i] -match "^\s*-\s*model_name:\s*$Role\s*$") { $start = $i; break } }
if ($start -lt 0) { throw "config.yaml 에서 역할 '$Role' 을 찾지 못했습니다." }
$target = -1
for ($j = $start + 1; $j -lt $lines.Length; $j++) {
    if ($lines[$j] -match '^\s*-\s*model_name:') { break }
    if ($lines[$j] -match '^(\s*model:\s*)(ollama(?:_chat)?)/(\S+)\s*$') { $target = $j; $prefix = $Matches[1]; $provider = $Matches[2]; $old = $Matches[3]; break }
}
if ($target -lt 0) { throw "역할 '$Role' 의 model 줄을 찾지 못했습니다." }
if ($old -eq $Model) { Write-Host "$Role 은 이미 $Model 입니다."; exit 0 }
Write-Host "$Role : $old  ->  $Model" -ForegroundColor Cyan

# 2. 새 모델 다운로드 (실패하면 설정은 건드리지 않음)
Write-Host "[1/3] 모델 다운로드"
docker exec ollama ollama pull $Model
if ($LASTEXITCODE -ne 0) { throw "모델 다운로드 실패: $Model (이름/태그를 ollama.com/library 에서 확인하세요)" }

# 3. 백업 후 교체
$backup = "$cfgPath.bak-$(Get-Date -Format yyyyMMdd-HHmmss)"
Copy-Item $cfgPath $backup
$lines[$target] = "$prefix$provider/$Model"
[IO.File]::WriteAllLines($cfgPath, $lines, $utf8)

# 4. LiteLLM 재시작 후 테스트
Write-Host "[2/3] LiteLLM 재시작"
docker compose restart litellm | Out-Null
if (-not (Wait-Url "$LiteLLM/health/liveliness" 120)) { Write-Host "LiteLLM 이 뜨지 않습니다." -ForegroundColor Red }

Write-Host "[3/3] 호출 테스트"
try {
    if ($Role -eq 'embedder') {
        $e = Invoke-Json -Method POST -Uri "$LiteLLM/v1/embeddings" -Body @{ model = 'embedder'; input = '테스트' } -Headers @{ Authorization = "Bearer $key" }
        Write-Host "  벡터 차원: $(@($e.data[0].embedding).Count)" -ForegroundColor Green
        Write-Host "  이제 문서를 다시 임베딩하세요 (새 Qdrant 컬렉션 이름에 모델명을 넣는 것을 권장)." -ForegroundColor Yellow
    } else {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $reply = Invoke-Chat -Model $Role -Prompt '한 문장으로 자기소개 해줘. /no_think' -Key $key
        Write-Host ("  응답 ({0:N1}s): {1}" -f $sw.Elapsed.TotalSeconds, $reply) -ForegroundColor Green
    }
    Write-Host "교체 완료. 이전 설정 백업: $backup"
} catch {
    Write-Host "  테스트 실패: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "  이전 설정으로 되돌립니다." -ForegroundColor Yellow
    Copy-Item $backup $cfgPath -Force
    docker compose restart litellm | Out-Null
    exit 1
}

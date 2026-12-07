# 각 부품이 제대로 연결됐는지 점검
# 사용법:  powershell -ExecutionPolicy Bypass -File scripts\verify.ps1

. (Join-Path $PSScriptRoot 'common.ps1')
Set-Location $Root
$envs = Read-DotEnv
$key = $envs['LITELLM_MASTER_KEY']
$auth = @{ Authorization = "Bearer $key" }
$fail = 0

function Test-Step([string]$Name, [scriptblock]$Action) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $msg = & $Action
        Write-Host ("  [OK]   {0,-22} {1} ({2:N1}s)" -f $Name, $msg, $sw.Elapsed.TotalSeconds) -ForegroundColor Green
    } catch {
        $script:fail++
        Write-Host ("  [FAIL] {0,-22} {1}" -f $Name, $_.Exception.Message) -ForegroundColor Red
    }
}

Write-Host "== 역할별 모델 (litellm\config.yaml) ==" -ForegroundColor Cyan
(Get-RoleModels).GetEnumerator() | ForEach-Object { Write-Host ("  {0,-12} -> {1}" -f $_.Key, $_.Value) }

Write-Host "== 인프라 ==" -ForegroundColor Cyan
Test-Step 'Ollama'        { $t = Invoke-Json -Uri 'http://127.0.0.1:11434/api/tags'; "모델 $(@($t.models).Count)개 설치됨" }
Test-Step 'GPU (Ollama)'  { $g = docker exec ollama nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>$null; if (-not $g) { throw 'GPU 가 컨테이너에 연결되지 않음 (CPU 로 동작 중)' }; "$g" }
Test-Step 'PostgreSQL'    { docker exec postgres pg_isready -U $envs['POSTGRES_USER'] | Out-Null; if ($LASTEXITCODE -ne 0) { throw '응답 없음' }; '접속 가능' }
Test-Step 'Qdrant'        { $q = Invoke-Json -Uri 'http://127.0.0.1:6333/collections' -Headers @{ 'api-key' = $envs['QDRANT_API_KEY'] }; "컬렉션 $(@($q.result.collections).Count)개" }
Test-Step 'LiteLLM'       { if (-not (Wait-Url "$LiteLLM/health/liveliness" 120)) { throw '응답 없음' }; '실행 중' }
Test-Step 'n8n'           { if (-not (Wait-Url 'http://127.0.0.1:5678/healthz' 120)) { throw '응답 없음' }; 'http://localhost:5678' }
Test-Step 'Open WebUI'    { if (-not (Wait-Url 'http://127.0.0.1:3000/health' 180)) { throw '응답 없음' }; 'http://localhost:3000' }

Write-Host "== 역할별 모델 호출 (LiteLLM 경유) ==" -ForegroundColor Cyan
Test-Step 'brain (두뇌)'       { Invoke-Chat -Model brain -Prompt '한 문장으로 자기소개 해줘.' -Key $key }
Test-Step 'router (분류)'      { Invoke-Chat -Model router -Prompt "다음 요청을 FAQ, 문서질문, 업무처리 중 하나로만 답해: '내일 회의 잡아줘' /no_think" -Key $key }
Test-Step 'summarizer (요약)'  { Invoke-Chat -Model summarizer -Prompt "한 줄로 요약해: 오늘 회의에서 다음 주 배포 일정을 금요일로 확정하고 QA 는 수요일까지 끝내기로 했다. /no_think" -Key $key }
Test-Step 'embedder (임베딩)'  { $e = Invoke-Json -Method POST -Uri "$LiteLLM/v1/embeddings" -Body @{ model = 'embedder'; input = '사내 문서 검색 테스트' } -Headers $auth; "벡터 차원 $(@($e.data[0].embedding).Count)" }

Write-Host "== GPU 메모리에 올라간 모델 ==" -ForegroundColor Cyan
docker exec ollama ollama ps

Write-Host ""
if ($fail -eq 0) { Write-Host "모든 점검 통과" -ForegroundColor Green } else { Write-Host "실패 $fail 건. 'docker compose logs <서비스이름>' 으로 원인을 확인하세요." -ForegroundColor Yellow; exit 1 }

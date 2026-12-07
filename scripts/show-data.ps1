# 저장소별로 지금까지 쌓인 데이터 건수 보기 (docs\FLOW.md 2장 참고)
# 사용법:  powershell -ExecutionPolicy Bypass -File scripts\show-data.ps1

. (Join-Path $PSScriptRoot 'common.ps1')
Set-Location $Root
$envs = Read-DotEnv
$utf8 = New-Object Text.UTF8Encoding $false
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8   # 컨테이너로 넘기는 스크립트의 한글이 깨지지 않게

Write-Host "== Open WebUI (볼륨 local-llm_openwebui_data) ==" -ForegroundColor Cyan
$py = @'
import sqlite3, os, json
d = '/app/backend/data'
c = sqlite3.connect(f'{d}/webui.db')
def n(t):
    try: return c.execute(f"select count(*) from '{t}'").fetchone()[0]
    except Exception: return '-'
print(f"  webui.db  계정(user)={n('user')}  대화(chat)={n('chat')}  파일(file)={n('file')}  지식(knowledge)={n('knowledge')}  메모리(memory)={n('memory')}  피드백(feedback)={n('feedback')}")
msgs = 0
for (raw,) in c.execute("select chat from chat"):
    try: msgs += len(json.loads(raw).get('history', {}).get('messages', {}))
    except Exception: pass
print(f"  대화 안의 메시지 수(질문+답변) = {msgs}")
print("  최근 대화 3건:")
for title, upd in c.execute("select title, updated_at from chat order by updated_at desc limit 3"):
    print(f"    - {title}")
up = os.listdir(f'{d}/uploads') if os.path.isdir(f'{d}/uploads') else []
print(f"  uploads/ 원본 파일 = {len(up)}개")
vp = f'{d}/vector_db/chroma.sqlite3'
if os.path.exists(vp):
    v = sqlite3.connect(vp)
    try:
        cols = v.execute("select count(*) from collections").fetchone()[0]
        emb = v.execute("select count(*) from embeddings").fetchone()[0]
        print(f"  vector_db/ Chroma 컬렉션 = {cols}개, 문서 조각 = {emb}개")
    except Exception as e:
        print(f"  vector_db/ Chroma 조회 실패: {e}")
'@
$py | docker exec -i open-webui python -

Write-Host "== LiteLLM 사용량 로그 (PostgreSQL litellm DB) ==" -ForegroundColor Cyan
@'
\pset footer off
select count(*) as "전체 호출 수",
       sum(case when messages::text not in ('{}','[]','null','""') then 1 else 0 end) as "원문 저장된 건"
from "LiteLLM_SpendLogs";
select model_group as "역할", model as "실제 모델", count(*) as "호출 수", sum(total_tokens) as "토큰 합계"
from "LiteLLM_SpendLogs" group by 1, 2 order by 3 desc;
select to_char("startTime" at time zone 'Asia/Seoul', 'MM-DD HH24:MI:SS') as "시각", model_group as "역할", total_tokens as "토큰",
       round(extract(epoch from ("endTime" - "startTime"))::numeric, 1) as "초"
from "LiteLLM_SpendLogs" order by "startTime" desc limit 5;
'@ | docker exec -i postgres psql -q -U $envs['POSTGRES_USER'] -d litellm

Write-Host "== n8n (PostgreSQL n8n DB) ==" -ForegroundColor Cyan
@'
\pset footer off
select (select count(*) from workflow_entity) as "워크플로", (select count(*) from execution_entity) as "실행 기록", (select count(*) from credentials_entity) as "인증정보";
'@ | docker exec -i postgres psql -q -U $envs['POSTGRES_USER'] -d n8n

Write-Host "== Qdrant ==" -ForegroundColor Cyan
try {
    $q = Invoke-Json -Uri 'http://127.0.0.1:6333/collections' -Headers @{ 'api-key' = $envs['QDRANT_API_KEY'] }
    $names = @($q.result.collections | ForEach-Object { $_.name })
    Write-Host "  컬렉션 $($names.Count)개 $($names -join ', ')"
} catch { Write-Host "  조회 실패: $($_.Exception.Message)" -ForegroundColor Red }

Write-Host "== Ollama (GPU 메모리에 올라간 모델) ==" -ForegroundColor Cyan
docker exec ollama ollama ps

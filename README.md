# 사내 로컬 AI 비서 (Ollama + LiteLLM + n8n)

프로젝트 목적과 구성 이유는 [PROJECT.md](PROJECT.md), 프로세스별 실행 흐름과 데이터 저장 위치는 [docs/FLOW.md](docs/FLOW.md) 를 보세요. 이 문서는 사용법입니다.

저장소별로 쌓인 데이터 건수는 `scripts\show-data.ps1` 로 확인합니다.

## 실행 방법 (설치 후 매일 쓰는 방법)

### 켜기
1. **Docker Desktop 실행** (작업 표시줄의 고래 아이콘이 초록색이 될 때까지 대기)
2. 끝. 컨테이너 6개가 자동으로 같이 켜집니다 (`restart: unless-stopped` 설정).
   - 자동으로 안 켜졌다면 이 폴더에서 아래 명령을 실행합니다.

```powershell
docker compose up -d
```

> PC를 켤 때 자동 실행하려면 Docker Desktop → Settings → General → **Start Docker Desktop when you sign in** 을 켭니다.

### 사용하기
| 하고 싶은 것 | 접속 |
|---|---|
| 바로 AI와 대화 | http://localhost:3000 (Open WebUI) → 모델 목록에서 `brain` 선택 |
| 자동화 워크플로·AI 비서 만들기 | http://localhost:5678 (n8n) |

처음 접속할 때 각각 관리자 계정을 만듭니다. Open WebUI는 처음 가입한 사람이 관리자가 됩니다.

### 상태 확인
```powershell
powershell -ExecutionPolicy Bypass -File scripts\verify.ps1
```

### 끄기
```powershell
docker compose stop
```
GPU 메모리를 바로 비우고 싶을 때 사용합니다. 데이터는 그대로 남고, 다시 켤 때는 `docker compose start` 를 실행합니다.

### 알아 둘 점
- **처음 한 번은 느립니다.** 모델을 GPU에 올리는 데 5~10초가 걸리고, 그다음부터는 1~3초 안에 답합니다.
- VRAM 8GB에 모든 모델이 동시에 올라가지 않아서, 역할을 바꿔 호출하면 모델이 교체되면서 몇 초가 더 걸릴 수 있습니다.
- 사용하지 않은 모델은 30분 뒤 GPU 메모리에서 자동으로 내려갑니다.

## 역할(모델 별칭) 목록

| 역할 | 모델 | 특징 |
|---|---|---|
| `brain` | qwen3:8b | 기본 두뇌. 사고 모드를 꺼서 빠름 (1~3초) |
| `brain-think` | qwen3:8b | 사고 모드를 켠 두뇌. 복잡한 분석용이며 느림 (10초 이상) |
| `router` | qwen3:1.7b | 요청 분류 |
| `summarizer` | qwen3:1.7b | 요약 |
| `embedder` | bge-m3 | 문서 임베딩 (1024차원) |

## 폴더 구성

| 경로 | 내용 |
|---|---|
| `docker-compose.yml` | 전체 서비스 정의 (Ollama, LiteLLM, n8n, Open WebUI, PostgreSQL, Qdrant) |
| `litellm/config.yaml` | **역할별 모델 설정** (brain, router, summarizer, embedder) |
| `postgres/init/` | 처음 실행 시 n8n·LiteLLM 데이터베이스 생성 |
| `scripts/setup.ps1` | 처음 설치 (.env 생성 → 실행 → 모델 다운로드 → 점검) |
| `scripts/verify.ps1` | 부품별 연결 점검 |
| `scripts/swap-model.ps1` | 역할별 모델 교체 (실패 시 자동 원복) |
| `.env` | 비밀값 (자동 생성, **공유 금지**) |

## 처음 설치

준비물은 Docker Desktop(WSL2)과 NVIDIA 드라이버입니다.

```powershell
powershell -ExecutionPolicy Bypass -File scripts\setup.ps1
```

## 접속 주소

| 서비스 | 주소 | 용도 |
|---|---|---|
| Open WebUI | http://localhost:3000 | ChatGPT 같은 채팅 화면. 처음 가입한 계정이 관리자가 됨 |
| n8n | http://localhost:5678 | 워크플로·AI Agent 편집. 처음 접속 시 관리자 계정 생성 |
| LiteLLM | http://localhost:4000 | 모델 교환대 (API 전용, 이 PC에서만 접근) |

사내 다른 PC에서는 `localhost` 대신 이 PC의 IP로 접속합니다. Windows 방화벽에서 3000, 5678 포트를 허용해야 합니다.

## n8n에서 AI 비서 만들기

1. **인증정보(Credential) 만들기:** Credentials → New → **OpenAI**
   - API Key: `.env` 의 `LITELLM_MASTER_KEY` 값
   - Base URL: `http://litellm:4000/v1`
2. 새 워크플로에 **Chat Trigger** 노드를 추가합니다.
3. **AI Agent** 노드를 연결합니다.
   - Chat Model 슬롯: **OpenAI Chat Model** → 위 인증정보 선택 → Model에 `brain` 직접 입력
   - Memory 슬롯: **Simple Memory**
   - Tools 슬롯: 필요한 도구 (HTTP Request Tool, Gmail, Slack 등)
4. System Message 예: `너는 사내 업무 비서다. 한국어로 간결하게 답하고, 필요할 때만 도구를 써라.`

워크플로에는 모델 이름 대신 **역할 이름**(`brain`, `brain-think`, `router`, `summarizer`, `embedder`)을 씁니다.

| 노드 | 역할 이름 |
|---|---|
| 요청 분류 (Text Classifier 등) | `router` |
| 대화 요약 | `summarizer` |
| 문서 임베딩 (Embeddings OpenAI, Base URL 동일) | `embedder` |
| Qdrant Vector Store | URL `http://qdrant:6333`, API Key는 `.env` 의 `QDRANT_API_KEY` |

## 모델 교체

```powershell
powershell -ExecutionPolicy Bypass -File scripts\swap-model.ps1 -Role brain -Model gpt-oss:20b
```

```powershell
powershell -ExecutionPolicy Bypass -File scripts\swap-model.ps1 -Role router -Model gemma3:4b
```

- 새 모델 다운로드 → 설정 백업 → 교체 → 재시작 → 테스트 순서로 진행합니다. 테스트에 실패하면 자동으로 원복합니다.
- 임베딩(`embedder`)은 교체 후 문서를 전부 다시 임베딩해야 해서 `-Force` 를 붙여야 실행됩니다.
- VRAM 8GB에서 `gpt-oss:20b` 같은 큰 모델은 일부가 CPU로 넘어가 느려질 수 있습니다. `docker exec ollama ollama ps` 로 GPU 비율을 확인하세요.

## 자주 쓰는 명령

```powershell
powershell -ExecutionPolicy Bypass -File scripts\verify.ps1
```

```powershell
docker compose ps
```

```powershell
docker compose logs -f litellm
```

```powershell
docker compose down
```

`docker compose down` 은 컨테이너만 내립니다. 데이터(볼륨)는 남아 있어서 `docker compose up -d` 로 다시 올리면 그대로 이어집니다.

## 백업 대상

- Docker 볼륨: `local-llm_postgres_data`, `local-llm_qdrant_data`, `local-llm_n8n_data`, `local-llm_openwebui_data`
- 파일: `.env`, `litellm/config.yaml`
- `.env` 의 `N8N_ENCRYPTION_KEY` 를 잃어버리면 n8n에 저장한 인증정보를 복구할 수 없습니다.

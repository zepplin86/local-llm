# Open WebUI 기준 실행 흐름과 데이터 저장 흐름

> 기준일 2026-12-07. 이 PC에 실제로 떠 있는 컨테이너 안의 코드와 DB를 직접 확인해서 작성했습니다.
> 코드 경로 중 `open_webui/...` 는 Open WebUI 컨테이너 안의 `/app/backend/open_webui/` 기준입니다.
> 이미지 버전이 바뀌면 줄 번호와 함수 위치는 달라질 수 있습니다.

---

## 0. 한눈에 보기

```mermaid
flowchart LR
    U([사용자 브라우저]) -->|":3000"| OW[Open WebUI<br/>채팅 화면 + 백엔드]
    OW -->|"/v1/chat/completions<br/>model=brain"| LL[LiteLLM<br/>역할 → 모델 변환]
    LL -->|"/api/chat<br/>qwen3:8b"| OL[Ollama<br/>GPU 추론]

    OW -. 대화·계정·파일 저장 .-> DB1[(webui.db<br/>SQLite)]
    OW -. 업로드 원본 .-> FS[(uploads/)]
    OW -. 문서 조각+벡터 .-> CH[(vector_db/<br/>Chroma)]
    LL -. 사용량 메타데이터만 .-> PG[(PostgreSQL<br/>litellm DB)]
    OL -. 모델 파일만 .-> MV[(ollama_data)]

    N8N[n8n] -. Open WebUI 흐름과는 별개 .-> PG2[(PostgreSQL<br/>n8n DB)]
    N8N -.-> QD[(Qdrant)]
```

| 구간 | 호출 주소 | 이 주소를 정한 곳 |
|---|---|---|
| 브라우저 → Open WebUI | `http://localhost:3000` | `docker-compose.yml` → `open-webui.ports: "3000:8080"` |
| Open WebUI → LiteLLM | `http://litellm:4000/v1` | `docker-compose.yml` → `open-webui.environment.OPENAI_API_BASE_URL` |
| LiteLLM → Ollama | `http://ollama:11434` | `litellm/config.yaml` → 각 역할의 `api_base` |
| 역할 → 실제 모델 | `brain` → `qwen3:8b` | `litellm/config.yaml` → `model_list` |
| 인증 키 | `LITELLM_MASTER_KEY` | `.env` (Open WebUI는 `OPENAI_API_KEY` 로 받아서 사용) |

> Open WebUI는 Ollama와 직접 통신하지 않습니다. `docker-compose.yml`의 `ENABLE_OLLAMA_API: "false"` 설정 때문에, 모든 요청이 LiteLLM을 거쳐 역할 이름(`brain` 등)으로만 나갑니다.

---

## 1. 프로세스별 흐름

### 프로세스 ① 접속 · 회원가입 · 로그인

```mermaid
sequenceDiagram
    autonumber
    participant B as 브라우저
    participant OW as Open WebUI<br/>routers/auths.py
    participant DB as webui.db

    B->>OW: localhost:3000 접속 (첫 화면)
    B->>OW: 회원가입 (이름, 이메일, 비밀번호)
    OW->>DB: user 테이블에 계정 저장<br/>(첫 가입자는 role=admin)
    OW->>DB: auth 테이블에 비밀번호 해시 저장
    OW-->>B: 로그인 토큰 발급 (WEBUI_SECRET_KEY 로 서명)
```

| 단계 | 참고하는 코드 / 설정 |
|---|---|
| 포트, 비밀키 | `docker-compose.yml` → `open-webui` (`ports`, `WEBUI_SECRET_KEY`) / `.env` → `WEBUI_SECRET_KEY` |
| 가입 | `open_webui/routers/auths.py` → `signup()`, `signup_handler()` |
| 로그인 | `open_webui/routers/auths.py` → `signin()` |
| 저장 | `webui.db` → `user`, `auth` 테이블 (비밀번호는 원문이 아닌 해시로 저장) |

### 프로세스 ② 모델 목록 불러오기 (화면 상단 모델 선택)

```mermaid
sequenceDiagram
    autonumber
    participant B as 브라우저
    participant OW as Open WebUI<br/>routers/openai.py
    participant LL as LiteLLM
    participant CFG as litellm/config.yaml

    B->>OW: 모델 목록 요청
    OW->>LL: GET http://litellm:4000/v1/models<br/>(Authorization: LITELLM_MASTER_KEY)
    LL->>CFG: model_list 읽기 (시작 시 로드됨)
    LL-->>OW: brain, brain-think, router, summarizer, embedder
    OW-->>B: 드롭다운에 역할 이름 표시
```

| 단계 | 참고하는 코드 / 설정 |
|---|---|
| 목록 조회 | `open_webui/routers/openai.py` → `get_all_models()` |
| 목록 내용 | **`litellm/config.yaml` → `model_list` 의 `model_name`** |
| 저장 | 저장 안 함 (매번 조회. 관리자가 모델별 설정을 바꾸면 `webui.db` → `model` 테이블) |

### 프로세스 ③ 질문 보내기 (핵심 흐름)

```mermaid
sequenceDiagram
    autonumber
    participant B as 브라우저
    participant OW as Open WebUI
    participant LL as LiteLLM
    participant OL as Ollama (GPU)
    participant DB as webui.db
    participant PG as PostgreSQL<br/>(litellm DB)

    B->>OW: POST /api/chat/completions<br/>{model: "brain", messages: [...]}
    Note over OW: main.py chat_completion()
    OW->>DB: 사용자 메시지 저장 (chat 테이블)
    Note over OW: utils/middleware.py process_chat_payload()<br/>시스템 프롬프트·메모리·첨부파일(RAG) 내용을 끼워 넣음
    OW->>LL: POST http://litellm:4000/v1/chat/completions<br/>model=brain
    Note over OW: utils/chat.py → routers/openai.py generate_chat_completion()
    Note over LL: proxy/proxy_server.py chat_completion()<br/>config.yaml: brain → ollama_chat/qwen3:8b<br/>+ reasoning_effort: none
    LL->>OL: POST http://ollama:11434/api/chat<br/>model=qwen3:8b, think=false
    Note over OL: 모델이 GPU에 없으면 ollama_data 에서 로드 (5~10초)<br/>OLLAMA_* 환경변수 적용
    OL-->>LL: 답변 토큰 (스트리밍)
    LL-->>OW: 답변 토큰 (스트리밍)
    LL->>PG: LiteLLM_SpendLogs 에 사용량 기록<br/>(모델, 토큰 수, 시간 / 원문 없음)
    OW-->>B: 화면에 한 글자씩 표시
    Note over OW: utils/middleware.py process_chat_response()
    OW->>DB: AI 답변 저장 (chat 테이블)<br/>Chats.upsert_message_to_chat_by_id_and_message_id()
    OW->>LL: (백그라운드) 제목·태그·후속질문 생성 요청
    Note over OW: routers/tasks.py generate_title(), generate_chat_tags(), generate_follow_ups()
    OW->>DB: 대화 제목·태그 저장
```

| 단계 | 참고하는 코드 / 설정 |
|---|---|
| 요청 접수 | `open_webui/main.py` → `chat_completion()` (`/api/chat/completions`) |
| 프롬프트 조립 | `open_webui/utils/middleware.py` → `process_chat_payload()` |
| LiteLLM 호출 | `open_webui/utils/chat.py` → `generate_chat_completion()` → `open_webui/routers/openai.py` → `generate_chat_completion()` |
| 호출 주소, 키 | `docker-compose.yml` → `OPENAI_API_BASE_URL`, `OPENAI_API_KEY` / `.env` → `LITELLM_MASTER_KEY` |
| 역할 → 모델 변환 | LiteLLM `proxy/proxy_server.py` → `chat_completion()` + **`litellm/config.yaml`** |
| 사고 모드 끄기 | `litellm/config.yaml` → `reasoning_effort: none` |
| Ollama 호출 | LiteLLM `llms/ollama/chat/` |
| GPU·메모리 설정 | `docker-compose.yml` → `ollama.environment` (`OLLAMA_CONTEXT_LENGTH`, `OLLAMA_KEEP_ALIVE` 등), `deploy.resources` (GPU 할당) |
| 사용량 기록 | `docker-compose.yml` → `litellm.environment.DATABASE_URL` → PostgreSQL `litellm` DB (`postgres/init/01-create-databases.sh` 가 생성) |
| 답변 저장 | `open_webui/utils/middleware.py` → `process_chat_response()` → `open_webui/models/chats.py` → `upsert_message_to_chat_by_id_and_message_id()` |
| 제목·태그 생성 | `open_webui/routers/tasks.py` → `generate_title()`, `generate_chat_tags()`, `generate_follow_ups()` |

> **질문 한 번에 LLM 호출이 여러 번 일어납니다.** 답변 1회 외에 제목, 태그, 후속 질문을 만드는 호출이 백그라운드로 더 나갑니다. VRAM 8GB에서 느리게 느껴지면 Open WebUI 관리자 설정 → 인터페이스에서 **작업 모델(Task Model)을 `router`(작은 모델)로** 바꾸거나 해당 기능을 끄세요.

### 프로세스 ④ 파일 업로드 · 지식(문서 검색, RAG)

```mermaid
sequenceDiagram
    autonumber
    participant B as 브라우저
    participant OW as Open WebUI
    participant LL as LiteLLM
    participant OL as Ollama
    participant FS as uploads/
    participant DB as webui.db
    participant CH as vector_db/ (Chroma)

    B->>OW: 파일 업로드 (PDF, 문서 등)
    Note over OW: routers/files.py upload_file()
    OW->>FS: 원본 파일 저장
    OW->>DB: file 테이블에 파일 정보 저장
    Note over OW: routers/retrieval.py process_file()<br/>텍스트 추출 → 조각(chunk)으로 자르기
    OW->>LL: POST /v1/embeddings model=embedder
    Note over OW: retrieval/utils.py get_embedding_function()
    LL->>OL: bge-m3 로 벡터 변환
    OL-->>LL: 1024차원 벡터
    LL-->>OW: 벡터
    OW->>CH: 문서 조각 원문 + 벡터 저장<br/>routers/retrieval.py save_docs_to_vector_db()
    Note over B,CH: 이후 질문하면 프로세스 ③의 process_chat_payload() 가<br/>Chroma 에서 비슷한 조각을 찾아 프롬프트에 끼워 넣음
```

| 단계 | 참고하는 코드 / 설정 |
|---|---|
| 업로드 | `open_webui/routers/files.py` → `upload_file()` |
| 텍스트 추출·자르기 | `open_webui/routers/retrieval.py` → `process_file()` |
| 임베딩 설정 | `docker-compose.yml` → `RAG_EMBEDDING_ENGINE: openai`, `RAG_OPENAI_API_BASE_URL`, `RAG_EMBEDDING_MODEL: embedder` |
| 임베딩 호출 | `open_webui/retrieval/utils.py` → `get_embedding_function()`, `generate_openai_batch_embeddings()` |
| 실제 임베딩 모델 | `litellm/config.yaml` → `embedder` → `ollama/bge-m3` |
| 벡터 저장 | `open_webui/routers/retrieval.py` → `save_docs_to_vector_db()` → `open_webui/retrieval/vector/dbs/chroma.py` |
| 벡터 DB 종류 | `open_webui/config.py` → `VECTOR_DB` (기본값 `chroma`. 이 구성에서는 바꾸지 않았음) |

> **Open WebUI의 문서 검색은 Qdrant가 아니라 Open WebUI 내장 Chroma를 씁니다.** 현재 Qdrant는 n8n 워크플로 전용입니다. 하나로 합치려면 `docker-compose.yml`의 open-webui에 `VECTOR_DB: qdrant`, `QDRANT_URI: http://qdrant:6333`, `QDRANT_API_KEY` 를 추가하면 됩니다 (아래 5장 참고).

### 프로세스 ⑤ 메모리 (Open WebUI의 "기억" 기능)

설정 → 개인화 → 메모리에서 켜면, 사용자에 대한 정보("나는 기술지원팀이다")를 저장해 두었다가 매 질문에 끼워 넣습니다.

| 단계 | 참고하는 코드 / 설정 |
|---|---|
| 메모리 추가 | `open_webui/routers/memories.py` → `add_memory()` → `webui.db` → `memory` 테이블 + Chroma 벡터 |
| 메모리 검색 | `open_webui/routers/memories.py` → `query_memory()` (프로세스 ③의 `process_chat_payload()` 에서 사용) |

---

## 2. 내가 입력한 데이터가 쌓이는 곳

```mermaid
flowchart TB
    IN[/"내가 입력한 것"/]
    IN --> A["계정 정보"]
    IN --> B["질문 · AI 답변"]
    IN --> C["업로드한 파일"]
    IN --> D["메모리"]

    A --> W1[("webui.db<br/>user, auth")]
    B --> W2[("webui.db<br/>chat, chat_message")]
    B --> L1[("PostgreSQL litellm DB<br/>LiteLLM_SpendLogs<br/>※ 원문 없음, 토큰 수만")]
    C --> F1[("uploads/ 원본 파일")]
    C --> W3[("webui.db<br/>file, knowledge")]
    C --> V1[("vector_db/chroma.sqlite3<br/>문서 조각 원문 + 벡터")]
    D --> W4[("webui.db<br/>memory")]
    D --> V1

    subgraph VOL1["Docker 볼륨: local-llm_openwebui_data (/app/backend/data)"]
        W1
        W2
        W3
        W4
        F1
        V1
    end
    subgraph VOL2["Docker 볼륨: local-llm_postgres_data"]
        L1
    end
```

| 저장소 | 위치 | 저장되는 내용 | 원문 포함 |
|---|---|---|---|
| **Open WebUI DB** | 볼륨 `local-llm_openwebui_data` → `/app/backend/data/webui.db` | 계정(`user`, `auth`), **대화 전체**(`chat` 테이블의 `chat` 컬럼에 JSON으로 질문·답변 모두), 파일 정보(`file`), 지식 묶음(`knowledge`), 메모리(`memory`), 피드백(`feedback`) | **예** |
| **업로드 원본** | 같은 볼륨 → `/app/backend/data/uploads/` | 올린 파일 그대로 | **예** |
| **Open WebUI 벡터 DB** | 같은 볼륨 → `/app/backend/data/vector_db/chroma.sqlite3` | 문서·메모리를 자른 조각의 원문과 벡터 | **예** |
| **LiteLLM 사용량 로그** | 볼륨 `local-llm_postgres_data` → DB `litellm` → `LiteLLM_SpendLogs` | 역할(`model_group`), 실제 모델, 토큰 수, 시간, 요청 ID | **아니오** (실측: 16건 중 원문 0건) |
| **Ollama** | 볼륨 `local-llm_ollama_data` | 모델 파일만 | **아니오** (대화는 GPU 메모리에만 잠시 있다가 사라짐) |
| n8n (별도 흐름) | 볼륨 `local-llm_postgres_data` → DB `n8n` | 워크플로(`workflow_entity`), **실행 기록의 입력·출력**(`execution_data`), 인증정보(`credentials_entity`, `N8N_ENCRYPTION_KEY`로 암호화) | 실행 기록에 포함 |
| Qdrant (별도 흐름) | 볼륨 `local-llm_qdrant_data` | n8n이 넣은 문서 벡터 (현재 비어 있음) | n8n이 넣은 경우 |

### 정리
- **대화 원문은 Open WebUI 볼륨 한 곳에만 쌓입니다.** 백업, 삭제, 보안 관리의 핵심 대상입니다.
- LiteLLM은 "누가 어떤 역할을 몇 토큰 썼는지"만 남깁니다. 원문까지 남기려면 LiteLLM 설정에서 프롬프트 저장 옵션을 켜야 하는데, 지금은 꺼져 있습니다.
- Ollama는 대화를 저장하지 않습니다.
- 모든 데이터는 이 PC의 Docker 볼륨 안에만 있고, 외부로 나가지 않습니다.

---

## 3. 우리 설정 파일이 관여하는 지점

| 파일 | 관여하는 프로세스 | 바꾸면 생기는 일 |
|---|---|---|
| `docker-compose.yml` | 전부 (포트, 서비스 간 주소, 환경변수, 볼륨, GPU) | 서비스 연결 구조가 바뀜. `docker compose up -d` 로 반영 |
| `.env` | ① 로그인 서명, ②③④ LiteLLM 인증, DB 비밀번호 | 비밀값 변경. **`N8N_ENCRYPTION_KEY` 를 바꾸면 n8n 인증정보가 복구 불가** |
| `litellm/config.yaml` | ② 모델 목록, ③ 역할→모델 변환·사고 모드, ④ 임베딩 모델 | 모델 교체. `scripts\swap-model.ps1` 로 안전하게 변경 |
| `postgres/init/01-create-databases.sh` | 처음 설치할 때만 (n8n, litellm DB 생성) | 이미 설치된 뒤에는 영향 없음 |

---

## 4. 쌓인 데이터 직접 보기

`C:\code\test\local-llm` 폴더에서 아래 명령을 실행하면, 저장소마다 지금 몇 건이 쌓여 있는지 한 번에 보여 줍니다.

```powershell
powershell -ExecutionPolicy Bypass -File scripts\show-data.ps1
```

Open WebUI에서 질문을 한 번 하고 다시 실행해 보면 `chat` 건수와 LiteLLM 로그 건수가 늘어나는 것을 확인할 수 있습니다.

---

## 5. 추후 고려사항 (데이터 관점)

| 항목 | 내용 |
|---|---|
| 벡터 DB 통합 | Open WebUI(Chroma)와 n8n(Qdrant)이 따로 쓰고 있음. 문서를 한 곳에서 관리하려면 Open WebUI도 Qdrant를 쓰도록 `VECTOR_DB=qdrant` 로 변경 (변경 전 업로드한 문서는 다시 올려야 함) |
| 대화 보관 정책 | 대화 원문이 `webui.db` 에 무기한 쌓임. 보관 기간과 삭제 주기를 정해야 함 |
| 백업 | 최소 `local-llm_openwebui_data`, `local-llm_postgres_data` 볼륨과 `.env` |
| 감사 로그 | "누가 무엇을 물었는지"를 추적해야 한다면 LiteLLM의 프롬프트 저장을 켜거나 Open WebUI 관리자 화면에서 대화를 조회. 개인정보 정책과 함께 결정 |
| n8n 실행 기록 | n8n은 실행할 때마다 입력·출력을 `execution_data` 에 저장함. `EXECUTIONS_DATA_PRUNE` 등으로 보관 기간 설정 권장 |

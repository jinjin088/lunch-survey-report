# AI 연결 구조

결과 화면에서 AI 추천을 받는 구조입니다. 지금은 **연결 안 함** 상태이고, 이때는 규칙 추천이 대신 나옵니다.

## 파일과 역할

```
┌────────────────────────── 브라우저 (index.html) ──────────────────────────┐
│                                                                           │
│  [취향 입력 4개]                                                          │
│        │                                                                  │
│        ├──────────────► rankAll()  규칙 추천 3곳  (docs/추천규칙.md)       │
│        │                      │                  항상 계산해 둠           │
│        │                      │                                           │
│        │   config.js ──► 연결됨?  ── 아니오 ──────────┐                   │
│        │   (enabled,                                   │                   │
│        │    endpoint)         예                       │                   │
│        │                      ▼                        │                   │
│        └──► buildAiRequest()  ◄── prompts/recommend-prompt.md (고정 지시)     │
│                  │               oreums.json 안의 오름 25곳 (index.html에  │
│                  │               들어 있는 DATA)                           │
│                  ▼                                                        │
└──────────────────│────────────────────────────────────────────────────────┘
                   │  POST  { model, system, input }
                   ▼
        ┌─────────────────────┐
        │ 중간 서버 (프록시)   │  ← API 키는 여기에만 둠 (아직 없음)
        │  → AI 회사 호출      │
        └─────────────────────┘
                   │  { picks: [ {id, reason, course} x3 ] }
                   ▼
            parseAiAnswer()  검사: 3개 · id가 목록에 있음 · 안 겹침 · 글자 수
              │              │
            통과            실패 · 시간 초과 · 연결 안 함
              ▼              ▼
        AI 추천 3곳 +     규칙 추천 3곳을 대신 보여 줌
        규칙 추천(접힘)   ("AI가 답을 못 줬어" 안내)
```

| 파일 | 역할 | 바꾸는 때 |
|---|---|---|
| `config.js` | AI 연결 설정 한 곳. `enabled`, `endpoint`, `model`, `timeoutMs`, `systemPromptPath` | AI를 켜거나 서버 주소를 바꿀 때 |
| `prompts/recommend-prompt.md` | AI에게 매번 똑같이 보내는 고정 지시. 역할, 목록 안에서만 고르기, 말투, 답의 형식 | 말투나 지켜야 할 것을 바꿀 때 |
| `index.html` | 취향 입력, 규칙 추천, 요청 만들기(`buildAiRequest`), 호출(`askAi`), 답 검사(`parseAiAnswer`), 결과 화면 | 화면이나 검사 규칙을 바꿀 때 |
| `oreums.json` (jeju-oreum 저장소) | 오름 데이터 원본. 지금은 `index.html` 안에 복사되어 있음 | 오름을 추가하거나 고칠 때 |
| `docs/추천규칙.md` | 규칙 추천의 점수표. AI가 안 될 때 보이는 결과의 기준 | 점수 규칙을 바꿀 때 |
| `server/proxy.ps1` | 중간 서버. 요청을 검사하고 AI(Anthropic)에 전달한 뒤, 답을 검사해 아래 형식으로 돌려줌. API 키는 여기에만 둠 | 서버 규칙(허용 주소, 횟수 제한 등)을 바꿀 때 |
| `server/.env.example` | 서버 설정 견본. 복사해서 `server/.env`로 만들고 키를 적음 (`.env`는 git에 안 올라감) | 키나 모델을 바꿀 때 |
| `server/tests/fake-anthropic.ps1` | 시험용 가짜 AI 서버. 실제 AI 호출 없이 서버를 시험할 때만 씀 | 서버를 고치고 시험할 때 |

## 요청 형식 (브라우저 → 중간 서버)

`POST {endpoint}`, `Content-Type: application/json`

```
{
  "model": "config.js의 model 값",
  "system": "prompts/recommend-prompt.md 파일 내용 전체",
  "input": {
    "taste": { "who": "커플", "walk": "보통이야", "time": "반나절", "view": "노을" },
    "today": { "month": 12, "season": "겨울" },
    "oreums": [
      { "id": 1, "name": "성산일출봉", "region": "동",
        "walkMinutes": { "summitOneWay": [20, 30], "loop": null },
        "difficulty": "보통", "companions": ["혼자", "커플", "가족", "친구"],
        "moodTags": ["일출", "바다 전망", "분화구"], "bestSeasons": ["봄", "겨울"],
        "rainOk": true, "summary": "…", "needsCheck": null }
      /* 25곳 전부 */
    ]
  }
}
```

- `needsCheck`는 확인 필요 단계('높음' 또는 '보통')이고, 없으면 `null`입니다.
- 이야기 원문(`story` 등)과 주소(`location`)는 보내지 않습니다. 글자 수를 줄이려는 것입니다.

## 답 형식 (중간 서버 → 브라우저)

```
{
  "picks": [
    { "id": 4, "title": "제목 한 줄 (25자 안쪽)", "reason": "이유 두 문장 (100자 안쪽)", "course": "출발 → 오름 → 근처 들를 곳, 한 문장씩 (200자 안쪽)", "tip": "꿀팁 한 줄 (40자 안쪽)" },
    { "id": 6, "title": "…", "reason": "…", "course": "…", "tip": "…" },
    { "id": 7, "title": "…", "reason": "…", "course": "…", "tip": "…" }
  ]
}
```

앱은 아래를 모두 지켜야 AI 답을 씁니다. 하나라도 어긋나면 규칙 추천으로 대신합니다.

| 검사 | 기준 |
|---|---|
| 개수 | `picks`가 정확히 3개 |
| 오름 | `id`가 `oreums` 안에 있고 서로 겹치지 않음 |
| 글 | `reason`, `course`가 문자열이고 비어 있지 않으며 길이 한도 이내 |

## 규칙 추천으로 대신하는 경우

| 상황 | 화면 안내 |
|---|---|
| `config.js`에서 연결 안 함 (지금) | "AI는 아직 연결 안 함이야. 지금은 규칙 추천을 보여 주고 있어." |
| 서버 오류, 네트워크 끊김, `timeoutMs` 초과 | "AI가 답을 못 줬어. 규칙 추천을 대신 보여 줄게." |
| 답 형식이 어긋남 | 위와 같음 |
| 고정 지시 파일을 못 읽음 (파일을 더블클릭해 열면 브라우저가 막음) | 위와 같음. 웹 주소로 열어야 읽힘 |

## 중간 서버 (`server/proxy.ps1`)

내 컴퓨터에서 돌리는 용도로 만들었습니다. PowerShell만 있으면 되고 따로 설치할 것이 없습니다.

| 하는 일 | 내용 |
|---|---|
| 주소 | `POST /recommend` (추천), `GET /health` (살아 있는지) |
| 요청 검사 | JSON 객체인지, `system`·`taste` 네 가지·`oreums` 3~200개가 있는지, 크기 300KB 이하인지 |
| 허용 주소 | `ALLOWED_ORIGINS`에 있는 사이트에서 온 요청만 받음 (기본: 파일로 연 페이지, localhost:8000, jinjin088.github.io) |
| 횟수 제한 | 같은 컴퓨터에서 10분에 20번까지 (`RATE_MAX`) |
| 모델 | 요청의 `model`이 `ALLOWED_MODELS`에 없으면 서버 기본 모델(`MODEL`)을 씀 |
| 답 검사 | 3개, 오름 번호가 요청 목록 안에 있고 안 겹침, 글 길이 한도. 어긋나면 502를 돌려주고 앱은 규칙 추천으로 대신함 |
| 기록 | 방식·주소·결과 번호·걸린 시간만 화면에 찍음. 요청 내용과 키는 기록하지 않음 |
| 응답 코드 | 200 정상 / 400 요청이 이상함 / 403 허용 안 된 주소 / 413 너무 큼 / 429 횟수 초과 / 502 AI 오류·답 형식 오류 |

## 시험 서버 (`server/test-server.ps1`) — 하위 에이전트가 AI 역할

실제 키 없이 화면에서 AI 추천 전체 흐름을 시험하는 용도입니다. 앱 화면과 `/recommend`를 한 주소(`http://localhost:8000`)에서 받습니다.

```
[브라우저] ──POST /recommend──► 시험 서버 ──req-번호.json──► server\tests\queue 폴더
   ▲  "추천을 고르는 중…"                                          │
   │                                                    하위 에이전트가 읽음
   │                                                   (system-prompt.md 지시 +
   └──── { picks: 3곳 } ◄── 서버가 답 검사 ◄──res-번호.json──    콘셉트.md 말투)
```

- `config.js`는 그대로이고, 시험 서버가 `/config.js`를 '연결됨'(`endpoint: '/recommend'`)으로 바꿔 내려줍니다.
- 서버가 내려주는 파일은 `index.html`, `prompts/recommend-prompt.md`, `/config.js`뿐입니다. 그 밖의 파일은 404입니다.
- 에이전트가 답을 안 쓰면 150초 뒤 504를 돌려주고, 앱은 규칙 추천으로 대신합니다.
- `server/tests/queue/`는 git에 올라가지 않습니다.

## 연결하려면

1. `server\.env.example`을 `server\.env`로 복사하고 `ANTHROPIC_API_KEY=` 뒤에 키를 적습니다. 키는 이 파일에만 적습니다.
2. 서버를 켭니다. (창을 닫으면 꺼집니다)

   ```powershell
   powershell -ExecutionPolicy Bypass -File server\proxy.ps1
   ```

   키 없이 모양만 보려면 `$env:MOCK = '1'`을 먼저 입력하면 AI를 부르지 않고 시험용 답을 돌려줍니다.
3. `config.js`에서 `enabled: true`, `endpoint: 'http://localhost:8787/recommend'`로 바꿉니다.
4. 앱을 웹 주소로 엽니다. (고정 지시 파일을 읽어야 해서, 파일을 더블클릭해서 열면 안 됩니다. 예: `http://localhost:8000`)
5. 결과 화면에서 "AI에게 물어보기"를 누릅니다.

공개 웹 주소(GitHub Pages)에서 쓰려면 서버가 인터넷에서 닿는 곳에 있어야 하는데, 이 서버는 내 컴퓨터용입니다. 인터넷에 올리려면 호스팅과 사용량 제한을 따로 정해야 합니다.

## 알아 둘 점

- `config.js`와 `prompts/recommend-prompt.md`는 웹에 공개되는 파일입니다. 키나 비밀번호를 적지 마세요.
- AI가 목록 밖의 오름을 말하거나 형식을 어기면 앱이 걸러 냅니다. 하지만 목록 안 정보를 잘못 설명하는 것(지어낸 코스 내용 등)까지는 걸러 내지 못합니다. 고정 지시에서 지어내지 말라고 막아 두었습니다.
- 새 19곳은 `확인 필요`가 있는 값이라 AI 설명도 그 영향을 받습니다. 고정 지시가 그런 오름에는 "가기 전에 확인" 안내를 넣게 합니다.
- 실제 AI(Anthropic)로는 아직 시험하지 못했습니다. 가짜 AI 서버로 성공과 실패(없는 오름 번호, JSON이 아닌 답)를 시험했고, 키 없이 시작하면 안내를 보여 주고 멈추는 것도 확인했습니다.
- 서버의 AI 호출 부분은 Anthropic Messages API 형식(`/v1/messages`)으로 짰고, 실제 키로 한 번 돌려 봐야 마지막 확인이 끝납니다.
- 이 서버는 한 번에 한 요청씩 처리합니다. 혼자 쓰는 용도에는 충분하지만 여러 사람이 쓰는 서비스에는 맞지 않습니다.

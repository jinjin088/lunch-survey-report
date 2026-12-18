// AI 연결 설정은 이 파일 한 곳에서만 바꿉니다. (index.html은 이 값만 읽어요)
// 지금은 '연결 안 함' 상태라서 결과 화면에는 규칙 추천이 나옵니다.
//
// 주의: 이 파일은 웹에 그대로 공개됩니다. API 키를 여기에 적지 마세요.
//       AI 회사의 키는 중간 서버(프록시)에만 두고, 여기에는 그 서버 주소만 적습니다.
window.AI_CONFIG = {
  enabled: false,          // true로 바꾸고 아래 endpoint를 채우면 연결됩니다
  endpoint: '',            // 중간 서버 주소 (내 컴퓨터에서 server\proxy.ps1을 켰다면 'http://localhost:8787/recommend'), 형식은 docs/AI연결구조.md
  model: '',               // 중간 서버가 알아듣는 모델 이름 (비워 두면 서버 기본값)
  timeoutMs: 15000,        // 이 시간(밀리초) 안에 답이 없으면 규칙 추천으로 대신합니다
  systemPromptPath: 'prompts/recommend-prompt.md', // AI에게 매번 똑같이 보낼 고정 지시 파일
};

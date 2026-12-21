<!-- keywords: 로그인, 접속, api 토큰, cloudflare, url, 계정, http, https, 서비스 토큰, 로그아웃, oidc, 패스키, id 공급자, pocketid, keycloak, authentik -->

# 서버 연결하기

두 가지가 필요합니다. 브라우저에서 OpenTodo를 열 때 쓰는 주소와 OpenTodo 웹 앱에서 만든 API 토큰입니다.

종단 간 암호화를 사용한다면 로그인하기 전에 [기기에서 전송되는 정보](privacy.md)를 읽으세요. 암호화된 텍스트를 다루려면 OpenTodo 웹 앱을 사용하세요.

## 토큰 만들기

1. 브라우저에서 OpenTodo를 엽니다.
2. *Settings › Integrations › API tokens*로 이동합니다.
3. *Full access* 토큰을 만들고 복사합니다. 읽기 전용 토큰으로는 변경 사항을 저장할 수 없습니다.

## 로그인하기

1. Dayline에서 **서버 연결**을 선택합니다.
2. **서버 주소**에 `opentodo.example.com`처럼 입력하고 **계속**을 선택합니다.
3. **API 토큰**에 토큰을 붙여넣고 **로그인**을 선택합니다.

> [!IMPORTANT]
> Dayline은 로컬 네트워크에서만 `http://`를 지원합니다. HTTP는 토큰과 할 일을 암호화하지 않고 보냅니다. 가능하면 항상 HTTPS를 사용하세요. HTTP를 사용할 때는 토큰 화면에서 주소를 확인하고 신뢰할 수 있는 네트워크에서만 연결을 허용하세요. 주소 화면으로 돌아가면 Dayline이 다시 묻습니다.

그러면 Dayline이 할 일의 사본을 이 기기로 불러옵니다. iPhone, iPad, Mac마다 이 단계를 반복하세요. Apple Watch는 iPhone의 계정을 사용합니다.

## Cloudflare Access가 서버를 보호하는 경우

Dayline은 보호를 감지하고 통과할 방법을 묻습니다. **브라우저에서 계속**은 브라우저에서 로그인을 엽니다. Google, GitHub, 패스키 또는 PocketID, Authentik, Keycloak 같은 자체 ID 공급자 등 서버의 모든 로그인 방법에서 작동합니다. **이메일 코드로 로그인**은 이메일로 받는 일회용 PIN을 위한 로그인을 앱 안에서 엽니다. 서버 관리자에게 받은 서비스 토큰이 있으면 **서비스 토큰 사용**을 선택합니다. 그 후에도 OpenTodo 토큰은 필요합니다.

## 로그아웃하기

**설정** › **계정 및 서버**에서 **로그아웃…** 버튼을 선택합니다. 할 일은 서버에 남고 이 기기의 사본은 삭제됩니다. 아직 전송되지 않은 변경 사항이 있으면 Dayline이 먼저 경고합니다.

로그인이 안 됩니까? [로그인 문제 해결하기](fix-sign-in.md)를 참조하세요.

# Claude 연결 (MCP 서버)

Claude에서 DayGrid의 일정과 할일을 보고, 더하고, 고치게 하는 중계 서버다. 개인용이고 비밀 키로 연결한다(사용자 결정 2026-12-31).

## 동작 방식
```
Claude ──(MCP 키)──▶ /daygrid/mcp ─┐
                                    ├─ Supabase Postgres(스키마 daygrid): 사본 + 대기 중인 변경
DayGrid 앱 ──(앱 키)▶ /daygrid/sync ┘
```
- 원본은 앱(SwiftData + iCloud)이다. 외부 서버가 iCloud 개인 DB를 안정적으로 읽고 쓸 공식 방법을 찾지 못해서 앱이 사본을 올린다.
- Claude가 바꾸면 변경을 대기열(`commands`)에 넣고 사본에도 바로 보인다. 앱은 다음 동기화 때 변경을 반영하고 사본을 새로 올린다.
- 지우는 도구는 없다. 대신 취소선을 긋는다. 반복 할일, 생일, 휴일은 다루지 않는다.

## 현황
- [x] 1단계: 서버(`supabase/functions/daygrid`), 샘플 일정으로 배포
- [x] 1단계 확인: Claude Duet에서 조회와 추가가 된다(사용자 확인 2027-01-01). 공식 문서에는 Duet의 커스텀 커넥터 지원이 적혀 있지 않았다.
- [x] 2단계: 앱의 동기화와 설정 화면(버전 1.3). 서버의 샘플 일정과 시험 변경은 지웠다.
- [ ] 기기 확인: `docs/DEVICE_CHECKLIST.md` 23장

## 준비
1. 키를 만든다. [SQL 편집기](https://supabase.com/dashboard/project/gkgoshlgpthkgdmsozio/sql/new)에서 아래를 실행하면 64자가 나온다. 키마다 따로 만든다.
   ```sql
   select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '') as key;
   ```
   - 직접 정한 암호는 쓰지 않는다. 32자보다 짧으면 서버가 받지 않고, Supabase 접속 기록에 키의 앞 10자가 남는다.
2. Supabase 대시보드 → `daygrid` 프로젝트 → **Edge Functions** → **Secrets**에 넣는다. 채팅, 저장소, 메모에는 적지 않는다.
   - `DAYGRID_MCP_KEY`: Claude 커넥터에 넣을 값
   - `DAYGRID_APP_KEY`: 앱 설정에 넣을 값. 아래 "iPhone 연결"에서 앱이 만들어 준다.
3. [claude.ai의 커넥터 화면](https://claude.ai/customize/connectors) → **+ Add** → **Add custom connector**
   - URL: `https://gkgoshlgpthkgdmsozio.supabase.co/functions/v1/daygrid/mcp`
   - Sign-in method: **API key**, 값은 `DAYGRID_MCP_KEY`, Send as는 **Authorization: Bearer**
4. Claude 채팅과 Duet에서 "DayGrid에서 이번 주 일정 보여줘", "DayGrid에 금요일 오후 3시 치과 넣어줘"를 해 본다.

## iPhone 연결
버전 1.3부터 된다. iPhone에서 모두 한다. 여러 기기를 쓰면 한 대에서만 켠다.
1. DayGrid → **설정** → 동기화의 **Claude 연결 (MCP 서버)**
2. 서버 주소에 커넥터와 같은 URL을 붙여 넣는다(끝의 `/mcp`는 있어도 된다).
3. **새 키 만들어 복사**를 누른다.
4. Safari에서 [Secrets](https://supabase.com/dashboard/project/gkgoshlgpthkgdmsozio/functions/secrets)를 열고 `DAYGRID_APP_KEY`로 저장한다. MCP 키와 다른 값이어야 한다.
5. 앱으로 돌아와 **연결** → 보낼 내용을 보고 **동의하고 연결**. "최근 동기화: 방금"이 나오면 된다.

## 앱의 동기화
- 한 번의 동기화: 변경 받기(GET) → 반영하고 저장 → 사본과 결과 올리기(POST). 올리는 사이 새 변경이 오면 세 번까지 이어서 한다.
- 때: 앱을 열 때, 저장한 뒤(2초 모음, 내용이 달라졌을 때만), iCloud에서 받은 뒤, 앱에서 나갈 때, 백그라운드 새로 고침(한 시간 간격으로 부탁하지만 실제 시점은 iOS가 정한다)
- 올리는 범위: 90일 전 ~ 1년 뒤, 끝내지 않은 지난 할일, "나중에" 전체
- 충돌: Claude가 요청한 뒤에 앱에서 고친 일정은 앱의 내용을 남긴다. 지운 일정은 되살리지 않는다. 반영하지 않은 변경은 설정 화면과 Claude의 응답에 나온다.
- 반영한 일정의 `updatedAt`은 반영한 시각이 아니라 요청한 시각이다. 그래야 이어서 온 변경이 충돌로 보이지 않고, 같은 변경이 다시 와도 결과가 같다.
- 키는 이 기기의 키체인에만 둔다. 앱을 다시 깔면 꺼진 상태다.

## 키 바꾸기와 끄기
- 키가 새어 나갔으면 Secrets의 값을 바꾼다. 옛 키는 바로 막힌다. 그다음 커넥터(또는 앱)의 값도 바꾼다. 앱은 연결을 끊고 새 키로 다시 연결한다.
- 그만 쓰려면 앱에서 **연결 끊기 → 끊고 서버의 사본 지우기**를 누르고, Claude에서 커넥터를 지우고, Supabase 프로젝트를 지운다. 앱의 일정은 그대로 남는다.

## 문제가 생기면
- Claude에서 연결이 안 되면 키 없이 서버를 불러 본다: `curl -X POST <서버 URL>/mcp`. 401이면 서버의 키는 제대로 들어간 것이다.
- **`server key is not configured`(503)**: Secret이 없거나, 이름이 `DAYGRID_MCP_KEY`와 다르거나, 32자보다 짧다. 2027-01-01 첫 연결이 이 오류로 실패했다.
- **키를 넣었는데 `unauthorized`(401)**: 커넥터의 키가 서버와 다르다. 두 키를 바꿔 넣지 않았는지 본다. Supabase → Edge Functions → `daygrid`의 접속 기록에서 상태 코드를 볼 수 있다.
- **응답이 없다**: Free 프로젝트는 7일 동안 사용이 적으면 멈춘다. 대시보드에서 **Resume project**를 누른다.

## 개발
- 테스트: `cd supabase/tests && deno test --parallel --allow-read --allow-env --allow-net --allow-write`. 마이그레이션을 메모리 Postgres(PGlite)에 적용하고 진짜 MCP 클라이언트로 부른다. CI의 `server` 잡이 같은 것을 돌린다.
- 변경을 사본에 반영하는 규칙(`model.ts`의 `apply`)은 앱의 `RemoteCommandApplier`와 결과가 같아야 한다. 두 쪽 테스트가 `supabase/tests/fixtures/apply_cases.json`을 함께 읽는다. 규칙을 바꾸면 사례를 더한다.
- 배포는 저장소의 `supabase/functions/daygrid`를 그대로 올린다. `verify_jwt`는 끈다. 함수가 키를 직접 확인한다.
- 로그에 키와 일정 내용을 남기지 않는다.

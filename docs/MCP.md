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
- [ ] 1단계 확인: Claude 채팅과 Claude Duet에서 조회·추가
  - Duet이 커스텀 커넥터를 지원한다는 공식 문서는 찾지 못했다(2026-12-31). 그래서 앱을 고치기 전에 확인한다.
- [ ] 2단계: 앱의 동기화와 설정 화면. **시작하기 전에 서버의 샘플 일정과 시험 삼아 넣은 변경을 지운다.** 남겨 두면 앱에 들어온다.

## 준비
1. 키를 만든다. [SQL 편집기](https://supabase.com/dashboard/project/gkgoshlgpthkgdmsozio/sql/new)에서 아래를 실행하면 64자가 나온다. 키마다 따로 만든다.
   ```sql
   select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '') as key;
   ```
   - 직접 정한 암호는 쓰지 않는다. 32자보다 짧으면 서버가 받지 않고, Supabase 접속 기록에 키의 앞 10자가 남는다.
2. Supabase 대시보드 → `daygrid` 프로젝트 → **Edge Functions** → **Secrets**에 넣는다. 채팅, 저장소, 메모에는 적지 않는다.
   - `DAYGRID_MCP_KEY`: Claude 커넥터에 넣을 값
   - `DAYGRID_APP_KEY`: 앱 설정에 넣을 값(2단계)
3. [claude.ai의 커넥터 화면](https://claude.ai/customize/connectors) → **+ Add** → **Add custom connector**
   - URL: `https://gkgoshlgpthkgdmsozio.supabase.co/functions/v1/daygrid/mcp`
   - Sign-in method: **API key**, 값은 `DAYGRID_MCP_KEY`, Send as는 **Authorization: Bearer**
4. Claude 채팅과 Duet에서 "DayGrid에서 이번 주 일정 보여줘", "DayGrid에 금요일 오후 3시 치과 넣어줘"를 해 본다.

## 키 바꾸기와 끄기
- 키가 새어 나갔으면 Secrets의 값을 바꾼다. 옛 키는 바로 막힌다. 그다음 커넥터(또는 앱)의 값도 바꾼다.
- 그만 쓰려면 Claude에서 커넥터를 지우고, Supabase 프로젝트를 지운다. 앱의 일정은 그대로 남는다.

## 문제가 생기면
- Claude에서 연결이 안 되면 키 없이 서버를 불러 본다: `curl -X POST <서버 URL>/mcp`. 401이면 서버의 키는 제대로 들어간 것이다.
- **`server key is not configured`(503)**: Secret이 없거나, 이름이 `DAYGRID_MCP_KEY`와 다르거나, 32자보다 짧다. 2027-01-01 첫 연결이 이 오류로 실패했다.
- **키를 넣었는데 `unauthorized`(401)**: 커넥터의 키가 서버와 다르다. 두 키를 바꿔 넣지 않았는지 본다. Supabase → Edge Functions → `daygrid`의 접속 기록에서 상태 코드를 볼 수 있다.
- **응답이 없다**: Free 프로젝트는 7일 동안 사용이 적으면 멈춘다. 대시보드에서 **Resume project**를 누른다.

## 개발
- 테스트: `cd supabase/tests && deno test --parallel --allow-read --allow-env --allow-net --allow-write`. 마이그레이션을 메모리 Postgres(PGlite)에 적용하고 진짜 MCP 클라이언트로 부른다. CI의 `server` 잡이 같은 것을 돌린다.
- 변경을 사본에 반영하는 규칙(`model.ts`의 `apply`)은 앱의 `Item`과 결과가 같아야 한다.
- 배포는 저장소의 `supabase/functions/daygrid`를 그대로 올린다. `verify_jwt`는 끈다. 함수가 키를 직접 확인한다.
- 로그에 키와 일정 내용을 남기지 않는다.

# 세션을 연 채 Blabee 업데이트하기 (설계, 2026-11-23)

상태: 승인(2026-11-24). 소스 구현과 소스 테스트를 마쳤다(2026-11-24, 미커밋). 빌드·설치·실제 세션 확인은 하지 않았다.
줄 번호는 2026-11-23 `main`(6e61ef3) 기준이다.

## 문제

Blabee와 연결된 Codex·Claude 세션이 하나라도 열려 있으면 업데이트가 설치 전 검사에서 기다린다.
사용자는 agentbar(tmux) 안에 `claude` 창 13개와 Codex 창 1개를 늘 띄워 두므로, 업데이트할 때마다
모든 창을 닫아야 한다(2026-11-23 r93 → r95에서 확인). 닫아도 다른 앱이 실행 파일을 교체한
프로세스가 하나라도 있으면 "일부 프로세스의 실행 파일을 확인하지 못했습니다"로 또 막힌다
(r92 → r93에서 두 번, 11-23에도 같은 조건).

## 목표

- 세션을 닫지 않고 업데이트가 끝난다. 열려 있던 대화는 영향을 받지 않는다.
- 업데이트 전에 연 Claude 창은 대화만 이어지고, Blabee 기능(제안 카드, 선택 전달)은 그 창을 다시 열 때 돌아온다.
- 업데이트 전에 연 Codex 창은 새 앱의 호환 목록에 있으면 Blabee 기능까지 이어진다. 목록에 없으면 Claude와 같다.
- 업데이트가 두 번 연속으로 성공한다(이전 업데이트가 남긴 흔적이 다음 업데이트를 막지 않는다).

### 하지 않는 것

- 인증 규칙 완화. Claude 실행기와 서비스가 같은 빌드일 때만 연결하는 규칙(`ClaudeSessionEnrollment.swift:332-351`)과
  Codex 이전 빌드 허용 목록(요청 네 가지)은 그대로다. 업데이트 뒤 옛 Claude 창이 Blabee에 다시 붙게 하는 일(B안)은 이 설계 밖이다.
- 세션 자동 종료·자동 복원, 실패한 전달의 자동 재전송.
- 창별 상태 표시. 연결 기록에 폴더·세션 정보가 없어 개수만 보여 준다.
- 나머지 설치 결함(백업 누적, 설치 창 제목, 실행 중인 앱 종료 제안, 이전 실행 사본과 payload 삭제).

### 실패로 보는 것

- 업데이트 때문에 열려 있던 `claude`·`codex` 프로세스가 종료되거나 터미널이 망가진다.
- Codex 쪽에 대기 중인 승인·전달·선택·카드가 있는 상태에서 서비스가 교체된다.
- 설치된 Blabee 실행 파일을 쓰는 프로세스가 있는데 파일이 교체된다.

Claude 창의 카드와 선택은 이 기준에 넣지 않는다(아래 "Claude 창에 남은 카드와 선택").

## 접근

| 방식 | 내용 | 판단 |
| --- | --- | --- |
| 1. 새 정책 추가 (선택) | `AppUpdateConnectionPolicy`에 `keepSessionsOpen`을 더하고 앱 안 업데이트와 DMG 설치가 함께 쓴다. 기존 두 정책은 옛 기록 해석과 테스트용으로 남긴다 | 옛 기록의 의미가 바뀌지 않는다 |
| 2. "세션 종료 확인" 정책을 느슨하게 | `userConfirmedSessionClosure`의 검사만 푼다 | schema 3 기록의 뜻이 빌드마다 달라진다. 기각 |
| 3. 10월의 "연결 유지" 정책을 되살림 | `preserve`에서 Claude 기록 검사만 뺀다 | 호환 안 되는 연결과 작업 중인 Codex 턴을 막는 규칙이라 창이 많으면 거의 통과하지 못한다. 기각 |

## 언제부터 효과가 나는가

앱 안 업데이트의 검사는 **지금 설치된 버전**의 코드(앱과 그 사본인 도우미)가 한다. DMG 설치의 검사는
**DMG 안 새 버전**의 코드가 한다(`main.swift:1662-1666` → `AppInstallationUI.swift:561`).

| 업데이트 | 앱 안 업데이트 | DMG 설치 |
| --- | --- | --- |
| r93 → r95 | 세션을 닫아야 한다(바꿀 수 없음) | 세션을 닫아야 한다 |
| r95 → 이 설계를 담은 빌드(이하 N) | 세션을 닫아야 한다(r95 코드) | 세션을 연 채 가능 |
| N → 그 뒤 | 세션을 연 채 가능 | 세션을 연 채 가능 |

DMG 설치는 지금처럼 실행 중인 Pet 앱을 먼저 종료해야 한다(실행 파일 배타 잠금). 세션은 닫지 않는다.

## 새 정책 `keepSessionsOpen`

### 사전 검사 (`AppUpdateTransitionPreflight.requireReadySynchronously`)

| 검사 | 지금(`userConfirmedSessionClosure`) | `keepSessionsOpen` |
| --- | --- | --- |
| Claude 연결 기록(`claude-runtime/uses`) | 1개라도 있으면 대기 | 막지 않는다. 개수만 화면에 쓴다. 이전 부팅 기록 정리(`recover`)는 그대로 한다 |
| Claude 기록을 읽을 수 없음 | 보류 | 보류(그대로) |
| 사용 중인 실행 사본(`activeRuntimeIdentities`) | 1개라도 있으면 대기 | 막지 않는다. 호환 목록에 없는 사본이 있는지만 화면에 쓴다 |
| 실행 사본 저장소가 시작 중(busy) | 대기 | 대기(그대로) |
| 확인할 수 없는 실행 사본 항목 | 보류 | 막지 않는다(아래 "손상된 이전 실행 사본") |
| 실행 사본 저장소 자체(폴더·잠금 파일)를 확인할 수 없음 | 보류 | 보류(그대로) |
| 관리 Codex 세션(Pet 버튼으로 연 것) | 대기 | 대기(그대로). 설치된 실행 파일로 계속 돌기 때문이다 |
| Codex 쪽 대기 중인 승인·전달, 전달 중인 선택, 남은 카드·정리(`update_status`) | 대기 | 대기(그대로) |
| 진행 중인 Codex 턴(`pendingPromptContexts`) | 무시 | 무시. `:89`의 마지막 guard는 새 정책도 통과시킨다 |
| 설치 경로에서 도는 프로세스 검사(`:259-267`) | 대기 | 대기(그대로) |

대기 문구는 지금 것을 쓴다. 터미널에서 연 Codex·Claude 세션을 닫으라는 문구는 새 정책에서 나오지 않는다(Pet에서 연 관리 Codex 세션은 예외다. 설치된 실행 파일로 돌아서 닫아야 한다).

### Claude 창에 남은 카드와 선택

`update_status`는 Codex 쪽 상태만 센다(`CoordinatorOperationalApplication.swift:766-801`,
`ClaudeProductServiceCoordinator.swift`의 기본 분기가 그대로 Codex 쪽으로 넘긴다). 지금까지는 "Claude 기록 0개" 조건이
Claude 쪽을 대신 막았다. 새 정책은 그 조건을 없애므로, Claude 창에 떠 있는 카드와 고른 뒤 아직 Claude가 가져가지 않은 선택
(`awaiting_claude_claim`)은 서비스 교체와 함께 사라진다. 자동으로 다시 보내지 않는다.

**결정(2026-11-24 확정): 기다리지 않고 화면에 알린다.** 승인 요청에 사용자가 "계속 진행"으로 답해 추천안으로 정했다. 업데이트 전에 연 Claude 창은 어차피 Blabee 연결을 잃으므로
그 카드를 처리하게 해도 얻는 것이 없다. 선택을 고른 직후 1초 안팎에 업데이트를 누르는 경우만 실제 손실이다.
대안은 서비스가 Claude 쪽 전달 중 선택 수를 `update_status`에 더해 기다리게 하는 것이다(서비스·Claude Bridge 변경과 테스트가 늘고,
r95 → N DMG 설치에서는 옛 서비스가 그 수를 주지 않아 효과가 없다).

### 설치 단계 (`AppInstallationService`)

- **전환 검사에 정책 전달.** `AppInstallation.swift:176-181`의 `updateTransitionGuard`는 정책이 `.preserve`로 고정돼 있다.
  호출자가 정책을 넘기게 한다. 도우미는 기록의 정책을, DMG 설치는 `keepSessionsOpen`을 넘긴다.
  DMG 설치의 대기(`AppInstallationUI.swift:120, 371-377`)도 같은 정책을 쓴다.
- **Claude 설치 보호를 둘로 나눈다.** 지금 `ClaudeRuntimePayloadUse.acquireInstallationGuard`는 배타 admission 잠금과
  "기록 0개"를 함께 요구한다. 설치는 `keepSessionsOpen`일 때 **잠금만** 요구한다. 잠금은 게시와 rollback이 끝날 때까지 잡는다
  (교체 중 새 `claude` 실행을 막는 울타리). "기록 0개" 조건은 실행 사본 정리(`AppBridgeRuntimeBootstrap.swift:55-57`)에 그대로 남긴다.
  기록을 읽을 수 없으면 지금처럼 실패한다.
- 실행 파일 배타 잠금, 업데이트 admission 잠금, 서명·identity·기록 검증, 새 서비스 건강 확인은 바꾸지 않는다.

### 기록 (`AppUpdateJournal`)

- schema 번호는 3을 유지하고 선택 필드 `sessionsStayOpen`(Bool, true일 때만 기록)을 더한다.
  `connectionPolicy`는 schema 3이고 이 값이 true이면 `keepSessionsOpen`이다. `sessions`는 지금처럼 비어 있어야 한다.
- 번호를 4로 올리지 않는 이유: 4를 모르는 이전 빌드가 그 기록을 읽으면 업데이트 창이 "복구 필요"에서 풀리지 않는다
  (`AppUpdateTransaction.swift:569, 735, 770, 796`). 이전 빌드로 내려 설치했을 때 그 상태가 된다.
  선택 필드는 이전 빌드가 무시하므로 끝난 기록을 schema 3으로 읽고 결과만 표시한다.
- 끝나지 않은 기록을 다른 빌드가 이어서 실행하지 않는다는 기존 규칙은 그대로다.

### 화면

- **앱 안 업데이트 창.** 검토 단계의 "세션을 정상 종료한 뒤 확인" 안내와 "세션 종료 확인 — 업데이트" 버튼을 아래로 바꾼다.
  새 버튼은 `beginInstallation(policy: .keepSessionsOpen)`을 부른다.
  - 안내: "열려 있는 세션은 닫지 않아도 됩니다."
  - Claude 기록이 N개 있으면: "Claude 창 N개: 대화는 그대로 이어집니다. Blabee 카드는 그 창을 다시 열면 돌아옵니다.
    지금 떠 있는 Claude 카드와 아직 전달되지 않은 선택은 사라집니다."
  - 사용 중인 실행 사본 가운데 새 앱의 호환 목록에 없는 것이 있으면: "두 버전보다 오래된 Blabee로 연 Codex 창이 있다면
    그 창도 다시 열어야 카드가 뜹니다." 개수는 쓰지 않는다. 조회 결과는 사본의 identity 집합이고 한 사본을 Claude 실행기와
    Codex MCP가 함께 쓸 수 있어, 연결 수나 Codex 여부를 알 수 없다.
  - 버튼: "업데이트".
- **완료 문구.** "Blabee를 업데이트했습니다. 열려 있던 대화는 종료하지 않았습니다. 업데이트 전에 연 Claude 창은 다시 열면 Blabee에 연결됩니다."
- **DMG 설치 창.** 같은 안내 두 줄을 보여 준다. 실행 중인 Pet 종료 요구와 그 문구는 그대로다.
- **"연결 복구 준비"는 두 창에서 보이지 않는다(2026-11-24 결정).** 새 정책에서는 Claude 기록이 업데이트를 막지 않는다.
  그런데 Claude 창을 연 채 이 버튼을 누르면 "Mac을 재시동하라"는 화면으로 넘어가고, 빠져나오려면 받아 둔 업데이트를 버려야 했다.
  이 버튼이 고칠 수 있는 차단 사유도 새 정책에는 없다. 흐름의 코드와 테스트는 남긴다(`offersConnectionRecovery(policy:)`).
- **대기 안내.** 선택이나 승인이 남아 있을 때의 안내는 "취소하고 다시 시작"이 아니라 "기다린다, 처리하면 이어진다"로 쓴다.
  실제로 그렇게 동작하고, 취소하면 받아 둔 파일을 버리기 때문이다.
- **시간 초과.** DMG 설치의 대기와 도우미의 대기가 제한 시간(30초)을 넘기면 시간 초과 문구 아래에 마지막으로 막힌 이유를 함께 보여 준다.
- **검토 단계 상세 문구**는 "다운로드 검증을 마쳤습니다."만 쓴다. 세션 안내는 바로 아래 안내 줄이 맡는다.
- **설치 오류 문구 세 개**(`AppInstallation.swift:81-90`)는 세션 종료를 요구하지 않게 고친다.
  - 설치 대상 사용 중: "Blabee 앱이나 설치된 Blabee 파일을 쓰는 프로세스가 실행 중입니다. Blabee를 종료하고 다시 설치해 주세요.
    Pet에서 연 Codex 관리 세션이 있으면 그것도 종료해 주세요. 터미널에서 연 Codex·Claude 세션은 닫지 않아도 됩니다."
  - 프로세스 확인 불완전: "macOS가 일부 프로세스의 실행 파일을 확인하지 못했습니다. Blabee가 실행 중이라는 뜻은 아닙니다.
    Blabee 앱을 종료했다면 ‘종료 확인 후 교체’를 선택할 수 있습니다."
  - Claude 기록 확인 실패: "Claude 연결 기록을 확인하지 못했거나 Claude 연결이 시작되는 중입니다. 잠시 뒤 다시 시도해 주세요.
    계속되면 Mac을 재시작한 뒤 다시 시도해 주세요."

## 프로세스 검사 결함

`AppInstallationProcessGuard.requireInactive`(`AppInstallationPlatform.swift:69`)는 Mac의 모든 프로세스를 보고,
실행 파일 경로를 읽지 못하는 살아 있는 프로세스가 하나라도 있으면 `processInspectionIncomplete`로 교체를 거부한다.
번들에 Node 실행 파일이 따로 있어 이 검사는 모든 업데이트에서 돈다(`AppInstallation.swift:272, 590-593`).
앱 안 업데이트의 도우미는 `legacyQuitConfirmed: false`로 고정이라 넘어갈 방법이 없다(`AppUpdateTransaction.swift:966`).

경로를 못 읽는 실제 원인은 실행 중에 실행 파일이 지워진 경우다(`proc_pidpath`가 ENOENT). Homebrew가 Codex를 올릴 때,
ChatGPT 앱이 업데이트될 때, 휴지통을 비울 때 생긴다. 11-23에는 Codex 세션의 자식 3개가 해당했다.

**바꾸는 것.** 실행 파일이 지워져 경로가 없는 프로세스를 따로 분류한다.

- 판독기가 "경로 없음"의 이유를 함께 돌려준다. 같은 프로세스 상태에서 두 번 읽어 모두 ENOENT이고 서명 기반 조회
  (`liveProtectedExecutableURL`)도 경로를 주지 못하면 `executableUnlinked`다.
- `requireInactive`는 `executableUnlinked`를 "설치된 Blabee 파일을 쓰지 않는 프로세스"로 센다.
  설치 대상 번들 안의 파일은 경로가 있으므로, 경로가 없는 실행 파일은 지금 교체하려는 파일이 아니다.
- 그 밖의 이유로 경로를 못 읽는 프로세스는 지금처럼 `unresolvedExecutable`이고 교체를 거부한다.
  프로세스 목록 자체를 못 얻는 경우(`processInspectionUnavailable`)도 그대로다.
- 실제로 설치된 실행 파일을 쓰는 프로세스는 이 검사와 별개로 실행 파일 배타 잠금이 막는다(`AppInstallation.swift:273-279`).

**전제 확인.** "지워진 실행 파일은 ENOENT"는 11-23 이 Mac에서 관찰한 것이다(지워진 3개는 errno 2, 좀비 2개는 errno 3).
builder는 실제 프로세스로 확인하는 테스트를 먼저 쓴다(임시 폴더에 복사한 실행 파일을 띄우고 파일을 지운 뒤 판독).
ENOENT가 아니면 구현을 멈추고 보고한다. 사용자 확인으로 넘기는 우회(`legacyQuitConfirmed`)로 바꾸지 않는다.

## 손상된 이전 실행 사본

이전 버전의 실행 사본 정리(`AppBridgeRuntimeStore.collectUnused`)는 터미널에서 시작된 프로세스에서 돌 때
macOS 앱 관리 보호 때문에 중간에 실패해 반쯤 지워진 사본을 남긴다. 그러면 `activeRuntimeIdentities()` 안의
`verifyGeneration`(`AppBridgeRuntimeStore.swift:254`)이 `app_bridge_runtime_store_unverified`를 던지고, 사전 검사가
일반 catch(`AppUpdateTransitionPreflight.swift:209`)에서 다음 업데이트를 보류한다
(r86 사본이 r92 설치를, r89 사본이 r93 업데이트를 막았다).

**바꾸는 것.** `keepSessionsOpen`에서는 사용 중인 실행 사본이 업데이트를 막지 않으므로 이 조회는 표시용이다.
항목 하나의 확인 실패는 넘어가고, 저장소 전체의 확인 실패는 그대로 보류한다.

| 조회 중 생긴 일 | `keepSessionsOpen`에서 |
| --- | --- |
| 세대 폴더 하나가 `verifyGeneration`에 실패(반쯤 지워진 사본) | 그 항목을 "확인 못 한 사본"으로 세고 계속한다. 업데이트를 막지 않는다 |
| `.staging-*` 항목 하나가 확인 실패(`app_bridge_runtime_staging_unverified`) | 위와 같다 |
| 세대 이름이 identity 형식이 아님, 저장소 폴더·잠금 파일 확인 실패(`store.verify`, admission) | 보류(그대로) |
| busy | 대기(그대로) |

확인 못 한 사본이 있으면 화면의 호환 안내 줄을 "두 버전보다 오래된 …" 문구로 보여 준다(호환 여부를 모르므로 있는 것으로 본다).
다른 정책(`preserve`, `userConfirmedSessionClosure`)과 `collectUnused`의 동작은 바꾸지 않는다.

정리 자체(반쯤 지워지는 원인, 사본과 payload가 쌓이는 문제)는 이 설계에서 고치지 않는다.

## 릴리스 도구: 이전 빌드 두 개

새 앱의 호환 목록(`assembly-manifest.json`의 `compatible_previous_runtimes`)은 최대 2개를 담을 수 있지만
`scripts/release/release.mjs:223`은 하나만 넘긴다. 그 하나는 "가장 최근에 finalize한 빌드"라 게시하지 않은 빌드가 끼면
게시된 직전 버전이 빠진다(r95의 목록에는 미게시 r94만 있고 r93이 없다).

**바꾸는 것.** 릴리스 도구가 최근에 finalize한 낮은 번호 빌드 두 개를 넘긴다. r96이라면 기본값은 r95와 r94다.
두 번째는 `--second-previous-app PATH`로 직접 고를 수 있다(2026-11-24 추가). r94는 게시하지 않았으므로 r96은
r95와 r93을 넣는다: `npm run release -- all --build 96 --second-previous-app build/release-public-20261118-r93/signed-app/Blabee.app`.
빌드 단계는 사전 점검이 기록한 이전 앱과 다른 앱으로는 빌드하지 않는다.
허용 요청 종류(네 가지)와 최대 개수(2)는 바꾸지 않는다.

## 업데이트 뒤 열려 있던 창이 겪는 일

조사로 확인한 지금 코드의 동작이다. 이미 나간 빌드로 연 창은 이 동작을 바꿀 수 없다.

**Claude 창**
- `claude` 프로세스에는 신호를 보내지 않고 터미널 설정도 건드리지 않는다(`ClaudeInstalledLauncher.swift:111, 187, 195-196, 219`).
- 실행기는 새 서비스에 다시 등록을 시도하다가 5번 거절되면 그만둔다. 새 서비스가 뜬 뒤 31초에서 150초쯤 걸린다.
  그때 터미널에 한 번 "Blabee 연결이 종료됐습니다. Claude 작업은 계속 사용할 수 있습니다."가 찍힌다.
- 그 뒤 Hook은 매번 exit 0으로 끝나고 모델에 넣는 문맥이 없다. 대기는 최대 2초다. MCP 서버 프로세스는 exit 0으로 끝난다.
- 새 서비스는 옛 실행기를 등록 전에 거절하고, Pet에 옛 세션이나 카드를 보여 주지 않는다.
- 옛 실행 사본은 실행기가 살아 있는 동안 지워지지 않고, payload는 지우는 코드가 없다.

**Codex 창**
- Hook은 매번 설치된 앱에서 새로 실행되므로 업데이트 뒤 새 빌드로 돈다. 교체 중에는 조용히 exit 0이다.
- MCP가 호환 목록에 있으면 다음 프롬프트에서 세션이 다시 등록되고 카드와 승인이 계속 동작한다.
- 목록에 없으면 턴마다 `emit_decision`이 한 번 실패하고(`runtime_compatibility_rejected`) 카드가 뜨지 않는다. 승인은 동작한다.
- 업데이트 순간 진행 중이던 턴은 그 턴의 카드만 잃는다.

## 창 안내 문구 (N 이후 빌드로 연 Claude 창)

실행기가 재등록을 그만둘 때, 설치된 앱의 runtime identity가 자기 것과 다르면 문구를 바꾼다.
"Blabee가 업데이트됐습니다. 이 대화는 그대로 쓸 수 있습니다. 창을 다시 열면 Blabee에 다시 연결됩니다."
identity가 같거나 읽지 못하면 지금 문구를 쓴다. 재시도 횟수와 간격은 바꾸지 않는다.

## 바꾸지 않는 것

- `Contracts/v1`, SQLite schema, 서비스·Keychain 식별자, wire 스키마 문자열, MCP 도구 이름.
- Claude 등록의 cdHash 일치 규칙, Codex 이전 빌드 허용 요청 네 가지와 최대 2개.
- 대기 중인 승인·전달·선택·카드가 있을 때의 대기.
- 실행 파일 배타 잠금, 업데이트 admission 잠금, Claude admission 잠금, 읽을 수 없는 증거에 대한 보류.
- 기록 schema 1·2·3의 기존 해석. 끝나지 않은 기록을 다시 실행하지 않는 규칙.
- 설치된 앱, 실행 중인 서비스·세션, `~/Library/Application Support/Blabee`, shim, `.zshrc` 블록(개발 중에 건드리지 않는다).

## 알려진 한계

- 이미 나간 빌드(r95 이하)로 연 Claude 창은 안내 문구가 옛 문구다.
- 교체 순간 대기 중이던 Stop Hook은 서비스 소켓이 없으면 exit 0으로 끝난다. 폴링(0.5초) 사이에 새 서비스가 먼저 뜬 경우에만
  새 서비스의 identity를 받아 한 번 exit 1로 끝난다. 앱 교체에는 몇 초가 걸리므로 드물다. N으로 연 창도 같고, 이 설계에서 고치지 않는다
  (Node Hook 코드와 payload는 바꾸지 않는다).
- 그만둔 뒤 Hook이 stderr에 한 줄을 남긴다(exit 0). Claude Code가 이를 화면에 보이는지는 확인하지 않았다.
- MCP 서버가 대화 도중 종료됐을 때 Claude Code의 반응은 저장소에서 확인할 수 없다. 실제 확인 항목이다.
- 연결 기록이 하나라도 있으면 실행 사본 정리가 돌지 않는다. 창을 늘 열어 두면 이전 실행 사본(약 138MB)이 업데이트마다 남는다.
  payload(약 112MB)는 원래 지우지 않는다.
- 옛 창이 종료하며 기록을 지우는 순간이 설치의 admission 잠금(5초 대기)과 겹치면 그 기록은 재부팅까지 남는다.
  새 정책에서는 업데이트를 막지 않고 정리만 늦춘다.

- **확인 순간의 겹침.** 사전 검사 순간에 `claude` 창이 막 시작되거나 종료되는 중이면 Claude 잠금을 잡지 못해 업데이트가 한 번 보류된다.
  Pet이 종료된 뒤의 검사 순간에 Codex Hook이 설치된 실행 파일로 잠깐 돌고 있어도 업데이트가 교체 전에 멈추고 기존 앱이 다시 열린다.
  진행 중이던 Codex 턴이 도우미 준비 사이에 끝나 카드가 생기면 30초 뒤 보류된다. 세 경우 모두 앱은 교체되지 않고, 다시 누르면 된다.
  세션을 닫던 때에는 없던 겹침이다. 자동 재시도는 넣지 않았다.
- **Claude 창 안내는 한 번만 읽는다.** 검토 단계에서 한 번 조회하고, 조회가 실패하면 Claude 창 줄 없이 기본 안내만 보인다.
  오래 기다리거나 보류 뒤 다시 눌러도 숫자를 새로 읽지 않는다.
- **대기 중 문구 겹침.** 기다리는 동안 "세션은 닫지 않아도 된다"는 뜻의 문구가 세 군데에 보인다. 관리 Codex 세션 때문에 기다릴 때는
  그 안내와 "관리 세션을 종료해 주세요"가 함께 보인다.
- **Claude 기록이 손상된 드문 경우.** 복구 표식이 남았는데 기록 폴더가 바뀌었거나(수동 정리, 백업 복원) 부팅 ID가 없는 옛 등록 잔재가 남으면
  사전 검사가 계속 보류한다. 이때 문구는 "Mac을 재시작"이라고 하지만 재시작으로 풀리지 않고, 풀 수 있는 "연결 복구 준비"는 창에서 숨겼다.
  흐름의 코드는 남아 있다. 실제로 생기면 그 상태에서만 항목을 보이게 고친다.
- **실행기 안내의 지연.** 실행기는 안내를 찍기 직전에 설치된 앱의 빌드를 읽는다. 한 번, 최대 1초 동안 감독 루프가 멈춘다. 1초를 넘으면 옛 문구가 나온다.
- **테스트 공백.** 새 정책으로 사전 검사 전체를 한 번에 도는 테스트는 없다(관리 Codex, 대기 작업, 저장소는 나뉜 함수로 검사한다).
  설치 경로 프로세스 차단과 도우미의 정책 전달은 새 정책 전용 테스트가 없다. 기존 정책도 같은 상태였다.

## 바꾸는 파일

| 파일 | 내용 |
| --- | --- |
| `app/update/AppUpdateTransitionPreflight.swift` | 정책 case, 위 표의 분기, 열린 세션 요약 |
| `app/update/AppBridgeRuntimeStore.swift` | 표시용 사본 조회(`activeRuntimeInventory`) |
| `app/update/AppUpdateJournal.swift` | 선택 필드, `connectionPolicy` |
| `app/update/AppUpdateTransaction.swift` | 새 버튼 경로, 기록 생성, 도우미의 정책 전달, 대기·완료 문구 |
| `app/update/AppInstallation.swift` | 전환 검사에 정책 전달, Claude 보호 분리, 오류 문구 세 개 |
| `bridges/claude/swift/service/ClaudeRuntimePayloadUse.swift` | 잠금만 잡는 설치 보호 |
| `app/update/AppInstallationUI.swift` | DMG 설치의 정책과 안내 |
| `app/update/PetAutomaticAppUpdateView.swift`, `PetAppUpdateWindow.swift` | 검토 단계 안내와 버튼, 복구 항목 숨김 |
| `app/update/PetAppUpdates.swift` | 업데이트 안내 문구 한 줄 |
| `app/update/AppInstallationPlatform.swift` | `executableUnlinked` 분류 |
| `bridges/claude/swift/service/ClaudeInstalledLauncher.swift`, `ClaudeInstalledLaunchConfiguration.swift` | 업데이트 안내 문구 |
| `scripts/release/release.mjs` | 이전 빌드 두 개, `--second-previous-app` |
| `Tests/swift/BlabeePetTests/` | `AppUpdateAdmissionTests`, `AppUpdateTransactionTests`, `AppInstallationTests`, `AppInstallationFlowTests`, `AppInstallationPlatformTests`, `PetAppUpdateWindowTests`, `AppBridgeRuntimeStoreTests`, `ClaudeInstalledLauncherTests`, `ClaudeRuntimePayloadUseTests` |
| `Tests/AppPackaging/release-driver.test.mjs` | 이전 빌드 두 개 |

`app/update`와 `scripts/release`는 어느 영역에도 속하지 않는 공통 부분이고, `bridges/claude`는 Claude Bridge 영역이다.
이 설계의 승인을 그 범위 확인으로 삼는다.

옛 규칙을 적은 문서와 주석도 함께 고친다: `docs/AUTOMATIC_UPDATES.md:73-76`,
`docs/bridges/claude/product-connection/UPDATE_RUNTIME_HANDOFF.md:25-28, 38, 53-55`, `AUTO_CONNECT.md:181-182`,
`docs/features/SEAMLESS_UPDATES_PLAN_KO.md:71, 152-154, 169-170`, `docs/features/INSTALLER_RUNTIME_LEASE_KO.md`(프로세스 검사 절),
`ClaudeRuntimePayloadUse.swift:125-127`, `AppInstallation.swift:120-122`, `AppUpdateTransitionPreflight.swift:210-212`,
공개 변경 이력 두 개.

## 검증

소스 단계에서 확인할 것:

- `keepSessionsOpen`에서 Claude 기록과 사용 중인 실행 사본(호환·비호환 모두)이 있어도 사전 검사와 설치가 통과한다.
- 같은 정책에서 대기 중인 승인·전달·선택·카드, 관리 Codex 세션, 읽을 수 없는 Claude 기록, 저장소 busy,
  설치 경로 프로세스는 여전히 막는다.
- 설치는 Claude admission 잠금을 게시와 rollback 끝까지 잡고, 기록이 있어도 실패하지 않는다. 정리용 보호는 기록이 있으면 실패한다.
- 기존 두 정책의 동작은 그대로다(기존 테스트 유지).
- `sessionsStayOpen`이 없는 schema 3 기록은 `userConfirmedSessionClosure`로 읽힌다. 값이 있는 기록에서 그 키를 빼고 읽어도 유효하다.
- 실행 파일이 지워진 실제 프로세스가 있어도 `requireInactive`가 통과하고, 다른 이유의 경로 실패는 거부한다.
- 반쯤 지워진 세대나 확인 못 한 `.staging-*` 항목이 있어도 `keepSessionsOpen` 사전 검사가 통과하고, 저장소 자체의 확인 실패는 보류한다.
  같은 fixture에서 다른 두 정책은 지금처럼 보류한다.
- 릴리스 도구가 이전 빌드 두 개를 넘기고, 하나뿐이면 하나만 넘긴다.
- `npm test`, `npm run test:swift` 전체 통과.

빌드·설치 뒤 실제로 확인할 것(소스 검증과 따로 보고한다):

- r95 → N: Claude 창과 Codex 창을 연 채 DMG로 설치한다. 대화가 이어지는지, Claude 창에 종료 안내가 한 번 찍히는지,
  MCP 종료에 Claude Code가 어떻게 반응하는지, 그 창을 다시 열면 카드가 뜨는지, Codex 창에서 카드가 계속 뜨는지 본다.
- N → 그다음 빌드: 같은 조건에서 앱 안 업데이트로 확인한다. 새 안내 문구도 이때 확인한다.

## builder에게 맡기는 것

- 새 정책 분기의 코드 구조, 새 타입·함수 이름, 테스트 이름.
- 화면 문구의 영문판과 세부 배치(위 한국어 문구의 뜻은 유지).
- `executableUnlinked` 판정을 판독기 어디에 둘지와 재시도 구조.
- 사용 중인 사본의 호환 여부와 확인 못 한 항목 수를 돌려주는 조회 함수의 모양과 위치(`AppBridgeRuntimeStore`에 표시용 조회를 따로 두는 방식 등).

## 검토 기록

- 2026-11-23 builder 검토: 문서가 소스와 어긋난 곳 세 군데를 고쳤다(반쯤 지워진 사본의 오류 코드, 호환 안내의 개수, 대기 검사가 Codex 쪽만 본다는 점).
  정한 것: 사본 조회는 항목 단위 실패만 넘어간다, 호환 안내에 개수를 쓰지 않는다, Stop Hook exit 1은 고치지 않는다.
  사용자 확인으로 남긴 것: Claude 창에 남은 카드와 선택을 기다릴지.
- 2026-11-24 구현 뒤 검토(검사·잠금 쪽, 흐름·화면 쪽 각 1회): 막아야 할 것을 통과시키는 경로와 기존 두 정책의 변화는 찾지 못했다.
  고친 것: "연결 복구 준비"의 막다른 길, 시간 초과 안내에 이유가 빠지던 것, "취소하고 다시 시작하라"는 틀린 안내,
  릴리스 도구에서 두 번째 이전 빌드를 고를 수 없던 것, 설치 오류 문구 세 개와 업데이트 안내 문구의 세션 종료 요구.
  고치지 않고 "알려진 한계"에 적은 것: 확인 순간의 겹침, 안내를 한 번만 읽는 것, 대기 중 문구 겹침, 테스트 공백.
- 2026-11-24 프로세스 검사: 실행 파일이 지워진 살아 있는 프로세스가 ENOENT로 읽히는 것을 이 Mac(macOS 27.2.1)에서 테스트로 확인했다.
  시스템 `sleep`을 복사해 띄우는 방식은 macOS가 복사본을 서명 오류로 종료시켜 쓸 수 없었고, 테스트 안에서 작은 C 도우미를 컴파일해 띄운다.
- 2026-11-24 변경 이력 정정: r92 항목의 "앱 업데이트로도 Claude 연결이 끝나지 않는다"는 사실이 아니어서 고쳤다.

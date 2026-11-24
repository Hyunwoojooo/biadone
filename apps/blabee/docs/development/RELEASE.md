# 공개 릴리스 절차

2026-11-12부터 공개 릴리스는 `scripts/release/release.mjs` 하나로 진행한다. r89~r91은 릴리스마다 gitignore된
`build/release-public-*/` 폴더에 스크립트를 복사하고 빌드 번호와 경로를 손으로 고쳤다. r91은 전체 테스트와 번들 런타임 검사보다
공증이 먼저 끝났고, r90은 공증 뒤에 번들 런타임 검사로 폐기됐다. 이 드라이버는 그 순서를 코드로 막는다.

## 사용

```sh
npm run release -- all --build 92
# 또는 단계별
npm run release -- preflight --build 92
npm run release -- test --build 92
...
# 호환 목록의 두 번째 이전 앱을 직접 고를 때(아래 "이전 서명 앱" 참고)
npm run release -- all --build 96 --second-previous-app build/release-public-20261118-r93/signed-app/Blabee.app
```

| 단계 | 하는 일 | 앞 단계 증거 없이 실행하면 |
| --- | --- | --- |
| `preflight` | `apps/blabee` 작업 트리가 깨끗한지, 커밋, 입력 지문, 이전 서명 앱·Node 런타임 위치 기록 | - |
| `test` | `npm run test:release`(루트 Node, Cloud SQL, Claude 브릿지 Node·shared-engine, Swift 전체) | 거부 |
| `prepare` | Claude 런타임 payload 준비 | 거부 |
| `package` | `npm run test:t012` | 거부 |
| `build` | `scripts/build-release-dmg.mjs` | 거부 |
| `inspect` | DMG·앱 서명, Info.plist, 계약 pin, 번들 Claude 소스와 checkout 일치, 홈 경로 미포함 | 거부 |
| `payload` | 서명된 앱의 실제 번들 런타임을 앱이 받아들이는지(`ClaudeRuntimePayloadTests/actualPackagedRuntime`) | 거부 |
| `notarize` | `npm run notarize:dmg` | 거부. 되돌릴 수 없는 단계라 `test`·`payload` 통과 기록이 없으면 제출하지 않는다 |
| `finalize` | stapler, Gatekeeper, 공증 전후 앱 동일성, provenance(커밋 포함), provenance 커밋에 로컬 태그 생성 | 거부 |

- 각 단계는 릴리스 폴더에 `step-<단계>.json`을 남긴다. 다시 실행하면 기존 기록을 덮어쓰지 않고 실패한다. 다시 하려면 해당 파일을 지운다.
- `test` 이후 모든 단계는 입력 지문이 그대로이고 작업 트리가 깨끗한지 다시 확인한다. 그래서 provenance의 `source_commit`이 실제 빌드 소스다.
- **이전 서명 앱(2026-11-24부터 최대 두 개).** 빌드는 이전 서명 앱을 새 앱의 호환 목록에 넣는다. 이 목록이 업데이트 뒤에도 Blabee 카드가 이어질
  Codex 창의 이전 빌드를 정한다([설계](../features/UPDATE_WITH_OPEN_SESSIONS_DESIGN.md)의 "릴리스 도구: 이전 빌드 두 개").
  기본값은 번호가 낮은 **마무리된** 릴리스 폴더 가운데 가장 최근 것과 그다음 것이다(폐기된 r90 같은 폴더는 건너뛴다). 마무리된 폴더가 하나뿐이면 하나만 넣는다.
  첫 번째는 `--previous-app`, 두 번째는 `--second-previous-app`으로 지정할 수 있다. 두 번째가 첫 번째와 같은 앱이면 거부한다.
- **게시하지 않은 빌드가 사이에 낀 경우.** 마무리했지만 게시하지 않은 빌드도 기본값에 잡힌다. 그때는 `--second-previous-app`으로 게시된 빌드를 직접 고른다.
  예: r96의 기본값은 r95와 r94(미게시)다. r95와 r93을 넣으려면
  `npm run release -- all --build 96 --second-previous-app build/release-public-20261118-r93/signed-app/Blabee.app`으로 실행한다.
  단계를 따로 실행할 때는 모든 단계에 같은 옵션을 준다.
- `preflight`는 이전 앱 두 개의 위치를 기록하고, `build`는 이전 앱이 그 기록과 다르면 거부한다. 바꾸려면 `step-preflight.json`을 지우고 `preflight`를 다시 실행한다.
- Node 런타임은 기본값으로 가장 최근의 **마무리된** 릴리스 폴더에서 찾는다. `--node-runtime`으로 지정할 수 있다.
- 버전별 확인(예: r91의 Codex 0.166.0 CDHash 포함 여부)은 드라이버에 넣지 않는다. 필요하면 해당 기능의 테스트로 넣는다.

## 아직 수동인 것

`finalize`가 출력하는 체크리스트를 따른다.

1. `finalize`가 만든 로컬 태그 `blabee-v0.1.0+build.N`을 푸시한다(`git push origin <태그>`). 같은 이름의 태그가 다른 커밋을 가리키면 `finalize`가 provenance를 쓰기 전에 실패한다.
   먼저 `git fetch --tags`로 원격 태그를 받아 두면 원격과 어긋난 태그도 이 검사에 걸린다.
2. 푸시한 태그로 GitHub 릴리스(`Hyunwoojooo/biadone`)를 만든다(`gh release create <태그> --verify-tag`). 태그 없이 만들면 GitHub가 기본 브랜치 끝에 새 태그를 만든다.
   DMG와 `.sha256`을 올린다. r91 폴더의 `github-publication/*.py`를 참고한다.
3. `finalize`가 `README.md`·`README.ko.md`의 다운로드 링크를 새 빌드로 바꾼다(`scripts/release/update-readme.mjs`). GitHub 릴리스가 공개된 뒤 별도 커밋한다. 공개 문서 저장소(`Biadone/blabee`)는 손으로 갱신한다.
4. 이전 빌드에서 앱 안 업데이트로 새 빌드를 설치해 본다. 지금까지 릴리스 검증에서 한 번도 실행되지 않은 경로다.

## 빌드와 커밋의 대응

- r91 태그는 provenance의 빌드 커밋(`aba89cb`)을 가리킨다. r92부터는 `finalize`가 같은 방식으로 태그를 만든다.
- r84~r89 원격 태그는 모두 r83 체크포인트 커밋(`e8801a2`)을 가리킨다. 실제 빌드 소스가 아니다. r89 provenance의 커밋(`6eb6be8`)도
  미커밋 변경이 섞인 상태라 소스를 정확히 재구성할 수 없다. 공개 태그를 옮기지 않고 이 기록으로 남긴다.

## CI

`.github/workflows/blabee-ci.yml`(2026-11-17)은 GitHub macOS 러너에서 Node 전체, Cloud SQL, Claude 브릿지 Node, Swift 전체를 돌린다.
2026-11-18부터 자동 실행(push·PR)을 끄고 수동 실행(`workflow_dispatch`)만 남겼다. 수동 실행은 이 파일이 기본 브랜치에 있어야 보인다.
끈 이유: macos-26 러너의 가장 새 Xcode가 26.6(Swift 6.3.3)이고, 이 컴파일러는 `Binding(set:)`에 메서드 참조를 넘긴 SwiftUI 코드
(`app/ui/PetLocalization.swift:124` 외 4곳)에서 충돌한다. 릴리스는 Xcode 27로 빌드하므로 실제와 다른 컴파일러를 검사하게 된다.
첫 두 실행(run 44242472820, 44245092748)의 실패는 모두 이 충돌이었다. 러너에 Xcode 27이 들어오거나 외부 PR을 받게 되면 다시 켠다.
릴리스 게이트는 여전히 로컬 `npm run release -- test`다.
CI에서 돌릴 수 없는 검사(실제 Codex·Claude 실행, Keychain, 서명·공증)는 릴리스 단계에만 있다.

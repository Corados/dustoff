<h1 align="center"><img src="Assets/Dustoff.png" alt="" width="56">&nbsp; Dustoff</h1>

<p align="center"><strong>맥이나 SD 카드에서 용량을 차지하는 항목을 찾고, 확인한 것만 휴지통으로 옮기세요.</strong></p>

<p align="center"><a href="README.md">English</a> | <strong>한국어</strong></p>

<p align="center"><img src="docs/images/review.png" alt="예시 데이터로 표시한 Dustoff 정리 목록과 AI 대화 화면" width="860"></p>

## 왜 Dustoff인가요?

Finder에서 용량은 볼 수 있지만, 어떤 앱을 아직 쓰는지, 파일이 어느 프로젝트에 속하는지, 실제로 무엇이 옮겨질지는 따로 확인해야 합니다. Dustoff는 정리 후보, 선택한 경로, 이동 직전의 최종 확인을 한 창에 모았습니다.

| 사용자가 하는 일 | Dustoff가 하는 일 |
|---|---|
| 앱을 열거나 저장 장치 메뉴에서 연결된 SD 카드를 고릅니다. | 선택한 저장 장치를 조사합니다. 맥에서는 앱과 관련 파일도 함께 확인합니다. |
| 목록을 살펴보거나 AI에 찾고 싶은 항목을 말합니다. | 왼쪽에 일치하는 항목을 표시합니다. **전체 목록 보기**를 누르면 기존 조사 결과로 돌아갑니다. |
| 항목에 체크하고 이동을 확인합니다. | 이동할 경로와 용량을 보여줍니다. 사용자가 확인한 항목을 macOS 휴지통으로 옮깁니다. |

## 설계 원칙

- **로컬 조사.** 경로·크기·날짜를 색인으로 보관해 검색합니다. 한글과 영문 표기 경로를 함께 찾고 영상, 자막, 메타데이터를 구분합니다.
- **선택형 AI.** 기본 정리 기능은 계정 없이 쓸 수 있습니다. 대화를 켜면 설치한 Claude Code나 Codex CLI로 메시지와 검색에 필요한 파일 정보를 보냅니다. 대화 도구는 파일 내용을 읽지 않습니다.
- **직접 최종 확인.** 외장 저장 장치의 파일은 앱에서 직접 체크합니다. 이동할 경로는 확인 창에서 한 번 더 볼 수 있으며, 휴지통을 비워야 용량이 확보됩니다.

## 빠른 시작

macOS 15 이상과 Swift 6을 포함한 Xcode Command Line Tools가 필요합니다. 비공개 GitHub 저장소 접근 권한으로 내려받을 수 있습니다.

```sh
git clone https://github.com/Corados/dustoff.git
cd dustoff
./build.sh
open build/Dustoff.app
```

- **SD 카드와 외장 저장 장치.** Finder에 장치가 나타나면 Dustoff 상단 **저장 장치** 메뉴에서 고르세요. 선택할 때 조사를 시작합니다. 휴지통 이동에는 macOS 접근 권한과 장치 쓰기 권한이 필요합니다.
- **AI와 정리.** Claude 또는 Codex를 선택하고 설치와 로그인 안내를 따르세요. “이 프로젝트에서 영상만 보여줘”, “이 앱의 캐시만 체크해 줘”처럼 요청할 수 있습니다.
- **다시 스캔.** 파일을 추가하거나 바꿨다면 새로고침을 누르세요. 외장 저장 장치에는 별도의 조사 결과와 검토 목록이 있습니다.

## 개발

```sh
swift test
```

기본 테스트는 임시 파일을 사용합니다. 실제 대화 테스트는 Claude에 `DUSTOFF_LIVE_FILE_CHAT=1`, Codex에 `DUSTOFF_LIVE_CODEX=1`을 지정해 켤 수 있습니다. `DUSTOFF_TEST_IMAGE`에 테스트용 디스크 이미지의 마운트 경로를 지정하면 실제 휴지통 이동과 복원을 확인할 수 있습니다.

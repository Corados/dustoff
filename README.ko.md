<h1 align="center"><img src="Assets/Dustoff.png" alt="" width="56">&nbsp; Dustoff</h1>

<p align="center"><strong>맥이나 SD 카드에서 용량을 차지하는 항목을 찾고, 확인한 것만 휴지통으로 옮기세요.</strong></p>

<p align="center"><a href="README.md">English</a> | <strong>한국어</strong></p>

<p align="center"><img src="docs/images/review.png" alt="예시 데이터로 표시한 Dustoff 정리 목록과 AI 대화 화면" width="860"></p>

## 왜 Dustoff인가요?

<p align="center"><img src="docs/images/comic-why.png" alt="네컷만화: 흰 고양이가 꽉 찬 저장 공간을 보고, 버튼 하나짜리 정리 앱을 의심하고, 책상 주변의 먼지 쌓인 물건을 발견하고, 체크한 것만 휴지통으로 옮긴다" width="860"></p>

<table>
<tr>
<td width="50%"><strong>①</strong> 저장 공간이 거의 꽉 찼습니다.</td>
<td width="50%"><strong>②</strong> 버튼 하나짜리 정리 앱은 무엇을 지울지 알려 주지 않습니다.</td>
</tr>
<tr>
<td><strong>③</strong> 알고 보니 안 여는 앱과 오래 손대지 않은 폴더가 자리를 차지하고 있었습니다.</td>
<td><strong>④</strong> Dustoff는 경로를 하나하나 보여 주고, 애매한 것은 체크하지 않고, 확인한 것만 휴지통으로 옮깁니다.</td>
</tr>
</table>

Finder에서 용량은 볼 수 있지만, 어떤 앱을 아직 쓰는지, 파일이 어느 프로젝트에 속하는지, 실제로 무엇이 옮겨질지는 따로 확인해야 합니다. Dustoff는 정리 후보, 선택한 경로, 이동 직전의 최종 확인을 한 창에 모았습니다.

| 사용자가 하는 일 | Dustoff가 하는 일 |
|---|---|
| Dustoff를 엽니다. | 앱과 앱 없는 파일부터 조사합니다. 첫 실행에서 폴더 접근 방식을 정하면 폴더·파일·용량 변화 조사도 시작됩니다. 다음 실행부터는 다섯 목록을 자동으로 조사합니다. |
| 목록을 살펴보거나 AI에 찾고 싶은 항목을 말합니다. | 왼쪽에 일치하는 항목을 표시합니다. **전체 목록 보기**를 누르면 기존 조사 결과로 돌아갑니다. |
| 항목에 체크하고 이동을 확인합니다. | 이동할 경로와 용량을 보여줍니다. 사용자가 확인한 항목을 macOS 휴지통으로 옮깁니다. |

## 사용 방법

<p align="center"><img src="docs/images/comic-how.png" alt="네컷만화: 고양이가 조사를 시작하고, 가장 큰 항목을 가리키고, 대화창의 앱 정리 메이드에게 답하고, 휴지통 이동을 확인한다" width="860"></p>

<table>
<tr>
<td width="50%"><strong>①</strong> Dustoff를 열면 맥을 조사합니다.</td>
<td width="50%"><strong>②</strong> 마지막 사용일과 크기를 보고 체크합니다.</td>
</tr>
<tr>
<td><strong>③</strong> 대화창의 앱 정리 메이드에게 물어보세요. 동의한 것만 체크합니다.</td>
<td><strong>④</strong> 경로를 모두 확인하고 옮깁니다. 휴지통으로 가니 되돌릴 수 있습니다.</td>
</tr>
</table>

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

- **언어.** 선호 언어에 한국어가 있으면 한국어로, 없으면 영어로 나옵니다. Dustoff만 바꾸려면 시스템 설정 › 일반 › 언어 및 지역 › 앱에서 고르세요.
- **폴더 접근.** 처음에 **폴더 함께 허용…**을 누르고 Finder 선택창에서 ⌘ 키로 문서·다운로드·데스크탑을 함께 고르세요. Dustoff가 고른 위치의 접근을 이 Mac에 기억합니다. **기존 권한 사용**을 고르면 macOS가 필요한 위치를 개별 확인합니다. 다른 위치는 **저장 장치 → 폴더 함께 허용…**에서 추가할 수 있습니다.
- **SD 카드와 외장 저장 장치.** 시작할 때 연결된 장치의 폴더와 파일도 Mac과 함께 조사합니다. 나중에 연결한 장치는 **폴더** 또는 **파일** 탭에서 **조사**를 눌러 반영하세요. 휴지통 이동에는 macOS 접근 권한과 장치 쓰기 권한이 필요합니다.
- **AI와 정리.** Claude 또는 Codex를 선택하고 설치와 로그인 안내를 따르세요. “이 프로젝트에서 영상만 보여줘”, “이 앱의 캐시만 체크해 줘”처럼 요청할 수 있습니다.
- **다시 스캔.** 파일을 추가하거나 바꿨거나 새 장치를 연결했다면 해당 탭에서 **조사**를 다시 누르세요. 연결을 해제하면 해당 장치의 결과와 체크가 목록에서 빠집니다.

## 개발

macOS는 앱의 서명으로 폴더 접근 허용을 기억합니다. `./build.sh`는 키체인에 Apple Development 인증서가 있으면 그것으로 서명하므로(Xcode에 무료 Apple ID만 등록해도 생깁니다), 한 번 허용한 접근이 다시 빌드해도 유지됩니다. 다른 인증서를 쓰려면 `DUSTOFF_SIGN_IDENTITY`를 지정하세요. 인증서가 없으면 임시 서명이 되고, 빌드할 때마다 macOS가 다시 묻습니다.

```sh
swift test
```

기본 테스트는 임시 파일을 사용합니다. 실제 대화 테스트는 Claude에 `DUSTOFF_LIVE_FILE_CHAT=1`, Codex에 `DUSTOFF_LIVE_CODEX=1`을 지정해 켤 수 있습니다. `DUSTOFF_TEST_IMAGE`에 테스트용 디스크 이미지의 마운트 경로를 지정하면 실제 휴지통 이동과 복원을 확인할 수 있습니다.

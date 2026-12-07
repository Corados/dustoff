# AI 캐시를 "옮길 수 있음"으로 바꾸기 전에 하는 검증

"AI 도구 저장공간" 탭은 아래 다섯 폴더를 휴지통 이동 후보로 본다. 다만 `Sources/Dustoff/AIStorage.swift`의 `verified` 목록에 있는 앱 버전과 폴더의 조합만 실제로 옮길 수 있고, 나머지는 용량만 보여준다. 이 목록은 처음에 비어 있다.

| 앱 | 프로필 | 후보 폴더 |
|---|---|---|
| Claude (`com.anthropic.claudefordesktop`) | `~/Library/Application Support/Claude` | `Code Cache`, `GPUCache`, `Cache` |
| Codex (`com.openai.codex`) | `~/Library/Application Support/Codex` | `Code Cache`, `GPUCache` |

조합 하나를 목록에 넣으려면 사람이 아래 절차를 직접 통과시켜야 한다. 가짜 폴더로 돌리는 단위 시험은 이 증거가 되지 않는다.

## 준비

1. 평소 쓰는 계정이 아닌 곳에서 한다. 별도 macOS 표준 사용자를 새로 만들거나 일회용 macOS 가상 머신을 쓴다. 임시 폴더만 따로 지정하는 것으로는 부족하다. 로그인이 키체인에도 걸려 있기 때문이다.
2. 그 사용자에서 검증할 앱을 설치하고 **테스트 계정**으로 로그인한다. 평소 계정의 프로필이나 키체인 항목을 복사하지 않는다.
3. 앱의 표시 버전과 빌드 번호를 둘 다 적어 둔다. `defaults read /Applications/<앱>.app/Contents/Info CFBundleShortVersionString`과 `defaults read /Applications/<앱>.app/Contents/Info CFBundleVersion`으로 본다. 표시 버전이 같아도 빌드 번호가 다르면 다른 빌드로 본다. Codex 앱은 이 Mac에서 `/Applications/ChatGPT.app`이다.

## 폴더 하나마다

1. 테스트 대화를 하나 만들고 다시 열어 본다. 후보 폴더가 실제로 생겼는지, 그리고 방금 한 일로 그 폴더가 쓰였는지 확인한다. Finder에서 폴더의 수정일이 방금으로 바뀌었으면 쓰인 것이다. 쓰이지 않은 폴더로는 검증이 되지 않는다.
2. 앱을 완전히 종료한다. 활성 상태 보기에서 그 앱 이름의 도우미 프로세스도 남아 있지 않은지 본다.
3. 후보 폴더 **하나만** Finder에서 휴지통으로 옮긴다. Dustoff도 같은 방식(휴지통 이동)으로 옮긴다.
4. 앱을 다시 켠다. 아래를 모두 확인한다.
   - 정상으로 켜진다.
   - 다시 로그인하라고 하지 않고 같은 계정이다.
   - 아까 만든 테스트 대화가 다시 열린다.
   - 그 기능을 쓴 뒤 같은 자리에 폴더가 다시 생긴다.
5. 하나라도 어긋나면 그 조합은 넣지 않는다. 휴지통에서 폴더를 되돌려 놓는다.

## 통과한 조합 넣기

첫 조합을 등록하기 전에는 이동 직전 대상 교체, 실행 경로를 확인할 수 없는 도우미, 서로 다른 빌드의 복수 설치, 외장 홈 디스크 교체 후 복원도 처리하고 시험해야 한다. 그때까지 배포용 목록은 비워 둔다.

`AIStorage.verified`에 통과한 빌드와 폴더를 그대로 적는다. 빌드 이름은 표시 버전과 빌드 번호가 같으면 그 값 하나, 다르면 `표시 버전 (빌드 번호)` 모양이다.

```swift
static let verified: Set<Verified> = [
    Verified(tool: .claude, build: "18.35363.2", folder: "Cache"),
    Verified(tool: .codex, build: "26.1201.41126 (33981)", folder: "GPUCache"),
]
```

앱이 업데이트되면 버전이 달라져서 다시 용량만 보여주게 된다. 새 버전에서 절차를 다시 통과시킨 뒤 줄을 추가한다. Claude에서 통과한 결과를 Codex에 쓰지 않는다. `Partitions` 아래에 있는 같은 이름의 폴더로 넓히지 않는다.

---

# Verifying an AI cache before it becomes movable

The AI Tool Storage tab treats the five folders above as candidates. Only an app version and folder pair listed in `AIStorage.verified` (`Sources/Dustoff/AIStorage.swift`) can be moved to the Trash; everything else is shown as size only. The list ships empty.

To add a pair, a person runs this check. Unit tests on fake folders do not count.

1. Use a separate standard macOS user or a disposable macOS VM, never your everyday account. A temporary profile folder is not enough, because the login also depends on the Keychain.
2. Install the app there and sign in with a **test account**. Do not copy your real profile or Keychain items.
3. Note both the app version (`CFBundleShortVersionString`) and the build number (`CFBundleVersion`). The build name is the version alone when the two are equal, otherwise `version (build number)`.
4. Create a test conversation, reopen it, and confirm the candidate folder exists and was just used (its modification date changed).
5. Quit the app completely, helpers included.
6. Move **one** candidate folder to the Trash in Finder.
7. Launch the app again and confirm all of these: it starts normally, it is still signed in to the same account, the test conversation reopens, and the folder is created again after use.
8. If anything fails, do not add the pair, and put the folder back from the Trash.

Before enabling the first pair, handle and test a target replaced immediately before a move, a helper whose executable path is unavailable, multiple installed builds, and restoration after the external home disk is replaced. Keep the shipping list empty until then.

Add each passing pair to `AIStorage.verified` with the exact version string. A new app version needs a new check. A Claude result never applies to Codex, and the rule never extends to same-named folders under `Partitions`.

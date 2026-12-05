# 말글

> Push-to-talk dictation in the macOS menu bar: hold a hotkey, speak, release, and a local whisper.cpp model types it at the caret. No server.

macOS 메뉴바 받아쓰기 앱. 단축키(기본 F2)를 누르고 있는 동안 마이크로 녹음하고, 손을 떼면 로컬 whisper.cpp 모델로 받아써서 캐럿 위치에 붙여넣습니다. 서버 없이 whisper.cpp를 라이브러리로 직접 연결해 씁니다. 모델 가중치는 파일 매핑으로 올려서, 모델을 올린 동안 앱의 메모리(footprint)가 약 800MB에서 약 200MB입니다.

## 한눈에 보기

- **F2 받아쓰기**: 단축키(F1~F12 중에서 고름, 기본 F2)를 누르는 동안 녹음하고 떼면 받아쓰기 → 치환 → Cmd+V. 최대 30초이고, 녹음 중에는 캐럿 근처에 작은 HUD(남은 초, 입력 레벨)가 뜹니다.
- **마이크 자동 복구**: 마이크는 단축키를 누를 때만 열고, 녹음이 끝나면 1초 뒤 닫습니다. 시작이 실패하거나 응답이 없으면 캡처를 다시 만듭니다.
- **모델 메뉴**: 모델 폴더의 `ggml-*.bin` 중에서 고르면 그 모델을 다시 올립니다. 화면 잠금·시스템 잠자기 때는 모델을 내렸다가 다시 올립니다. 기본 모델은 `ggml-batisay-ko-turbo-q5_0.bin`입니다.
- **치환표 메뉴**: 받아쓰기 결과를 `replace.tsv` 규칙(`원문<TAB>바꿀 말`)대로 바꿉니다. 2초마다 파일을 다시 읽고, 다시 읽을 때마다 백업을 남깁니다.

## 설치 및 실행

**요구 사항**: Swift 6 도구 모음(`swift-tools-version 6.0`, Xcode 또는 CLT), git, patch, cmake(보통 `brew install cmake`).

**최소 macOS**: 실행 파일은 14입니다. 다만 `build-whisper.sh`로 빌드한 whisper.cpp dylib 는 빌드한 macOS 버전이 최소가 됩니다(macOS 27 에서 빌드하면 27.0). 그래서 그 앱은 빌드한 OS 보다 오래된 macOS 에서는 로드되지 않습니다. 더 오래된 macOS 도 지원하려면 `build-whisper.sh`의 cmake 명령에 `-DCMAKE_OSX_DEPLOYMENT_TARGET=14.0` 을 더하세요. 이 조합은 확인하지 않았습니다.

### 소스에서 설치

```sh
git clone --recursive https://github.com/mkdir-run-dev/malgeul.git
cd malgeul

./build-app.sh release --install
```

- `--recursive` 없이 clone 했다면 `git submodule update --init`을 먼저 하세요.
- `build-app.sh`는 `build/말글.app`을 만들고, `--install`이면 `/Applications/말글.app`에 놓습니다. 말글이 실행 중이면 설치하지 않습니다.
- `--install` 없이 `./build-app.sh release`만 하면 번들만 만듭니다.

> [!IMPORTANT]
> **기본 모델은 앱이 내려받지 않습니다.** 직접 모델 폴더에 넣어야 하고, 모델이 없으면 메뉴에 안내가 나옵니다.

### 모델 내려받기

```sh
mkdir -p ~/Library/Application\ Support/말글/models
curl -L -o ~/Library/Application\ Support/말글/models/ggml-batisay-ko-turbo-q5_0.bin https://huggingface.co/batiai/batisay-ko-turbo/resolve/main/ggml-batisay-ko-turbo-q5_0.bin
```

- 모델 폴더는 `~/Library/Application Support/말글/models/`이고, whisper.cpp 용 `ggml-*.bin`을 넣습니다. 기본 이름은 `ggml-batisay-ko-turbo-q5_0.bin`이고, Hugging Face의 `batiai/batisay-ko-turbo`에서 구합니다.
- 다른 `ggml-*.bin`을 같은 폴더에 넣으면 메뉴의 '모델'에서 고를 수 있습니다.

설치한 뒤 말글을 열고 아래 권한을 켜면 메뉴바에서 쓸 수 있습니다.

## 권한 및 설정

앱을 실행한 뒤 시스템 설정의 "개인정보 보호 및 보안"에서 켭니다. 없는 권한만 앱 메뉴에 버튼으로 나옵니다. 앱 이름은 말글(실행 파일 `Malgeul`, 번들 ID `com.bagjongyeon.malgeul`)입니다.

| 권한 | 필요 여부 |
|---|---|
| 손쉬운 사용 | 필수 (단축키, 캐럿 위치, Cmd+V). 메뉴 항목: "손쉬운 사용 허용하기" |
| 마이크로폰 | 필수. 아직 묻지 않았으면 메뉴 항목 "마이크 권한 요청", 거부 상태면 "마이크 설정 열기" |
| 입력 모니터링 | 필수 아님. 메뉴 항목 "입력 모니터링 설정 열기". 단축키가 반응하지 않으면 켜세요 |

권한이 이상하면 `tccutil reset All com.bagjongyeon.malgeul`로 초기화할 수 있습니다.

- **서명**: 고정 서명은 재빌드해도 권한이 유지됩니다. ad-hoc 서명은 재빌드할 때마다 OS가 다른 앱으로 보므로 권한을 다시 켜야 합니다. `build-app.sh`는 `SIGN_IDENTITY`에 지정한 인증서, 없으면 첫 `Apple Development` 인증서, 그것도 없으면 ad-hoc으로 서명합니다.
- **치환표**: 첫 실행 때 번들 기본값(`Resources/replace.default.tsv`)을 복사해 `~/Library/Application Support/말글/replace/replace.tsv`를 만듭니다. 형식은 `원문<TAB>바꿀 말`이고 `#`로 시작하는 줄은 주석입니다. 설정 키 `replaceTablePath`로 다른 파일을 지정할 수 있습니다.
- **로그인 시 자동 실행**: `로그인 시 자동 실행` 토글입니다.
- **로그**: `~/Library/Logs/말글/malgeul.log`. 모델을 올릴 때마다 파일 매핑을 썼는지가 남고, 복사본을 만들었으면 그 시간과 크기도 남습니다.

## 모델 비교 결과

whisper.cpp 를 쓰게 된 근거입니다. Python 프로토타입 단계(2026-11-26, Apple M4 Pro)에서 음성 4개를 모델별로 돌린 결과입니다.

| 모델 | 맞힌 문장 | 음성 1개 인식 시간 | 비고 |
|---|---|---|---|
| whisper.cpp (large-v3-turbo q5_0, Metal) | 4/4 | 약 0.86초 | 영어 용어까지 정확 |
| whisper (sherpa-onnx turbo int8) | 4/4 | 약 0.8초 | 같은 정확도. CPU 라 스레드 6 필요 |
| moonshine, zipformer-ko, sensevoice | 각 1/4 | 0.04~0.07초 | 빠르지만 코딩 용어를 틀림 |
| streaming zipformer | 0/4 | 약 0.15초 | 한글 문장도 틀림 |
| sensevoice (2025-09-09) | 0/4 | - | 한국어 인식 실패 |

> [!IMPORTANT]
> **정확도와 속도를 함께 준 모델은 whisper.cpp 하나입니다.** 그래서 말글은 whisper.cpp 를 라이브러리로 직접 연결해 씁니다.

음성 3개는 macOS 내장 음성(Yuna)으로 만들어 실제 마이크 음성과 결과가 다를 수 있습니다. 인식문 원문과 측정 조건은 [results.md](docs/history/results.md)에 있습니다.

---

<details>
<summary>상세 동작 규칙 (받아쓰기, 마이크 복구, 모델, 치환표)</summary>

### F2 받아쓰기

- 누르는 동안 녹음하고 떼면 받아쓰기 → 치환 → Cmd+V. 최대 30초이며, 30초가 되면 누르고 있어도 끝냅니다.
- 녹음 표시는 캐럿 근처에 뜨는 작은 HUD(스피너, 남은 초, 입력 레벨)입니다. 위치는 캐럿 → 포커스 요소 → 포커스 창 순으로 찾고, 다 실패하면 마우스 근처에 뜹니다. 받아쓰기 중인 텍스트 미리보기는 없습니다.
- 버리기: 0.4초 미만, 전체 RMS 0.004 미만(무음), 알려진 환각 문구이면서 1초 이하·RMS 0.02 미만인 경우.
- 단축키는 F1~F12 중에서 고릅니다. Chromium 계열 앱에서는 캐럿을 찾기 위해 접근성 트리 요청(AXManualAccessibility)을 켭니다.

### 마이크 자동 복구 (AVCaptureSession 오디오 기반)

- 마이크는 단축키를 누를 때만 열고, 녹음이 끝나면 1초 뒤 닫습니다. 그 사이에 다시 누르면 닫지 않고 그대로 씁니다.
- 열 때마다 캡처를 새로 만들고 장치를 UID로 다시 찾습니다. 장치명에 `MATA STUDIO C300`이 있으면 그것, 없으면 기본 입력입니다.
- 시작이 실패하면 최대 6회 다시 시도하고, 한 번의 시작은 최대 5초만 기다립니다.
- 열린 뒤 0.5초 안에 버퍼가 하나도 안 오면 캡처를 버리고 다시 만듭니다(최대 3회, 재시도마다 0.3초씩 더 기다림). 모두 실패하면 HUD에 `마이크 응답 없음 — C300 다시 꽂기`를 보입니다.
- 캡처 오류·중단, 장치 연결 끊김, 장치 목록, 기본 입력, 선택 장치의 샘플레이트와 alive 를 감시하다가 바뀌면 다시 만듭니다. 버퍼의 포맷(48k/96k, 채널 수)이 바뀌면 변환기를 그 포맷에 맞춰 새로 만듭니다.
- 시작과 닫기는 별도 스레드에서 하므로 CoreAudio가 느려도 메인 스레드와 단축키는 멈추지 않습니다.

### 모델 메뉴

- 모델 폴더의 `ggml-*.bin` 목록에서 고르면 그 모델을 다시 올립니다. 올릴 때 짧은 무음으로 첫 디코드 예열을 합니다.
- 화면 잠금·시스템 잠자기일 때 모델을 내리고, 잠금 해제·깨어남일 때 다시 올립니다. 화면만 꺼질 때는 내리지 않습니다.
- greedy(beam 1), 언어 ko, 스레드 4.
- 가중치는 파일 매핑으로 올립니다. 처음 올리는 모델은 텐서를 32바이트에 맞춰 늘어놓은 정렬 복사본을 `~/Library/Application Support/말글/cache/`에 만들고, 다음부터는 그 복사본을 매핑합니다. 복사본은 모델 하나당 모델과 거의 같은 크기입니다(`ggml-batisay-ko-turbo-q5_0.bin`은 원본 574,041,195 B, 정렬 복사본 573,401,504 B).
- 복사본의 머리글에는 원본 모델의 경로·크기·수정 시각이 있습니다. 하나라도 다르면 복사본을 다시 만듭니다. 원본 모델 파일은 건드리지 않습니다. 복사본을 지우면 다음 올림 때 다시 생깁니다.
- 복사본을 만들 수 없거나 매핑할 수 없으면 모델을 일반 방식으로 올립니다. 이때는 메모리가 약 800MB로 돌아가고 로그에 그 사실이 남습니다.
- 줄어드는 것은 앱에 계상되는 footprint입니다. GPU가 가중치 페이지를 쓰는 동안 그 페이지는 시스템 메모리에 고정되는데, 이것은 패치 전의 사적 메모리도 같았습니다. 그래서 기계가 실제로 쓰는 물리 메모리는 패치 전과 비슷합니다.

### 치환표 메뉴

- 상태 줄(규칙 N개 · 파일 이름), `편집…`, `다시 읽기`, `백업에서 되돌리기`(최근 10개), `치환표 폴더 열기…`.
- 2초마다 파일을 보고 바뀌었으면(수정 시각 + 크기 + inode) 다시 읽습니다. 에디터가 파일을 통째로 바꿔 끼워도(inode 변경) 따라갑니다.
- 다시 읽을 때마다 바뀌기 전 내용을 `backups/`에 남깁니다. 최근 30개만 유지하고, 가장 최근 백업과 내용이 같으면 저장하지 않습니다. 앱 시작 때 하루 한 번 스냅샷을 남깁니다.
- 형식이 갖춰지지 않은 줄(탭 없음, 한쪽이 비어 있음)은 건너뛰고 로그에 줄 번호를 남깁니다. 파일을 못 읽으면 직전 표를 유지합니다.
- 다시 읽은 뒤 규칙이 0개이거나 직전의 절반 미만(직전이 4개 이상일 때)이면 로그·메뉴·HUD에 경고합니다. 자동으로 되돌리지 않습니다.

</details>

<details>
<summary>빌드 상세 (스크립트, whisper.cpp 패치, 서명)</summary>

### 스크립트

- `build-app.sh`는 먼저 `build-whisper.sh`를 돌립니다. `build-whisper.sh`는 서브모듈 `third_party/whisper.cpp`의 HEAD 를 `build/whisper/src`로 내보내고, 거기에 `patches/whisper-mmap.patch`를 적용한 뒤 `build/whisper/cmake/bin`에 라이브러리를 빌드합니다. 서브모듈 작업 트리는 바뀌지 않습니다. 예제·시험·서버는 빌드하지 않습니다.
- 서브모듈 커밋과 패치가 그대로면 `build-whisper.sh`는 다시 빌드하지 않습니다.
- whisper.cpp 단독으로 다시 빌드하려면 `./build-whisper.sh`를 실행하세요. 패치를 고쳤다면 저절로 다시 빌드합니다.
- `swift build` 때 `linking with dylib '@rpath/libwhisper.1.dylib' which was built for newer version` 경고가 나옵니다. 실행 파일(최소 14.0)과 whisper.cpp dylib(최소 = 빌드한 OS 버전)이 달라서입니다.

### whisper.cpp 패치

`patches/whisper-mmap.patch`는 whisper.cpp 868e555에 두 가지를 더합니다.

- `whisper_model_loader`에 `skip` 콜백. 모델 파일에서 텐서 데이터를 건너뛸 때 씁니다.
- `whisper_init_from_file_with_params_mmap(path_model, path_mmap, params)`와 `whisper_get_mmap_info(ctx)`. 가중치를 `path_mmap`의 읽기 전용 매핑에 놓습니다.

whisper.cpp 의 ggml 파일은 텐서를 채움 없이 이어 쓰므로 모델 파일을 바로 매핑하면 텐서가 32바이트 경계에 놓이지 않습니다. Metal 커널은 그 정렬을 요구합니다. 그래서 정렬 복사본을 따로 만듭니다. 이 순서로 시도합니다.

1. 기존 복사본이 원본 모델과 맞으면 그것을 매핑합니다. 앞·가운데·끝 텐서의 처음 64 KiB를 원본과 대조합니다.
2. 맞지 않으면 복사본을 다시 만듭니다. 임시 파일에 쓰고 디스크로 내보낸 뒤 이름을 바꿉니다.
3. 둘 다 실패하면 원본 `whisper_init_from_file_with_params`와 같이 올립니다.

서브모듈을 새 커밋으로 올리면 패치가 안 맞을 수 있습니다. 그때 `build-whisper.sh`는 `patch` 단계에서 멈춥니다.

### 서명

`build-app.sh`는 다음 순서로 서명 신원을 정합니다.

1. `SIGN_IDENTITY` 환경변수에 코드 서명 인증서의 해시(앞자리만 써도 됨)나 이름이 있으면 그 신원으로 고정 서명합니다.
2. 없으면 `security find-identity -v -p codesigning` 목록에서 첫 번째 `Apple Development` 인증서로 고정 서명합니다.
3. 그것도 없으면 ad-hoc으로 서명하고 경고를 출력합니다.

```sh
SIGN_IDENTITY="<인증서 해시 또는 이름>" ./build-app.sh release --install
```

- 고정 서명은 재빌드해도 권한이 유지됩니다. 다른 인증서로 바뀌면 OS가 다른 앱으로 보므로 권한을 다시 켜야 합니다.
- ad-hoc 서명은 재빌드할 때마다 OS가 다른 앱으로 보므로 권한을 다시 켜야 합니다.
- `Apple Development` 인증서가 여러 개면 2번은 목록의 첫 번째를 고릅니다. 다른 것을 쓰려면 `SIGN_IDENTITY`로 지정하세요.
- 서명이 30초 안에 끝나지 않으면(키체인 암호 묻기 등) ad-hoc으로 돌아가고, 그 사실을 출력합니다.

</details>

<details>
<summary>개발자용 (폴더 구조, 명령행 모드, 시험)</summary>

### 폴더 구조

```
.
├── Package.swift
├── build-app.sh              번들 빌드·설치
├── build-whisper.sh          패치를 적용한 whisper.cpp 라이브러리 빌드
├── patches/                  whisper.cpp 패치 (whisper-mmap.patch)
├── Sources/
│   ├── CWhisper/             whisper.cpp 헤더를 Swift 로 가져오는 모듈
│   └── Malgeul/              앱 소스
│       ├── MalgeulApp.swift   진입점과 메뉴
│       ├── AppController.swift 흐름(모델 올림·내림, 받아쓰기, 치환표)
│       ├── AppModel.swift     메뉴·HUD 가 보여 주는 상태
│       ├── AudioCapture.swift 마이크 입력·자동 복구·16kHz 변환
│       ├── AudioDevices.swift CoreAudio 장치 조회
│       ├── Recorder.swift     녹음 버퍼와 버리기 기준
│       ├── WhisperEngine.swift whisper.cpp 호출
│       ├── TextReplacer.swift 치환표 파서
│       ├── ReplaceStore.swift 치환표 백업·되돌리기
│       ├── CaretHUD.swift     캐럿 위치와 HUD
│       ├── HotkeyMonitor.swift 단축키 탭
│       ├── Paster.swift       클립보드 백업·Cmd+V·복원
│       ├── Permissions.swift  권한 조회
│       ├── Support.swift      경로·로그·단축키
│       └── CLI.swift          아래 명령행 모드
├── Resources/                Info.plist, 아이콘, 번들 기본 치환표
├── third_party/whisper.cpp/   서브모듈 (ggml-org/whisper.cpp)
├── wavs/                     받아쓰기 시험용 wav 3개
└── docs/history/             모델 비교 결과
```

### 사용자 데이터 위치

- 모델: `~/Library/Application Support/말글/models/`
- 정렬 복사본: `~/Library/Application Support/말글/cache/` (모델당 하나, 지워도 다음 올림 때 다시 생깁니다)
- 치환표: `~/Library/Application Support/말글/replace/replace.tsv`, 백업은 그 옆 `backups/`
- 로그: `~/Library/Logs/말글/malgeul.log`. 모델을 올릴 때마다 파일 매핑을 썼는지가 남고, 복사본을 만들었으면 그 시간과 크기도 남습니다.
- 설정: UserDefaults (`com.bagjongyeon.malgeul`)

### 명령행 모드

번들 실행 파일(`build/말글.app/Contents/MacOS/Malgeul`)이나 `$(swift build -c release --show-bin-path)/Malgeul`로 실행합니다.

| 플래그 | 하는 일 |
|---|---|
| `--wav-sim <wav>... [--model <path>] [--no-replace]` | Cmd+V 없이 wav를 받아쓰고 지연을 잽니다 |
| `--status` | 권한·장치·모델·치환표 상태를 출력합니다 |
| `--device-check [--apply]` | 장치 목록과 UID → AudioDeviceID 변환을 봅니다. `--apply`는 엔진을 시작하지 않고 입력 노드에 지정해 다시 읽습니다 |
| `--open-latency` | 단축키를 누를 때와 같은 경로로 마이크를 열고 첫 버퍼까지의 시간을 25회 잽니다 |
| `--record-check` | 같은 경로로 약 3초 받아 변환 전 채널별 RMS와 변환 후 RMS를 출력합니다 (저장 안 함) |
| `--recover-sim` | USB 뽑기처럼 버퍼 0 → 재구성 → 재시도를 흉내 냅니다 (장치는 건드리지 않음) |
| `--rate-check` | C300 샘플레이트를 48000→96000→48000으로 바꾸며 재구성을 봅니다 (끝에 원복) |
| `--set-rate <Hz>` | C300 샘플레이트를 직접 바꿉니다 (원복용) |
| `--sleep-sim [--model <path>] [--cycles <N>] [--switch <path>]` | 실제 잠금 없이 잠금·해제와 같은 함수로 모델을 내렸다 올리며 메모리를 잽니다. `--cycles`면 올림·내림을 N번 더 반복하고, 매 회 내림 2초 뒤의 footprint를 적습니다. `--switch`면 끝에 그 모델로 바꿨다가 원래 모델로 돌아옵니다 |
| `--convert-check` | 마이크를 열지 않고 48kHz·44.1kHz 입력이 16kHz mono로 바뀌는지 봅니다 |
| `--replace-selftest` | 치환표 백업·상한·되돌리기를 임시 폴더로 검사합니다 |
| `--caret-check [--app <번들 ID>] [--show-hud]` | 캐럿 위치를 출력합니다 |
| `--clipboard-check` | 클립보드 모든 타입 백업·복원을 확인합니다 (Cmd+V 없음) |
| `--paste-check` | 창을 하나 띄우고 실제 Cmd+V로 붙는지 확인합니다 |

앱을 `--timing`으로 시작하면 단축키 → 첫 버퍼 시간을 로그에 남깁니다.

받아쓰기 시험:

```sh
Malgeul --wav-sim wavs/mixed_ko_en.wav wavs/code_async.wav wavs/code_github_push.wav --model <ggml-batisay-ko-turbo-q5_0.bin 경로>
```

기본 모델은 `ggml-batisay-ko-turbo-q5_0.bin`으로 바뀌었습니다.

`large-v3-turbo-q5_0` 모델에서의 기대 결과:

| wav | 치환 후 텍스트 |
|---|---|
| mixed_ko_en | 오늘 PR 리뷰하고 main 브랜치에 merge. |
| code_async | 이 function async로 바꾸고 test 돌려줘. |
| code_github_push | GitHub에 push하기 전에 lint 확인해. |

</details>

## 라이선스

말글의 소스는 [GPL-3.0-only](LICENSE)입니다.

whisper.cpp는 [MIT](third_party/whisper.cpp/LICENSE)입니다. `patches/whisper-mmap.patch`는 빌드 때만 적용되는 로컬 패치이고, 서브모듈과 그 라이선스 파일은 바꾸지 않습니다.

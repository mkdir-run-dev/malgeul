# 받아쓰기 모델 비교 결과

- 측정일 2026-11-26, Apple M4 Pro(arm64), Python 3.15.2, sherpa-onnx 2.0.3, whisper.cpp 868e555(Metal 로컬 빌드)
- sherpa-onnx 모델은 `scripts/transcribe_wav.py`로 모델별로 한 번씩 실행해 wav 4개를 순서대로 인식했다(스레드 2, `whisper`만 스레드 6). whisper.cpp는 `whisper-cli -l ko`를 wav마다 별도 프로세스로 돌렸다(스레드 4).
- elapsed는 wav 1개 인식 시간이고 RTF는 elapsed를 오디오 길이로 나눈 값이다. 각 모델의 첫 행(`0.wav`)은 첫 추론이라 워밍업 비용이 들어 있다.
- size MB는 실제로 쓰는 모델 파일의 합이다. streaming과 zipformer-ko는 fp32 기준이다.
- whisper-cpp의 elapsed는 모델 로드(약 0.145초)를 포함한 프로세스 시간이고 괄호 안은 whisper-cli가 찍은 내부 시간이다.
- sensevoice(2025-09-09)의 □는 모델이 출력한 중국어 문자를 가린 것이다.

## 표

| model | size MB | load s | wav | 인식문 (원문) | 인식문 (replace 후) | elapsed | RTF |
|---|---|---|---|---|---|---|---|
| streaming (실시간, mic_stream 기본) | 314.2 | 0.55 | 0.wav | 걔는 괜찮은 척 할려구 애 쓰는 거 같았다 | 걔는 괜찮은 척 할려구 애 쓰는 거 같았다 | 0.178초 | 0.050 |
| streaming (실시간, mic_stream 기본) | 314.2 | 0.55 | mixed_ko_en.wav | 리듬하고 메인 프렌치에 뭐지 해 줘 | 리듬하고 main 브랜치에 뭐지 해 줘 | 0.137초 | 0.043 |
| streaming (실시간, mic_stream 기본) | 314.2 | 0.55 | code_async.wav |  |  | 0.128초 | 0.042 |
| streaming (실시간, mic_stream 기본) | 314.2 | 0.55 | code_github_push.wav | 하기 전에 하긴 해 | 하기 전에 하긴 해 | 0.124초 | 0.044 |
| zipformer-ko | 282.6 | 0.36 | 0.wav | 그는 괜찮은 척하려고 애쓰는 것 같았다. | 그는 괜찮은 척하려고 애쓰는 것 같았다. | 0.057초 | 0.016 |
| zipformer-ko | 282.6 | 0.36 | mixed_ko_en.wav | 오늘 피할 리뷰하고 메인 프렌치에 뭐지 해 줘. | 오늘 PR 리뷰하고 main 브랜치에 뭐지 해 줘. | 0.046초 | 0.015 |
| zipformer-ko | 282.6 | 0.36 | code_async.wav | 이함수 어 싱크로 바꾸고 퀘스트에 돌려줘. | 이함수 어 싱크로 바꾸고 퀘스트에 돌려줘. | 0.045초 | 0.015 |
| zipformer-ko | 282.6 | 0.36 | code_github_push.wav | 지 하루에 부시하기 전에 링트 확인해. | 지 하루에 부시하기 전에 lint 확인해. | 0.042초 | 0.015 |
| moonshine (dictate 기본) | 72.1 | 0.15 | 0.wav | 그는 괜찮은 척하려고 애쓰는 것 같았다. | 그는 괜찮은 척하려고 애쓰는 것 같았다. | 0.050초 | 0.014 |
| moonshine (dictate 기본) | 72.1 | 0.15 | mixed_ko_en.wav | 오늘 피할 리뷰하고 메인 프렌치에 머지애야 | 오늘 PR 리뷰하고 main 브랜치에 머지애야 | 0.051초 | 0.016 |
| moonshine (dictate 기본) | 72.1 | 0.15 | code_async.wav | 이 함수 어싱크로 탁구고 테스트 돌려줘 | 이 function async로 탁구고 test 돌려줘 | 0.044초 | 0.014 |
| moonshine (dictate 기본) | 72.1 | 0.15 | code_github_push.wav | 집 컵에 푸시하기 전에 링크 확인해. | 집 컵에 push하기 전에 링크 확인해. | 0.038초 | 0.014 |
| sensevoice-2024 | 239.5 | 0.39 | 0.wav | 그는 괜찮은 척하려고 애쓰는 것 같았다. | 그는 괜찮은 척하려고 애쓰는 것 같았다. | 0.072초 | 0.020 |
| sensevoice-2024 | 239.5 | 0.39 | mixed_ko_en.wav | 오늘 피알 리뷰 하고 메인 프렌치 에 머지 해줘어. | 오늘 PR 리뷰 하고 main 브랜치 에 merge 해줘어. | 0.059초 | 0.019 |
| sensevoice-2024 | 239.5 | 0.39 | code_async.wav | 이 함수 어 싱 크로 바꾸 고 테스트 돌려줘. | 이 function 어 싱 크로 바꾸 고 test 돌려줘. | 0.058초 | 0.019 |
| sensevoice-2024 | 239.5 | 0.39 | code_github_push.wav | 직 허브에 푸쉬 하기 전에 에  링크트 확인해. | GitHub에 push 하기 전에 에  링크트 확인해. | 0.055초 | 0.020 |
| whisper (sherpa turbo int8, 스레드 6) | 1036.6 | 0.82 | 0.wav | 그는 괜찮은 척하려고 애쓰는 것 같았다. | 그는 괜찮은 척하려고 애쓰는 것 같았다. | 0.820초 | 0.232 |
| whisper (sherpa turbo int8, 스레드 6) | 1036.6 | 0.82 | mixed_ko_en.wav | 오늘 PR 리뷰하고 메인 프렌치에 머지 해줘. | 오늘 PR 리뷰하고 main 브랜치에 merge. | 0.881초 | 0.279 |
| whisper (sherpa turbo int8, 스레드 6) | 1036.6 | 0.82 | code_async.wav | 이 함수 어싱크로 바꾸고 테스트 돌려줘. | 이 function async로 바꾸고 test 돌려줘. | 0.806초 | 0.264 |
| whisper (sherpa turbo int8, 스레드 6) | 1036.6 | 0.82 | code_github_push.wav | 직 허브에 푸시하기 전에 링트 확인해. | GitHub에 push하기 전에 lint 확인해. | 0.748초 | 0.264 |
| whisper-cpp (large-v3-turbo q5_0, Metal) | 574.0 | 0.145 (호출마다) | 0.wav | 그는 괜찮은 척하려고 애쓰는 것 같았다. | 그는 괜찮은 척하려고 애쓰는 것 같았다. | 0.856초 (내부 0.802초) | 0.243 |
| whisper-cpp (large-v3-turbo q5_0, Metal) | 574.0 | 0.145 (호출마다) | mixed_ko_en.wav | 오늘 PR 리뷰하고 메인 프렌치에 머지해줘. | 오늘 PR 리뷰하고 main 브랜치에 merge. | 0.857초 (내부 0.804초) | 0.272 |
| whisper-cpp (large-v3-turbo q5_0, Metal) | 574.0 | 0.145 (호출마다) | code_async.wav | 이 함수 어싱크로 바꾸고 테스트 돌려줘. | 이 function async로 바꾸고 test 돌려줘. | 0.858초 (내부 0.798초) | 0.281 |
| whisper-cpp (large-v3-turbo q5_0, Metal) | 574.0 | 0.145 (호출마다) | code_github_push.wav | 직허브에 푸시하기 전에 링트 확인해. | GitHub에 push하기 전에 lint 확인해. | 0.862초 (내부 0.792초) | 0.304 |
| sensevoice (2025-09-09, 실패) | 237.4 | 0.36 | 0.wav | □□□□ A | □□□□ A | 0.070초 | 0.020 |
| sensevoice (2025-09-09, 실패) | 237.4 | 0.36 | mixed_ko_en.wav | ON PI ME IPNT□□E | ON PI ME IPNT□□E | 0.057초 | 0.018 |
| sensevoice (2025-09-09, 실패) | 237.4 | 0.36 | code_async.wav | A□ IK PA TST | A□ IK PA TST | 0.057초 | 0.019 |
| sensevoice (2025-09-09, 실패) | 237.4 | 0.36 | code_github_push.wav | □□PG□TG H | □□PG□TG H | 0.054초 | 0.019 |

## 정답 대비 요약 (replace 적용 후)

| model | 0.wav | mixed_ko_en.wav | code_async.wav | code_github_push.wav | 맞음 |
|---|---|---|---|---|---|
| streaming | 오류 (걔는, 할려구) | 오류 (머지를 뭐지로) | 오류 (빈 결과) | 오류 (대부분 누락) | 0/4 |
| zipformer-ko | 정답 | 오류 (머지를 뭐지로) | 오류 (어 싱크, 퀘스트) | 오류 (지 하루에, 부시) | 1/4 |
| moonshine | 정답 | 부분 (머지애야) | 오류 (바꾸고를 탁구고로) | 오류 (집 컵에, 링크) | 1/4 |
| sensevoice-2024 | 정답 | 부분 (띄어쓰기, 해줘어) | 오류 (어 싱 크) | 오류 (에 링크트) | 1/4 |
| whisper | 정답 | 정답 | 정답 | 정답 | 4/4 |
| whisper-cpp | 정답 | 정답 | 정답 | 정답 | 4/4 |
| sensevoice (2025-09-09) | 오류 | 오류 | 오류 | 오류 | 0/4 |

정답 문장은 아래 wav 표에 있다.

## F2 최종 모델 추천

- 코딩 받아쓰기에는 `whisper-cpp`를 추천한다. 4개 모두 정확하고 F2를 뗀 뒤 약 0.9초 만에 붙여넣는다(측정값 0.846~0.939초). `whisper`(sherpa-onnx)도 같은 정확도지만 CPU를 쓰므로 스레드 6을 줘야 같은 속도가 나온다.
- 속도가 우선이면 지금 기본값인 `moonshine`(약 0.05초)을 쓴다. 다만 영어 용어를 놓치거나 틀리게 적는다.
- 둘 다 정확도와 속도를 함께 주지는 못하므로 코드의 기본값은 `moonshine`으로 두었다. 바꾸려면 `dictate.py --model whisper-cpp`로 실행한다.

## hotwords (streaming zipformer)

- 지원한다(`modified_beam_search` + `hotwords_file`, cjkchar 단위). hotwords의 글자가 모두 tokens.txt에 있다.
- 테스트 wav 4개에서 한 번 대조했다. 효과는 1개뿐이다.
  - mixed_ko_en.wav: `리듬하고 메인 프렌치에 뭐지 해 줘`가 `리듬하고 메인 브랜치에 머지 해줘`로 바뀌었다.
  - 0.wav, code_async.wav, code_github_push.wav는 변화가 없었다.
- 부분 결과(mic_stream 실시간, dictate 미리보기)에만 적용되고 최종 모델에는 영향이 없다. 기본값은 꺼져 있고 `--hotwords hotwords.txt`로 켠다.

## whisper.cpp 워밍업

- 빌드 후 최초 1회(0.wav, 스레드 4): wall 5.049초. Metal 셰이더 준비가 포함됐고 내부 시간은 기록하지 못했다.
- 그다음 프로세스의 첫 실행(0.wav, 스레드 4): wall 0.866초, 내부 0.814초(모델 로드 0.145초, 인코더 0.601초).
- 이후가 표의 값이다(스레드 4, 0.856~0.862초). 스레드 2는 0.846~0.939초, RTF(wall) 0.242~0.299로 거의 같다.
- sherpa-onnx whisper는 스레드 2일 때 wav당 1.007~1.146초, 합계 RTF 0.346이다.

## 치환 사전

- `replace.tsv`에 탭 구분 62줄. 브리프의 41개 용어에 문맥 예외(`PR 리뷰`, `코드 리뷰`)와 관찰된 발음 변형(`어싱크`, `직허브`, `직 허브`, `링트`, `푸쉬`)을 더했다.
- 단어 경계에서만 바뀌고 긴 구가 먼저 적용된다. 조사·어미는 그대로 남는다(`푸시하기`를 `push하기`로).
- 효과 예: whisper-cpp의 `직허브에 푸시하기 전에 링트 확인해.`가 `GitHub에 push하기 전에 lint 확인해.`가 된다.
- 못 고친 것: 모델이 다른 한국어로 잘못 들은 경우(`바꾸고`를 `탁구고`로, `GitHub`을 `집 컵에`로)는 사전으로 못 살린다.

## wav

| wav | 경로 | 길이 | 원문 |
|---|---|---|---|
| `0.wav` | `models/sherpa-onnx-streaming-zipformer-korean-2024-06-16/test_wavs/0.wav` | 3.53초 | 그는 괜찬은 척하려고 애쓰는 것 같았다. (`trans.txt`) |
| `mixed_ko_en.wav` | `wavs/mixed_ko_en.wav` | 3.16초 | 오늘 PR 리뷰하고 main 브랜치에 merge 해줘 (`say -v Yuna`) |
| `code_async.wav` | `wavs/code_async.wav` | 3.05초 | 이 함수 async로 바꾸고 테스트 돌려줘 (`say -v Yuna`) |
| `code_github_push.wav` | `wavs/code_github_push.wav` | 2.83초 | GitHub에 push하기 전에 lint 확인해 (`say -v Yuna`) |

Yuna 샘플 3개는 TTS 음성이라 실제 마이크 음성과 결과가 다를 수 있다. 세 모델이 `GitHub`을 `직 허브` 비슷한 소리로 적었으니 Yuna의 발음이 영향을 준 것으로 보인다.

## 재현 명령

```bash
cd <프로토타입 폴더>
K=models/sherpa-onnx-streaming-zipformer-korean-2024-06-16
W="$K/test_wavs/0.wav wavs/mixed_ko_en.wav wavs/code_async.wav wavs/code_github_push.wav"
for m in streaming zipformer-ko moonshine sensevoice-2024 sensevoice; do
  .venv/bin/python -I scripts/transcribe_wav.py --model $m ${=W}
done
.venv/bin/python -I scripts/transcribe_wav.py --model whisper --threads 6 ${=W}
.venv/bin/python -I scripts/dictate.py --model whisper-cpp --no-preview --wav-sim wavs/code_github_push.wav
```

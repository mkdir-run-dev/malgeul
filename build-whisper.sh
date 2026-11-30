#!/bin/bash
# whisper.cpp 를 말글 패치(patches/whisper-mmap.patch)와 함께 빌드한다. 서브모듈 작업 트리는 건드리지 않는다.
# 서브모듈 HEAD 를 build/whisper/src 로 내보낸 뒤 거기에 패치를 적용하고, build/whisper/cmake 에 빌드한다.
# 서브모듈 커밋과 패치가 그대로이면 다시 빌드하지 않는다.
# 사용법: ./build-whisper.sh
set -euo pipefail

cd "$(dirname "$0")"
REPO="$(pwd)"
SUBMODULE="$REPO/third_party/whisper.cpp"
PATCH="$REPO/patches/whisper-mmap.patch"
OUT="$REPO/build/whisper"
SRC="$OUT/src"
BUILD="$OUT/cmake"

if [[ ! -f "$SUBMODULE/CMakeLists.txt" ]]; then
  echo "whisper.cpp 서브모듈이 없다. 먼저 초기화하세요: git submodule update --init" >&2
  exit 1
fi

COMMIT="$(git -C "$SUBMODULE" rev-parse HEAD)"
STAMP="$COMMIT $(shasum -a 256 "$PATCH" | cut -d' ' -f1)"
if [[ -f "$OUT/.stamp" && "$(<"$OUT/.stamp")" == "$STAMP" && -f "$BUILD/bin/libwhisper.1.dylib" ]]; then
  echo "whisper.cpp 패치 빌드 최신: $BUILD/bin"
  exit 0
fi

rm -rf "$SRC" "$BUILD"
mkdir -p "$SRC"
git -C "$SUBMODULE" archive HEAD | tar -x -C "$SRC"
patch -p1 -s -d "$SRC" -i "$PATCH"

# 앱은 라이브러리만 쓰므로 예제·시험·서버는 빌드하지 않는다.
cmake -S "$SRC" -B "$BUILD" -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DBUILD_SHARED_LIBS=ON -DCMAKE_BUILD_TYPE=Release \
  -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF
cmake --build "$BUILD" -j --config Release

mkdir -p "$OUT"
echo "$STAMP" > "$OUT/.stamp"
echo "whisper.cpp 패치 빌드 완료: $BUILD/bin"

#!/bin/bash
# 말글.app 를 빌드해 번들로 묶는다.
# 사용법: ./build-app.sh [debug|release] [--install]
#   --install 이면 /Applications/말글.app 에도 둔다.
# 서명: SIGN_IDENTITY 환경변수에 코드 서명 인증서의 해시(앞자리만 써도 된다)나 이름을 넣으면 그 신원으로 고정 서명한다.
#   없으면 키체인의 코드 서명 인증서 목록(security find-identity -v -p codesigning)에서 첫 번째 'Apple Development' 를 쓴다.
#   둘 다 없을 때만 adhoc(-) 으로 서명하며, 이때는 재빌드할 때마다 권한(손쉬운 사용·마이크)을 다시 켜야 한다.
set -euo pipefail

cd "$(dirname "$0")"
CONFIG="${1:-release}"
MODE="${2:-}"
# 패키지 폴더가 곧 저장소 루트다.
REPO="$(pwd)"
# whisper.cpp dylib 들. build-whisper.sh 가 패치를 적용해 빌드한 것이다.
WHISPER_BIN="$REPO/build/whisper/cmake/bin"
NAME="Malgeul"
DISPLAY="말글"
APP="build/$DISPLAY.app"
DEST="/Applications/$DISPLAY.app"
LIBS=(whisper ggml ggml-base ggml-cpu ggml-blas ggml-metal)

if [[ "$MODE" == "--install" ]] && pgrep -x "$NAME" >/dev/null; then
  echo "설치된 말글이 실행 중이다. 메뉴에서 종료한 뒤 다시 빌드하세요: $DEST" >&2
  exit 1
fi

"$REPO/build-whisper.sh"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
swift build -c "$CONFIG"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN_DIR/$NAME" "$APP/Contents/MacOS/$NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/icon-src/menubar-A2-dot.svg "$APP/Contents/Resources/menubar-A2-dot.svg"
# 저장소용 기본 치환표. App Support 와 레거시에 다 없을 때 앱이 이것을 복사해 쓴다.
cp Resources/replace.default.tsv "$APP/Contents/Resources/replace.default.tsv"

# whisper.cpp dylib 들. install name 이 @rpath/libX.1.dylib 이므로 그 이름으로 넣는다.
# 원본에는 절대 경로 rpath(build/bin)가 박혀 있어 번들 사본보다 원본을 먼저 찾게 되므로
# 사본의 rpath 만 번들 안(@loader_path)으로 바꾼다. 원본 build/bin 은 건드리지 않는다.
for lib in "${LIBS[@]}"; do
  for src in "$WHISPER_BIN"/lib"$lib".[0-9]*.[0-9]*.[0-9]*.dylib; do
    dest="$APP/Contents/Frameworks/lib$lib.1.dylib"
    cp "$src" "$dest"
    loads="$(otool -l "$dest")"
    if grep -F "path $WHISPER_BIN " <<<"$loads" >/dev/null; then
      install_name_tool -delete_rpath "$WHISPER_BIN" "$dest"
    fi
    if ! grep -F "path @loader_path " <<<"$loads" >/dev/null; then
      install_name_tool -add_rpath "@loader_path" "$dest"
    fi
  done
done

# 번들이 build/bin 없이 필요한 dylib 을 Frameworks 에서 모두 찾는지 확인한다.
missing=0
for bin in "$APP/Contents/MacOS/$NAME" "$APP"/Contents/Frameworks/*.dylib; do
  while IFS= read -r line; do
    [[ "$line" == *@rpath/* ]] || continue
    name="${line#"${line%%[![:space:]]*}"}"
    name="${name%%[[:space:]]*}"
    if [[ ! -e "$APP/Contents/Frameworks/${name#@rpath/}" ]]; then
      echo "번들에 없는 dylib: $name ($bin)" >&2
      missing=1
    fi
  done < <(otool -L "$bin")
done
if [[ "$missing" != 0 ]]; then
  exit 1
fi

# 키체인의 코드 서명 인증서 목록에서 첫 번째 'Apple Development' 의 해시. 없으면 아무것도 출력하지 않는다.
development_identity() {
  { /usr/bin/security find-identity -v -p codesigning 2>/dev/null || true; } | /usr/bin/awk '
    index($0, "\"Apple Development: ") {
      for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-Fa-f]+$/ && length($i) == 40) { print $i; exit }
    }'
}

# 고정 서명. SIGN_IDENTITY 가 없으면 키체인의 첫 Apple Development 를 쓰고, 그것도 없을 때만 adhoc 이다.
# 키체인이 암호를 묻는 등 30초 안에 끝나지 않으면 멈춰 있지 않고 adhoc 으로 돌아간다.
IDENTITY="${SIGN_IDENTITY:-$(development_identity)}"
SIGNED="adhoc"
if [[ -z "$IDENTITY" ]]; then
  echo "코드 서명 인증서가 없어 adhoc 으로 서명했다(SIGN_IDENTITY 를 넣거나 키체인에 Apple Development 인증서를 두면 고정 서명된다). 재빌드할 때마다 권한을 다시 켜야 한다" >&2
  codesign --force --deep --sign - "$APP" >/dev/null 2>&1
elif perl -e 'alarm shift; exec @ARGV' 30 codesign --force --deep --sign "$IDENTITY" "$APP" >/dev/null 2>&1; then
  SIGNED="고정 서명($IDENTITY)"
else
  echo "인증서로 서명에 실패했거나 30초 안에 끝나지 않아 adhoc 으로 서명했다" >&2
  codesign --force --deep --sign - "$APP" >/dev/null 2>&1
fi
codesign --verify --deep --strict "$APP"
echo "빌드 완료: $(cd "$APP" && pwd) · 서명: $SIGNED"

if [[ "$MODE" == "--install" ]]; then
  # 프로젝트 밖에서 지우지 않는다. 이미 있는 번들은 프로젝트의 build/removed 로 옮긴 뒤 새로 놓는다.
  if [[ -d "$DEST" ]]; then
    mkdir -p build/removed
    mv "$DEST" "build/removed/$DISPLAY-$(date +%Y%m%d-%H%M%S).app"
  fi
  ditto "$APP" "$DEST"
  echo "설치 완료: $DEST"
fi

#!/usr/bin/env bash
# Install the launcher on the TV and make it the default Home.
# Run from the TV's work directory (tvs/<model>/).
#
# Default path: download the prebuilt APK from the latest GitHub Release.
# Source path: copy the launcher into the work directory and build it, used when
#   --from-source is passed, when launcher/.../config.xml was edited for this TV,
#   or when the release APK cannot be downloaded.
#
#   build-install.sh                 # install + set Home
#   build-install.sh --no-home       # install only
#   build-install.sh --prepare       # copy launcher source into the work directory
#   build-install.sh --from-source   # build from source, then install + set Home
#   build-install.sh --from-source --no-home
set -euo pipefail
export MSYS_NO_PATHCONV=1  # Git Bash on Windows: keep /data/local/tmp as is

SKILL="$(cd "$(dirname "$0")/.." && pwd)"
LAUNCHER="${LAUNCHER_DIR:-$PWD/launcher}"
APK_NAME="cleantv-launcher.apk"
APK_URL="${LAUNCHER_APK_URL:-https://github.com/JohnWayneeee/cleantv/releases/latest/download/${APK_NAME}}"
SHA_URL="${APK_URL}.sha256"
SKILL_CONFIG="$SKILL/launcher/app/src/main/res/values/config.xml"
LOCAL_CONFIG="$LAUNCHER/app/src/main/res/values/config.xml"
PREBUILT_APK="$PWD/${APK_NAME}"

FROM_SOURCE=0
SET_HOME=1
PREPARE_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --from-source) FROM_SOURCE=1 ;;
    --no-home) SET_HOME=0 ;;
    --prepare) PREPARE_ONLY=1 ;;
    *) echo "unknown argument: $arg"; exit 1 ;;
  esac
done

# Custom config.xml in the work directory means this TV needs a rebuild.
if [ "$FROM_SOURCE" -eq 0 ] && [ -f "$LOCAL_CONFIG" ] && ! cmp -s "$SKILL_CONFIG" "$LOCAL_CONFIG"; then
  echo "local config.xml differs from the skill default; building from source"
  FROM_SOURCE=1
fi

copy_source() {
  if [ ! -d "$LAUNCHER" ]; then
    mkdir -p "$LAUNCHER"
    (cd "$SKILL/launcher" && tar cf - --exclude=build --exclude=.gradle --exclude=local.properties .) | (cd "$LAUNCHER" && tar xf -)
    echo "copied launcher source to $LAUNCHER - edit app/src/main/res/values/config.xml there"
  fi
}

if [ "$PREPARE_ONLY" -eq 1 ]; then
  copy_source
  exit 0
fi

find_python() {
  if command -v python3 >/dev/null 2>&1; then
    echo python3
  elif command -v python >/dev/null 2>&1; then
    echo python
  else
    return 1
  fi
}

download_prebuilt() {
  local py
  py="$(find_python)" || return 1
  echo "== download $APK_URL"
  "$py" - "$APK_URL" "$SHA_URL" "$PREBUILT_APK" <<'PY'
import hashlib, os, sys, urllib.error, urllib.request

apk_url, sha_url, dest = sys.argv[1], sys.argv[2], sys.argv[3]
tmp = dest + ".part"

def fetch(url):
    req = urllib.request.Request(url, headers={"User-Agent": "CleanTV-skill"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()

try:
    data = fetch(apk_url)
except (urllib.error.URLError, TimeoutError, OSError) as e:
    sys.stderr.write(f"download failed: {e}\n")
    sys.exit(1)

if len(data) < 4 or data[:2] != b"PK":
    sys.stderr.write("downloaded file is not an APK\n")
    sys.exit(1)

try:
    sha_text = fetch(sha_url).decode("utf-8", "replace").strip().split()[0]
except (urllib.error.URLError, TimeoutError, OSError, IndexError):
    sha_text = ""

digest = hashlib.sha256(data).hexdigest()
if sha_text and sha_text.lower() != digest:
    sys.stderr.write(f"sha256 mismatch: got {digest}, expected {sha_text}\n")
    sys.exit(1)

with open(tmp, "wb") as f:
    f.write(data)
os.replace(tmp, dest)
print(f"saved {dest} ({len(data)} bytes, sha256 {digest})")
PY
}

build_from_source() {
  copy_source

  SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
  for c in "${LOCALAPPDATA:-}/Android/Sdk" "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
    [ -z "$SDK" ] && [ -d "$c" ] && SDK="$c"
  done
  [ -n "$SDK" ] || { echo "Android SDK not found: set ANDROID_HOME"; exit 1; }
  command -v cygpath >/dev/null && SDK="$(cygpath -m "$SDK")"
  echo "sdk.dir=$SDK" > "$LAUNCHER/local.properties"

  # JDK 17+: a JRE has no javac; fall back to the JDK bundled with Android Studio.
  if ! ls "${JAVA_HOME:-/nonexistent}"/bin/javac* >/dev/null 2>&1; then
    for c in "/c/Program Files/Android/Android Studio/jbr" "/Applications/Android Studio.app/Contents/jbr/Contents/Home" "/opt/android-studio/jbr"; do
      [ -d "$c" ] && export JAVA_HOME="$c" && break
    done
  fi

  echo "== build"
  chmod +x "$LAUNCHER/gradlew" 2>/dev/null || true
  (cd "$LAUNCHER" && ./gradlew assembleDebug -q --console=plain)
  APK="$LAUNCHER/app/build/outputs/apk/debug/app-debug.apk"
}

# TV address
if [ -n "${TV_HOST:-}" ]; then TV="$TV_HOST:${TV_PORT:-5555}"; else TV="$(head -1 .tv)"; fi

# adb
ADB_BIN="${ADB:-}"
[ -z "$ADB_BIN" ] && ADB_BIN="$(command -v adb || true)"
for c in "${LOCALAPPDATA:-}/Android/Sdk/platform-tools/adb.exe" "$HOME/Library/Android/sdk/platform-tools/adb" "$HOME/Android/Sdk/platform-tools/adb"; do
  [ -z "$ADB_BIN" ] && [ -f "$c" ] && ADB_BIN="$c"
done
[ -n "$ADB_BIN" ] || { echo "adb not found"; exit 1; }
ADB="$ADB_BIN -s $TV"

APK=""
if [ "$FROM_SOURCE" -eq 0 ]; then
  if download_prebuilt; then
    APK="$PREBUILT_APK"
  else
    echo "prebuilt APK unavailable; falling back to a local build"
    FROM_SOURCE=1
  fi
fi
if [ "$FROM_SOURCE" -eq 1 ]; then
  build_from_source
fi
command -v cygpath >/dev/null && APK="$(cygpath -m "$APK")"

echo "== install on $TV"
"$ADB_BIN" connect "$TV" >/dev/null
$ADB push "$APK" /data/local/tmp/launcher.apk >/dev/null
# pm install over the shell: adb install can hang on Android 14 waiting for an on-screen confirmation.
if ! $ADB shell pm install -r /data/local/tmp/launcher.apk; then
  echo "install -r failed; uninstalling the previous launcher and retrying"
  $ADB shell pm uninstall com.cleantv.launcher || true
  $ADB shell pm install -r /data/local/tmp/launcher.apk
fi
$ADB shell rm /data/local/tmp/launcher.apk

if [ "$SET_HOME" -eq 1 ]; then
  echo "== set Home"
  $ADB shell cmd package set-home-activity com.cleantv.launcher/.MainActivity
  $ADB shell input keyevent KEYCODE_HOME
  sleep 2
  # set-home-activity can print Success and change nothing; this line is the real answer.
  $ADB shell "dumpsys activity activities | grep -m1 mFocusedApp"
fi

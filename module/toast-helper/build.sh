#!/usr/bin/env bash
# Build the toast helper APK without Gradle: aapt2 + javac + d8 + apksigner.
# Usage: build.sh <android-sdk> <keystore> <keystore-password> <output.apk>
# The keystore stays outside the repository; the same key must sign every update or
# Android refuses to upgrade the installed helper.
set -euo pipefail
SDK=$1; KS=$2; KSPASS=$3; OUT=$4
BT=$(ls -d "$SDK"/build-tools/* | sort -V | tail -1)
JAR=$SDK/platforms/android-34/android.jar
HERE=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT

ext=""; case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) ext=".exe" ;; esac
bat=""; [ -n "$ext" ] && bat=".bat"

"$BT/aapt2$ext" link -o "$W/base.apk" -I "$JAR" --manifest "$HERE/AndroidManifest.xml"
mkdir -p "$W/classes"
javac --release 8 -classpath "$JAR" -d "$W/classes" $(find "$HERE/src" -name '*.java') 2>&1 | grep -v 'bootstrap classpath\|source value 8\|target value 8\|To suppress\|^[0-9] warning' || true
"$BT/d8$bat" --release --min-api 30 --lib "$JAR" --output "$W" $(find "$W/classes" -name '*.class')
# jar (from the JDK) instead of zip: Git Bash on Windows has no zip.
(cd "$W" && cp base.apk unsigned.apk && jar uf unsigned.apk classes.dex)
"$BT/zipalign$ext" -f 4 "$W/unsigned.apk" "$W/aligned.apk"
"$BT/apksigner$bat" sign --ks "$KS" --ks-pass "pass:$KSPASS" --out "$OUT" "$W/aligned.apk"
"$BT/apksigner$bat" verify "$OUT"
echo "built $OUT"

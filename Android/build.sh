#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
tools="$sdk/build-tools/34.0.0"
jar="$sdk/platforms/android-34/android.jar"
build="$PWD/local-build"
rm -rf "$build/classes" "$build/dex"
mkdir -p "$build/classes" "$build/dex"
javac -source 8 -target 8 -encoding UTF-8 -cp "$jar" -d "$build/classes" $(find app/src/main/java -name '*.java')
"$tools/d8" --min-api 26 --lib "$jar" --output "$build/dex" $(find "$build/classes" -name '*.class')
sed 's|<manifest xmlns:android=|<manifest package="local.einksend.preview" xmlns:android=|' app/src/main/AndroidManifest.xml > "$build/AndroidManifest.xml"
"$tools/aapt" package -f -M "$build/AndroidManifest.xml" -S app/src/main/res -I "$jar" --min-sdk-version 26 --target-sdk-version 34 --version-code 310 --version-name 1.0 --rename-manifest-package local.einksend.preview -F "$build/unsigned.apk"
(cd "$build/dex"; "$tools/aapt" add "$build/unsigned.apk" classes.dex)
"$tools/zipalign" -f 4 "$build/unsigned.apk" "$build/aligned.apk"
# Private, machine-local debug identity. Never ship this key.
key="$build/debug.keystore"
if [[ ! -f "$key" ]]; then
  (umask 077; keytool -genkeypair -keystore "$key" -storepass android -keypass android -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 3650 -dname "CN=Android Debug")
fi
"$tools/apksigner" sign --ks "$key" --ks-pass pass:android --key-pass pass:android --ks-key-alias androiddebugkey --out "$build/EinkSend-debug.apk" "$build/aligned.apk"
"$tools/apksigner" verify --verbose "$build/EinkSend-debug.apk"

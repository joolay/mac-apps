#!/bin/bash
# Builds companion.apk, the small app that runs on the console (Android 4.4). Needs the Android SDK and Java.
set -e
cd "$(dirname "$0")"
SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
BT="$(ls -d "$SDK"/build-tools/* | sort -V | tail -1)"
JAR="$(ls -d "$SDK"/platforms/android-*/android.jar | sort -V | tail -1)"
VERSION="$(tr -d '[:space:]' < ../VERSION)"
CODE="$(echo "$VERSION" | awk -F. '{print $1*10000+$2*100+$3}')"
rm -rf out companion.apk; mkdir -p out/classes
javac -source 8 -target 8 -bootclasspath "$JAR" -d out/classes src/za/co/joolay/companion/*.java
"$BT/d8" --min-api 19 --lib "$JAR" --output out $(find out/classes -name '*.class')
"$BT/aapt2" link -I "$JAR" --manifest AndroidManifest.xml --min-sdk-version 19 --target-sdk-version 19 \
  --version-code "$CODE" --version-name "$VERSION" -o out/unsigned.apk
(cd out && zip -q unsigned.apk classes.dex)
"$BT/zipalign" -f 4 out/unsigned.apk out/aligned.apk
# The console's firmware trusts the public Android (AOSP) platform test key, the same one its menu app is
# signed with. It is needed to be allowed to write to the SD card. It is fetched here, not kept in this repo.
AOSP=https://android.googlesource.com/platform/build/+/refs/heads/main/target/product/security
curl -fsSL "$AOSP/platform.pk8?format=TEXT" | base64 --decode > out/platform.pk8
curl -fsSL "$AOSP/platform.x509.pem?format=TEXT" | base64 --decode > out/platform.x509.pem
"$BT/apksigner" sign --key out/platform.pk8 --cert out/platform.x509.pem --min-sdk-version 19 --out companion.apk out/aligned.apk
# The key must be the one the console trusts.
"$BT/apksigner" verify --min-sdk-version 19 --print-certs companion.apk | grep -qi "SHA-1 digest: 27196e386b875e76adf700e7ea84e4c6eee33dfa"
echo "Built: companion.apk $VERSION"

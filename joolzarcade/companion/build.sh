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
# A throwaway signing key: the Mac removes the old companion before installing a new one.
keytool -genkeypair -keystore out/key.jks -storepass joolzarcade -keypass joolzarcade -alias k -keyalg RSA -keysize 2048 -validity 10000 -dname CN=JoolzArcade >/dev/null 2>&1
"$BT/apksigner" sign --ks out/key.jks --ks-pass pass:joolzarcade --min-sdk-version 19 --out companion.apk out/aligned.apk
echo "Built: companion.apk $VERSION"

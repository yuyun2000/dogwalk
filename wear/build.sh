#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
sdk=${ANDROID_HOME:-"$PWD/.local"}
export JAVA_HOME=${JAVA_HOME:-"$PWD/.local/jdk/amazon-corretto-17.jdk/Contents/Home"}
export PATH="$JAVA_HOME/bin:$PATH"
bt="$sdk/build-tools/35.0.0"
jar="$sdk/platforms/android-35/android.jar"
if [[ "$sdk" == "$PWD/.local" ]]; then
  bt="$sdk/build/android-15"
  jar="$sdk/platform/android-35/android.jar"
fi
[[ -f "$jar" && -x "$bt/aapt2" ]] || { echo 'Need SDK 35 and build-tools 35.0.0'; exit 1; }
mkdir -p build .local
out=$(mktemp -d "$PWD/build/compile.XXXXXX")
mkdir -p "$out/classes"
"$bt/aapt2" compile --dir res -o "$out/res.zip"
"$bt/aapt2" link -I "$jar" --manifest AndroidManifest.xml --java "$out" -o "$out/base.apk" "$out/res.zip"
javac -encoding UTF-8 --release 11 -classpath "$jar" -d "$out/classes" src/*.java "$out"/com/yunxuanwu/dogwalk/collar/R.java
"$bt/d8" --lib "$jar" --min-api 30 --output "$out" "$out"/classes/com/yunxuanwu/dogwalk/collar/*.class
(cd "$out" && zip -q base.apk classes.dex)
"$bt/zipalign" -f 4 "$out/base.apk" "$out/aligned.apk"
key=.local/debug.jks
if [[ ! -f "$key" ]]; then
  (umask 077; keytool -genkeypair -keystore "$key" -storepass android -keypass android -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 -dname 'CN=DogWalk Local Debug')
fi
"$bt/apksigner" sign --ks "$key" --ks-pass pass:android --out "$out/signed.apk" "$out/aligned.apk"
"$bt/apksigner" verify --verbose "$out/signed.apk"
cp "$out/signed.apk" build/DogWalk-Watch4-debug.apk
shasum -a 256 build/DogWalk-Watch4-debug.apk

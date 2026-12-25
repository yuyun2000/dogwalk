#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
export JAVA_HOME=${JAVA_HOME:-"$PWD/.local/jdk/amazon-corretto-17.jdk/Contents/Home"}
export PATH="$JAVA_HOME/bin:$PATH"
mkdir -p build
out=$(mktemp -d "$PWD/build/test.XXXXXX")
javac --release 11 -encoding UTF-8 -d "$out" src/{Wire,Walk,Gait}.java tests/{Fixture,Replay,GaitSimulation}.java
java -ea -cp "$out" com.yunxuanwu.dogwalk.collar.Fixture "$out"
java -ea -cp "$out" com.yunxuanwu.dogwalk.collar.Replay "$out/00000069/walk.dwck" "$out/00000069/imu.bin" "$out"
opts=(--package-path ../Packages/DogWalkCore --scratch-path "$PWD/.local/swift")
swift build "${opts[@]}"
bin=$(swift build "${opts[@]}" --show-bin-path)
if [[ -e "$bin/libDogWalkCore.a" ]]; then
    link=(-I "$bin" "$bin/libDogWalkCore.a")
else
    link=(-I "$bin/Modules" "$bin"/DogWalkCore.build/*.swift.o)
fi
swiftc tests/Decode.swift "${link[@]}" -o "$out/decode"
"$out/decode" "$out" "$@"
java -ea -cp "$out" com.yunxuanwu.dogwalk.collar.Fixture "$out" verify

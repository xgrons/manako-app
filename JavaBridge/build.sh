#!/bin/zsh
# Rebuild everything that goes in Vendor/JVMRuntime/java (overrides + bridge + patched Android stubs).
# usage: JavaBridge/build.sh <Suwayomi-Server.jar (for ASM)>
set -e
cd "$(dirname "$0")/.."
J=${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}/bin
RT=Vendor/JVMRuntime/java/suwayomi-ext-runtime.jar
SW=${1:?path to Suwayomi-Server jar}
rm -rf JavaBridge/out && mkdir -p JavaBridge/out
$J/javac --release 21 -nowarn -cp $RT -d JavaBridge/out $(find JavaBridge/src -name '*.java')
rm -f 'JavaBridge/out/okhttp3/CompressionInterceptor$DecompressionAlgorithm.class'   # keep the jar's copy
$J/java -cp $SW JavaBridge/tools/AndroidPatcher.java $RT JavaBridge/out
# Sync into the app bundle source (keep the runtime jar)
find Vendor/JVMRuntime/java -mindepth 1 ! -name 'suwayomi-ext-runtime.jar' -delete
(cd JavaBridge/out && find . -name '*.class' | cpio -pdm ../../Vendor/JVMRuntime/java 2>/dev/null)
find Vendor/JVMRuntime/java -name '*.class' | sort

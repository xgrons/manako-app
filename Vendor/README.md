# Vendor: embedded Mihon extension runtime

Everything Manako needs to run Mihon/Tachiyomi extensions on device. It is linked only into **device** builds; the Simulator build leaves it out.

| Path | What | Where it comes from |
|---|---|---|
| `jvm-static-libs/` | `libjvm.a` (OpenJDK 28 Zero, iOS arm64) + `libjava`, `libnio`, `libnet`, `libzip`, `libjimage`, `libverify`, `libextnet`, `libmanagement(_ext)`, `libffi` | `spikes/openjdk-mobile` → `make CONF=ios-aarch64-zero-release static-libs-image` (with the `os_bsd_zero.cpp` diagnostics patch); libffi from Gluon's mobile-support zip |
| `jni-include/` | `jni.h` + `ios/jni_md.h` | same build, `jdk/include` |
| `JVMRuntime/lib/` | exploded JDK image → copied to **`Manako.app/lib`** (static iOS HotSpot ignores `-Djava.home` and uses `<binary dir>/lib`) | 12 modules: java.base, java.logging, java.management, java.naming, java.security.sasl, java.sql, java.transaction.xa, java.xml, jdk.localedata, jdk.management, jdk.net, jdk.unsupported. Plus `lib/conf` (`java.security` is needed for TLS) and `lib/lib` (tzdb, cacerts) |
| `JVMRuntime/java/suwayomi-ext-runtime.jar` | 22 MB subset of Suwayomi-Server v2.4.2373: AndroidCompat, Koin+Injekt, OkHttp, jsoup, Kotlin/coroutines/serialization, rx, typesafe config, logback, Tachiyomi source API | `build_runtime_jar.py` |
| `JVMRuntime/java/ManakoBridge.class` | JSON bridge called over JNI | `../JavaBridge/src/ManakoBridge.java` |
| `JVMRuntime/java/okhttp3/CompressionInterceptor.class` | **Override**: same API, never advertises zstd | `../JavaBridge/src/okhttp3/` |
| `JVMRuntime/java/com/squareup/zstd/okio/OkioZstd.class` | **Override**: pass-through instead of native zstd (extension-private caches such as keiyoushi's `filters.json.zst`) | `../JavaBridge/src/com/squareup/zstd/okio/` |

| `JVMRuntime/java/app/cash/quickjs/QuickJs.class` | **Override**: `QuickJs`/`JavaScriptEngine` run on **JavaScriptCore** via JNI natives in `Sources/JVM/ManakoJSC.c` (registered at JVM boot). Suwayomi's version needs GraalJS | `../JavaBridge/src/app/cash/quickjs/` |
| `JVMRuntime/java/manako/AndroidShims.class` + patched `android/…` classes | Real implementations for AndroidCompat stubs (`Resources.getSystem`/`getDisplayMetrics`/`getConfiguration`, `DisplayMetrics()`, `Configuration()`, `ActivityManager` memory info, `Context.getSystemService(ActivityManager)`), plus `android.os.Build` fields filled in at init | `../JavaBridge/src/manako/`, ASM patcher `../JavaBridge/tools/AndroidPatcher.java` |

`java/` is first on the classpath, so the classes in it shadow the runtime jar. Rebuild everything in `java/` (except the runtime jar) with:
```bash
JavaBridge/build.sh ../spikes/deps/suwayomi/Suwayomi-Server-v2.4.2373.jar   # jar is only used for ASM
```
To add a new Android stub fix: add the method to `AndroidPatcher.DELEGATES` (or `CTORS`) and a static `AndroidShims.<Class>_<method>(receiver, args…)`, then re-run `build.sh`. (Seen: MangaTek's browser fingerprint.)
**Why the overrides:** Square's zstd decoder loads a native JNI library, which throws `IllegalStateException: Unsupported OS: darwin` on iOS. Extensions add their own `CompressionInterceptor(Zstd, Brotli, Gzip)`, so the fix has to sit at class level. (Bug seen with 3asq; see `spikes/M0-results.md`.)

**extensions-lib 1.6 `memo`:** `SManga`/`SChapter` carry a `JsonObject memo` that extensions rely on (3asq: `{"mangaPath": …}`; without it they throw "Refresh the chapter list."). The bridge returns it as a JSON string, the app stores it on `Manga.memo`/`Chapter.memo`, and the router passes it back on `update`/`pages`.

**Hard requirements** (each one was a blocker during the spikes; see `spikes/M0-results.md`):
- `ENABLE_DEBUG_DYLIB = NO`. HotSpot looks up JNI symbols with `dlopen(NULL, RTLD_FIRST)`.
- UIScene lifecycle (iOS 27 terminates apps without it). SwiftUI apps already have it.
- `-Djava.io.tmpdir` / `-Duser.home` inside the sandbox (set in `Sources/JVM/ManakoJVM.m`).
- W^X stubs in `Sources/JVM/zero_ios_stubs.c`.
- `com.apple.developer.kernel.increased-memory-limit` (signable on a free team).

Rebuild the runtime jar after a Suwayomi update:
```bash
python3 build_runtime_jar.py ../../spikes/deps/suwayomi/Suwayomi-Server-vX.jar JVMRuntime/java/suwayomi-ext-runtime.jar
```

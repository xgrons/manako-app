# Third-party notices

Manako's own code is licensed under the GNU General Public License v3.0 (see [`LICENSE`](LICENSE)).
It ships or builds on the following, each under its own licence.

## Embedded Java runtime (`Vendor/`)

| Component | Licence |
|---|---|
| OpenJDK (HotSpot Zero static libraries, `jni.h`, the exploded JDK modules in `Vendor/JVMRuntime/lib`) | GNU GPL v2 with the Classpath Exception — <https://openjdk.org/legal/gplv2+ce.html> |
| libffi (from Gluon's mobile support build) | MIT |
| Suwayomi-Server v2.4.2373 subset in `suwayomi-ext-runtime.jar` (AndroidCompat and server code) | Mozilla Public License 2.0 — <https://github.com/Suwayomi/Suwayomi-Server> |
| Libraries inside that jar: Kotlin, kotlinx.coroutines and serialization, OkHttp, Okio, Koin, RxJava, Typesafe Config | Apache License 2.0 |
| jsoup, Injekt | MIT |
| Logback | Eclipse Public License 1.0 / LGPL 2.1 |
| Tachiyomi/Mihon source API (`eu.kanade.tachiyomi.source`) | Apache License 2.0 |

The Java overrides in `JavaBridge/src` (`okhttp3/CompressionInterceptor`, `com/squareup/zstd/okio/OkioZstd`,
`app/cash/quickjs/QuickJs`) keep the APIs of OkHttp, Square's zstd-kmp and QuickJS-Java (Apache License 2.0).

Extensions are not part of this repository: the app downloads them from repositories the user adds.

## Machine-learning models (not in the repository; built with `Tools/`)

See [`Resources/Models/NOTICE.md`](Resources/Models/NOTICE.md). In short: the text detector
(ogkalu/comic-text-and-bubble-detector), manga-ocr (kha-white) and PaddleOCR are Apache-2.0; the manga
inpainting checkpoint's own terms are not stated by its author.

## Fonts (`Resources/Fonts`)

Lalezar, Marhey, Readex Pro and Tajawal: SIL Open Font License 1.1 (licence files next to each font).

## Data and services

AniList (public GraphQL API), DeepL API (the user's own key) and MangaDex (public API, bundled demo source).
Manga, manhwa and webtoon content belongs to its rights holders; the screenshots use it only to show the app.

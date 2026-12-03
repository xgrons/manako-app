#!/usr/bin/env python3
"""Trim Suwayomi-Server's fat jar down to what Mihon extensions need at runtime.

Keeps whole libraries that extensions commonly use (so code paths not exercised in testing
still resolve), the Suwayomi packages needed for Koin/AndroidCompat setup, config resources,
service files and Kotlin metadata. Drops the server, web UI, GraalJS, CEF, fonts, etc.

usage: build_runtime_jar.py <Suwayomi-Server.jar> <out.jar>
"""
import sys
import zipfile

LIBS = [
    "kotlin/", "kotlinx/", "okhttp3/", "okio/", "org/jsoup/", "rx/", "uy/kohesive/", "org/koin/",
    "xyz/nulldev/", "eu/kanade/", "android/", "androidx/", "org/json/", "com/typesafe/",
    "ch/qos/logback/", "org/slf4j/", "io/github/oshai/", "nl/adaptivity/", "com/russhwolf/",
    "ca/gosyer/", "app/cash/", "com/squareup/", "org/apache/commons/text/", "org/apache/commons/lang3/",
    "org/brotli/", "com/github/",
]
# Packages (Suwayomi + small helpers) needed by Koin/AndroidCompat setup.
SUWAYOMI_PKGS = {  # from a -Xlog:class+load trace of HitomiBridge init + MangaDex browse
    "suwayomi/tachidesk/manga/impl/update",
    "suwayomi/tachidesk/manga/impl/util/lang",
    "suwayomi/tachidesk/server",
    "io/github/config4k",
    "io/github/config4k/readers",
    "io/javalin/json",
}


def strip_versions(name: str) -> str:
    if name.startswith("META-INF/versions/"):
        parts = name.split("/", 3)
        return parts[3] if len(parts) > 3 else name
    return name


def wanted(name: str) -> bool:
    n = strip_versions(name)
    pkg = n.rsplit("/", 1)[0] if "/" in n else ""
    return any(n.startswith(l) for l in LIBS) or pkg in SUWAYOMI_PKGS


def main(src_path: str, out_path: str) -> None:
    src = zipfile.ZipFile(src_path)
    out = zipfile.ZipFile(out_path, "w", zipfile.ZIP_DEFLATED)
    n = 0
    for info in src.infolist():
        name = info.filename
        if name.endswith("/") or name == "META-INF/MANIFEST.MF":
            continue
        if name.endswith(".class"):
            take = wanted(name)
        elif "/" not in name:
            take = info.file_size < 512_000 and name.endswith((".conf", ".properties", ".xml", ".json"))
        else:
            take = (name.startswith("META-INF/services/") or name.endswith((".kotlin_module", ".kotlin_builtins"))
                    or (wanted(name) and info.file_size < 2_000_000))
        if take:
            out.writestr(info, src.read(name))
            n += 1
    out.close()
    print(f"{n} entries → {out_path}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])

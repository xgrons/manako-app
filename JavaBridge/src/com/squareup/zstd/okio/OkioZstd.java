package com.squareup.zstd.okio;

import okio.Sink;
import okio.Source;

/**
 * Manako override of Square's {@code com.squareup.zstd.okio.OkioZstd} (same static API), loaded ahead of
 * the runtime jar. The real implementation needs a native JNI library that can't load on iOS
 * ("Unsupported OS: darwin"). Mihon extensions use it only for on-device caches they write and read
 * back themselves (e.g. keiyoushi's {@code filters.json.zst}), so a pass-through keeps those caches
 * working: written and read uncompressed.
 *
 * HTTP never reaches this: our {@code okhttp3.CompressionInterceptor} override never advertises zstd.
 */
public final class OkioZstd {
    private static final byte[] EMPTY = new byte[0];

    private OkioZstd() {}

    public static Sink zstdCompress(Sink sink) { return sink; }

    public static Source zstdDecompress(Source source) { return source; }

    public static byte[] getEmptyByteArray() { return EMPTY; }
}

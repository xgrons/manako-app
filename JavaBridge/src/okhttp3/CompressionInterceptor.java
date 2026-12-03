package okhttp3;

import okhttp3.internal.http.HttpHeaders;
import okio.BufferedSource;
import okio.Okio;

import java.util.ArrayList;
import java.util.List;

/**
 * Manako override of OkHttp 5's {@code okhttp3.CompressionInterceptor}, loaded ahead of the runtime jar
 * (the app's {@code java/} dir is first on the classpath). Same public/internal API, one change: the
 * constructor drops zstd. Square's zstd decoder needs a native JNI library that can't load on iOS
 * ("Unsupported OS"), so we never advertise it and servers fall back to brotli or gzip, both pure Java.
 *
 * Extensions (e.g. keiyoushi's shared library) build their own {@code CompressionInterceptor(Zstd, Brotli, Gzip)},
 * so filtering at construction is the only place that catches every client.
 *
 * Kotlin {@code internal} members are compiled with the {@code $okhttp} suffix; keep those names.
 */
public class CompressionInterceptor implements Interceptor {
    private final DecompressionAlgorithm[] algorithms;
    private final String acceptEncoding;

    public CompressionInterceptor(DecompressionAlgorithm... algorithms) {
        List<DecompressionAlgorithm> keep = new ArrayList<>();
        for (DecompressionAlgorithm a : algorithms) {
            if (!"zstd".equalsIgnoreCase(a.getEncoding())) keep.add(a);
        }
        this.algorithms = keep.toArray(new DecompressionAlgorithm[0]);
        StringBuilder sb = new StringBuilder();
        for (DecompressionAlgorithm a : this.algorithms) {
            if (sb.length() > 0) sb.append(", ");
            sb.append(a.getEncoding());
        }
        this.acceptEncoding = sb.toString();
    }

    public final DecompressionAlgorithm[] getAlgorithms() { return algorithms; }

    public final String getAcceptEncoding$okhttp() { return acceptEncoding; }

    @Override
    public Response intercept(Interceptor.Chain chain) throws java.io.IOException {
        if (algorithms.length > 0 && chain.request().header("Accept-Encoding") == null) {
            Request request = chain.request().newBuilder().header("Accept-Encoding", acceptEncoding).build();
            return decompress$okhttp(chain.proceed(request));
        }
        return chain.proceed(chain.request());
    }

    public final Response decompress$okhttp(Response response) {
        if (!HttpHeaders.promisesBody(response)) return response;
        ResponseBody body = response.body();
        String encoding = response.header("Content-Encoding");
        if (encoding == null) return response;
        DecompressionAlgorithm algorithm = lookupDecompressor$okhttp(encoding);
        if (algorithm == null) return response;
        BufferedSource decompressed = Okio.buffer(algorithm.decompress(body.source()));
        return response.newBuilder()
            .removeHeader("Content-Encoding")
            .removeHeader("Content-Length")
            .body(ResponseBody.Companion.create(decompressed, body.contentType(), -1L))
            .build();
    }

    public final DecompressionAlgorithm lookupDecompressor$okhttp(String encoding) {
        for (DecompressionAlgorithm a : algorithms) {
            if (a.getEncoding().equalsIgnoreCase(encoding)) return a;
        }
        return null;
    }

    // Declared only so this file compiles; its compiled class is NOT shipped. The runtime jar's
    // okhttp3/CompressionInterceptor$DecompressionAlgorithm.class (same signature) is used.
    public interface DecompressionAlgorithm {
        String getEncoding();
        okio.Source decompress(BufferedSource compressedSource);
    }
}

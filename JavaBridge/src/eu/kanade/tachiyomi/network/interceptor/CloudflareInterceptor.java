package eu.kanade.tachiyomi.network.interceptor;

import java.io.File;
import java.io.FileReader;
import java.io.FileWriter;
import java.io.IOException;
import java.util.Map;
import java.util.Properties;
import java.util.concurrent.ConcurrentHashMap;
import kotlin.Unit;
import kotlin.jvm.functions.Function1;
import okhttp3.Interceptor;
import okhttp3.Request;
import okhttp3.Response;

/**
 * Manako override of Suwayomi's interceptor. The original reads Suwayomi's ServerConfig (FlareSolverr / headless
 * browser settings), which doesn't exist on iOS → NullPointerException on every Cloudflare-protected site (Kagane).
 *
 * Here a challenge fails with "Cloudflare challenge"; the app shows its web-view solver (real Safari, since Turnstile
 * loops when the browser lies about its User-Agent) and hands back the clearance cookies plus Safari's User-Agent.
 * cf_clearance is bound to that User-Agent, so requests to that site are sent with it from then on.
 */
public final class CloudflareInterceptor implements Interceptor {
    private static final Map<String, String> UA = new ConcurrentHashMap<>();
    private static volatile boolean loaded = false;

    public CloudflareInterceptor(Function1<? super String, Unit> setUserAgent) {}

    private static File store() { return new File(System.getProperty("user.home"), "manako-cf-useragents.properties"); }

    private static synchronized void load() {
        if (loaded) return;
        loaded = true;
        Properties p = new Properties();
        try (FileReader r = new FileReader(store())) { p.load(r); } catch (IOException ignored) {}
        for (String k : p.stringPropertyNames()) UA.put(k, p.getProperty(k));
    }

    /** Remember the browser User-Agent that solved `host`'s challenge (persisted across launches). */
    public static synchronized void setUserAgent(String host, String ua) {
        load();
        UA.put(baseDomain(host), ua);
        Properties p = new Properties();
        p.putAll(UA);
        try (FileWriter w = new FileWriter(store())) { p.store(w, "Cloudflare-solved User-Agents"); } catch (IOException ignored) {}
    }

    private static String baseDomain(String host) {
        String[] parts = host.split("\\.");
        return parts.length <= 2 ? host : parts[parts.length - 2] + "." + parts[parts.length - 1];
    }

    @Override
    public Response intercept(Interceptor.Chain chain) throws IOException {
        load();
        Request req = SiteFixes.apply(chain.request());
        String ua = UA.get(baseDomain(req.url().host()));
        if (ua != null) req = req.newBuilder().header("User-Agent", ua).build();
        Response res = chain.proceed(req);
        String server = res.header("Server", "");
        boolean challenge = (res.code() == 403 || res.code() == 503 || res.code() == 429)
            && (server.startsWith("cloudflare") || res.header("cf-mitigated") != null);
        if (!challenge) return res;
        res.close();
        throw new IOException("Cloudflare challenge on " + req.url().host());
    }
}

/** Small request fixes for extensions whose site changed (patched here because the extension jars are signed). */
final class SiteFixes {
    static Request apply(Request req) {
        okhttp3.HttpUrl u = req.url();
        // GoodToon "Latest" asks for /?pg=N, which the site now answers with page 1; its own links use
        // /?mcat=all&pg=N. Without this, scrolling Latest never got past the first page.
        if (u.host().contains("goodtoon") && "/".equals(u.encodedPath())
                && u.queryParameter("pg") != null && u.queryParameter("mcat") == null && u.queryParameter("q") == null) {
            return req.newBuilder().url(u.newBuilder().addQueryParameter("mcat", "all").build()).build();
        }
        return req;
    }
}

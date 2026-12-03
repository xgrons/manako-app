import eu.kanade.tachiyomi.App;
import eu.kanade.tachiyomi.AppModuleKt;
import eu.kanade.tachiyomi.network.HttpException;
import eu.kanade.tachiyomi.source.CatalogueSource;
import eu.kanade.tachiyomi.source.Source;
import eu.kanade.tachiyomi.source.SourceFactory;
import eu.kanade.tachiyomi.source.ConfigurableSource;
import eu.kanade.tachiyomi.source.ConfigurableSourceKt;
import eu.kanade.tachiyomi.source.model.Filter;
import eu.kanade.tachiyomi.source.model.FilterList;
import androidx.preference.Preference;
import androidx.preference.PreferenceScreen;
import androidx.preference.ListPreference;
import androidx.preference.MultiSelectListPreference;
import androidx.preference.EditTextPreference;
import androidx.preference.TwoStatePreference;
import eu.kanade.tachiyomi.source.model.MangasPage;
import eu.kanade.tachiyomi.source.model.Page;
import eu.kanade.tachiyomi.source.model.SChapter;
import eu.kanade.tachiyomi.source.model.SManga;
import eu.kanade.tachiyomi.source.model.SMangaUpdate;
import eu.kanade.tachiyomi.source.online.HttpSource;
import kotlin.Unit;
import kotlin.coroutines.Continuation;
import kotlin.coroutines.EmptyCoroutineContext;
import kotlinx.coroutines.BuildersKt;
import okhttp3.Request;
import okhttp3.Response;
import org.json.JSONArray;
import org.json.JSONObject;
import org.koin.core.context.DefaultContextExtKt;
import org.koin.core.module.Module;
import suwayomi.tachidesk.server.ApplicationDirs;
import suwayomi.tachidesk.server.ServerSetupKt;
import xyz.nulldev.androidcompat.AndroidCompat;
import xyz.nulldev.androidcompat.AndroidCompatInitializer;
import xyz.nulldev.androidcompat.AndroidCompatModuleKt;
import xyz.nulldev.ts.config.ConfigManagerModuleKt;

import java.io.File;
import java.io.InputStream;
import java.lang.reflect.Method;
import java.net.URL;
import java.net.URLClassLoader;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.cert.Certificate;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Function;
import java.util.jar.JarEntry;
import java.util.jar.JarFile;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Manako ⇄ Mihon extension bridge. One string-in/string-out entry point keeps JNI trivial:
 *   String call(String op, String jsonArgs)   → JSON {"ok":true,...} or {"ok":false,"error":...}
 *   byte[] callBytes(String op, String json)  → raw bytes (images), or null on error
 *
 * Mirrors Suwayomi's applicationSetup (Koin + AndroidCompat) without the server.
 */
public final class ManakoBridge {
    private static volatile boolean ready = false;
    private static final Map<String, Source> sources = new ConcurrentHashMap<>();
    private static final Map<String, URLClassLoader> loaders = new ConcurrentHashMap<>();

    private ManakoBridge() {}

    // ---------------------------------------------------------------- entry points

    public static String call(String op, String json) {
        try {
            JSONObject a = json == null || json.isEmpty() ? new JSONObject() : new JSONObject(json);
            JSONObject r = switch (op) {
                case "init" -> init(a);
                case "inspect" -> inspect(a);
                case "load" -> load(a);
                case "popular" -> mangasPage(source(a), "popular", a);
                case "latest" -> mangasPage(source(a), "latest", a);
                case "search" -> mangasPage(source(a), "search", a);
                case "filters" -> new JSONObject().put("data", filtersJson(source(a).getFilterList()));
                case "preferences" -> preferences(a);
                case "setPreference" -> setPreference(a);
                case "update" -> update(a);
                case "pages" -> pages(a);
                case "imageRequest" -> imageRequest(a);
                case "userAgent" -> new JSONObject().put("userAgent", network().defaultUserAgentProvider());
                case "setCookies" -> setCookies(a);
                case "ping" -> new JSONObject().put("pong", true).put("ready", ready).put("sources", sources.size());
                default -> throw new IllegalArgumentException("unknown op " + op);
            };
            return r.put("ok", true).toString();
        } catch (Throwable t) {
            return error(t).toString();
        }
    }

    public static byte[] callBytes(String op, String json) {
        try {
            JSONObject a = new JSONObject(json);
            HttpSource src = http(a);
            if (op.equals("cover")) {
                // Covers through the extension's client: its headers, interceptors and cookies (Cloudflare clearance).
                Request req = new Request.Builder().url(a.getString("url")).headers(src.getHeaders()).build();
                try (Response res = src.getClient().newCall(req).execute()) {
                    if (!res.isSuccessful()) throw new HttpException(res.code());
                    return res.body().bytes();
                }
            }
            if (!op.equals("image")) throw new IllegalArgumentException("unknown op " + op);
            Page p = page(a);
            if (p.getImageUrl() == null || p.getImageUrl().isEmpty()) p.setImageUrl(await(c -> src.getImageUrl(p, (Continuation) c)));
            Request req = imageRequestOf(src, p);
            try (Response res = src.getClient().newCall(req).execute()) {
                if (!res.isSuccessful()) throw new HttpException(res.code());
                return res.body().bytes();
            }
        } catch (Throwable t) {
            System.err.println("ManakoBridge.callBytes: " + t);
            return null;
        }
    }

    // ---------------------------------------------------------------- Cloudflare

    private static eu.kanade.tachiyomi.network.NetworkHelper network() {
        return uy.kohesive.injekt.InjektKt.getInjekt().getInstance(eu.kanade.tachiyomi.network.NetworkHelper.class);
    }

    /** Cookies from the app's web-view solver → the JVM cookie store (clearance for Cloudflare-protected sources). */
    private static JSONObject setCookies(JSONObject a) {
        okhttp3.HttpUrl url = okhttp3.HttpUrl.get(a.getString("url"));
        org.json.JSONArray arr = a.getJSONArray("cookies");
        List<okhttp3.Cookie> list = new java.util.ArrayList<>();
        for (int i = 0; i < arr.length(); i++) {
            JSONObject c = arr.getJSONObject(i);
            okhttp3.Cookie.Builder b = new okhttp3.Cookie.Builder().name(c.getString("name")).value(c.getString("value"))
                .path(c.optString("path", "/"));
            String domain = c.optString("domain", url.host()).replaceFirst("^\\.", "");
            b = c.optString("domain", "").startsWith(".") ? b.domain(domain) : b.hostOnlyDomain(domain);
            if (c.has("expires")) b = b.expiresAt(c.getLong("expires"));
            if (c.optBoolean("secure")) b = b.secure();
            if (c.optBoolean("httpOnly")) b = b.httpOnly();
            list.add(b.build());
        }
        network().getCookieStore().addAll(url, list);
        if (a.has("userAgent")) eu.kanade.tachiyomi.network.interceptor.CloudflareInterceptor.setUserAgent(url.host(), a.getString("userAgent"));
        return new JSONObject().put("count", list.size());
    }

    // ---------------------------------------------------------------- setup

    private static synchronized JSONObject init(JSONObject a) throws Exception {
        if (!ready) {
            String root = a.getString("root");
            new File(root).mkdirs();
            ApplicationDirs dirs = new ApplicationDirs(root, root + "/tmp");
            App app = new App();
            List<Module> modules = List.of(
                AppModuleKt.createAppModule(app),
                AndroidCompatModuleKt.androidCompatModule(),
                ConfigManagerModuleKt.configManagerModule(),
                ServerSetupKt.serverModule(dirs));
            DefaultContextExtKt.startKoin(k -> { k.modules(modules); return Unit.INSTANCE; });
            new AndroidCompatInitializer().init();
            new AndroidCompat().startApp(app);
            manako.AndroidShims.initBuild();
            ready = true;
        }
        return new JSONObject().put("ready", true);
    }

    /** Read manifest metadata and verify the jar signature; returns the signer cert SHA-256. */
    private static JSONObject inspect(JSONObject a) throws Exception {
        File f = new File(a.getString("jar"));
        JSONObject r = new JSONObject();
        try (JarFile jar = new JarFile(f, true)) {
            Map<String, String> meta = manifestMeta(jar);
            r.put("pkg", meta.getOrDefault("@package", ""));
            r.put("factory", meta.getOrDefault("tachiyomi.extension.class", ""));
            r.put("name", meta.getOrDefault("tachiyomix.name", ""));
            r.put("nsfw", "1".equals(meta.get("tachiyomi.extension.nsfw")));
            r.put("lib", meta.getOrDefault("tachiyomix.extensionLib", ""));
            r.put("signer", signerSha256(jar));
        }
        return r;
    }

    private static synchronized JSONObject load(JSONObject a) throws Exception {
        String jarPath = a.getString("jar"), factory = a.getString("factory");
        URLClassLoader old = loaders.remove(jarPath);
        if (old != null) old.close();
        URLClassLoader cl = new URLClassLoader(new URL[]{ new File(jarPath).toURI().toURL() }, ManakoBridge.class.getClassLoader());
        loaders.put(jarPath, cl);
        Object o = cl.loadClass(factory).getDeclaredConstructor().newInstance();
        List<Source> list = o instanceof SourceFactory sf ? sf.createSources() : List.of((Source) o);
        JSONArray out = new JSONArray();
        for (Source s : list) {
            sources.put(Long.toString(s.getId()), s);
            JSONObject j = new JSONObject().put("id", Long.toString(s.getId())).put("name", s.getName()).put("lang", s.getLang());
            if (s instanceof HttpSource h) j.put("baseUrl", h.getBaseUrl());
            if (s instanceof CatalogueSource c) j.put("supportsLatest", c.getSupportsLatest());
            out.put(j);
        }
        return new JSONObject().put("sources", out);
    }

    // ---------------------------------------------------------------- browsing

    private static JSONObject mangasPage(Source s, String kind, JSONObject a) throws Exception {
        int page = a.optInt("page", 1);
        MangasPage mp = switch (kind) {
            case "latest" -> await(c -> s.getLatestUpdates(page, (Continuation) c));
            case "search" -> {
                FilterList filters = s.getFilterList();
                // Filter states from the app, in the same order as `filters` returned them (Mihon's filter sheet).
                JSONArray states = a.optJSONArray("filters");
                if (states != null) applyFilters(filters, states);
                String q = a.optString("query", "");
                yield await(c -> s.getSearchManga(page, q, filters, (Continuation) c));
            }
            default -> await(c -> s.getPopularManga(page, (Continuation) c));
        };
        JSONArray items = new JSONArray();
        for (SManga m : mp.getMangas()) {
            items.put(new JSONObject().put("title", m.getTitle()).put("url", m.getUrl())
                .put("cover", m.getThumbnail_url() == null ? JSONObject.NULL : m.getThumbnail_url())
                .put("memo", memoOut(m.getMemo())));
        }
        return new JSONObject().put("data", items).put("hasNext", mp.getHasNextPage());
    }

    // ---------------------------------------------------------------- filters

    @SuppressWarnings({"rawtypes", "unchecked"})
    private static JSONArray filtersJson(Iterable<?> list) {
        JSONArray out = new JSONArray();
        for (Object o : list) {
            Filter f = (Filter) o;
            JSONObject j = new JSONObject().put("name", f.getName());
            if (f instanceof Filter.Header) j.put("type", "header");
            else if (f instanceof Filter.Separator) j.put("type", "separator");
            else if (f instanceof Filter.Select sel) {
                j.put("type", "select").put("values", new JSONArray(sel.getDisplayValues())).put("state", (Integer) f.getState());
            } else if (f instanceof Filter.Text) j.put("type", "text").put("state", String.valueOf(f.getState()));
            else if (f instanceof Filter.CheckBox) j.put("type", "checkbox").put("state", (Boolean) f.getState());
            else if (f instanceof Filter.TriState) j.put("type", "tristate").put("state", (Integer) f.getState());
            else if (f instanceof Filter.Group) j.put("type", "group").put("state", filtersJson((Iterable<?>) f.getState()));
            else if (f instanceof Filter.Sort sort) {
                j.put("type", "sort").put("values", new JSONArray(sort.getValues()));
                Filter.Sort.Selection selection = (Filter.Sort.Selection) f.getState();
                if (selection != null) j.put("state", new JSONObject().put("index", selection.getIndex()).put("ascending", selection.getAscending()));
            } else j.put("type", "unknown");
            out.put(j);
        }
        return out;
    }

    @SuppressWarnings({"rawtypes", "unchecked"})
    private static void applyFilters(Iterable<?> list, JSONArray states) {
        int i = 0;
        for (Object o : list) {
            if (i >= states.length()) break;
            JSONObject st = states.optJSONObject(i++);
            if (st == null || !st.has("state") || st.isNull("state")) continue;
            Filter f = (Filter) o;
            if (f instanceof Filter.Select || f instanceof Filter.TriState) f.setState(st.getInt("state"));
            else if (f instanceof Filter.Text) f.setState(st.getString("state"));
            else if (f instanceof Filter.CheckBox) f.setState(st.getBoolean("state"));
            else if (f instanceof Filter.Group) applyFilters((Iterable<?>) f.getState(), st.getJSONArray("state"));
            else if (f instanceof Filter.Sort) {
                JSONObject sel = st.getJSONObject("state");
                f.setState(new Filter.Sort.Selection(sel.getInt("index"), sel.getBoolean("ascending")));
            }
        }
    }

    // ---------------------------------------------------------------- source settings (ConfigurableSource)

    private static final java.util.Map<String, PreferenceScreen> screens = new java.util.concurrent.ConcurrentHashMap<>();

    /** The source's preference screen, built once (as Suwayomi does) on the source's own SharedPreferences. */
    private static PreferenceScreen screen(Source s) {
        return screens.computeIfAbsent(Long.toString(s.getId()), id -> {
            ConfigurableSource cs = (ConfigurableSource) s;
            android.content.Context ctx = org.koin.java.KoinJavaComponent.get(android.app.Application.class);
            PreferenceScreen sc = new PreferenceScreen(ctx);
            sc.setSharedPreferences(ConfigurableSourceKt.sourcePreferences(cs));
            cs.setupPreferenceScreen(sc);
            return sc;
        });
    }

    private static String str(CharSequence c) { return c == null ? "" : c.toString(); }

    private static JSONObject preferences(JSONObject a) {
        Source s = source(a);
        JSONArray out = new JSONArray();
        if (!(s instanceof ConfigurableSource)) return new JSONObject().put("data", out).put("configurable", false);
        int index = 0;
        for (Preference p : screen(s).getPreferences()) {
            JSONObject j = new JSONObject().put("index", index++).put("key", p.getKey() == null ? "" : p.getKey())
                .put("title", str(p.getTitle())).put("summary", str(p.getSummary()))
                .put("enabled", p.isEnabled()).put("visible", p.getVisible());
            Object v = p.getCurrentValue();
            if (v == null) v = p.getDefaultValue();   // never changed: the extension's default
            if (p instanceof ListPreference lp) {
                j.put("type", "list").put("entries", charSeqs(lp.getEntries())).put("entryValues", charSeqs(lp.getEntryValues()))
                    .put("value", v == null ? "" : v.toString());
            } else if (p instanceof MultiSelectListPreference mp) {
                j.put("type", "multi").put("entries", charSeqs(mp.getEntries())).put("entryValues", charSeqs(mp.getEntryValues()))
                    .put("value", v instanceof java.util.Collection<?> c ? new JSONArray(c) : new JSONArray());
            } else if (p instanceof TwoStatePreference) {
                j.put("type", "switch").put("value", v instanceof Boolean b && b);
            } else if (p instanceof EditTextPreference) {
                j.put("type", "text").put("value", v == null ? "" : v.toString());
            } else {
                j.put("type", "other");
            }
            out.put(j);
        }
        return new JSONObject().put("data", out).put("configurable", true);
    }

    private static JSONArray charSeqs(CharSequence[] a) {
        JSONArray out = new JSONArray();
        if (a != null) for (CharSequence c : a) out.put(str(c));
        return out;
    }

    private static JSONObject setPreference(JSONObject a) {
        Source s = source(a);
        if (!(s instanceof ConfigurableSource)) throw new IllegalArgumentException("Source has no settings");
        Preference p = screen(s).getPreferences().get(a.getInt("index"));
        Object value;
        if (p instanceof MultiSelectListPreference) {
            java.util.Set<String> set = new java.util.HashSet<>();
            JSONArray arr = a.getJSONArray("value");
            for (int i = 0; i < arr.length(); i++) set.add(arr.getString(i));
            value = set;
        } else if (p instanceof TwoStatePreference) value = a.getBoolean("value");
        else value = a.getString("value");
        // Same order as Suwayomi: the extension's listener may veto the change.
        if (p.callChangeListener(value)) p.saveNewValue(value);
        return preferences(a);
    }

    private static JSONObject update(JSONObject a) throws Exception {
        Source s = source(a);
        SManga m = SManga.Companion.create();
        m.setUrl(a.getString("url"));
        m.setTitle(a.optString("title", ""));
        memoIn(a, m::setMemo);
        // Library updates ask for chapters only (as Mihon does): no details parse, and for sources whose details
        // live on another page, one request fewer.
        boolean needDetails = a.optBoolean("details", true);
        SMangaUpdate up = await(c -> s.getMangaUpdate(m, List.of(), needDetails, true, (Continuation) c));
        SManga d = up.getManga();
        JSONObject det = new JSONObject()
            .put("title", d.getTitle())
            .put("author", nz(d.getAuthor())).put("artist", nz(d.getArtist()))
            .put("description", nz(d.getDescription()))
            .put("status", status(d.getStatus()))
            .put("cover", nz(d.getThumbnail_url()))
            .put("memo", memoOut(d.getMemo()));
        JSONArray genres = new JSONArray();
        if (d.getGenre() != null) for (String g : d.getGenre().split(",")) if (!g.isBlank()) genres.put(g.trim());
        det.put("genres", genres);
        JSONArray chs = new JSONArray();
        for (SChapter ch : up.getChapters()) {
            JSONObject j = new JSONObject().put("name", ch.getName()).put("url", ch.getUrl())
                .put("scanlator", nz(ch.getScanlator()))
                .put("memo", memoOut(ch.getMemo()));
            if (ch.getChapter_number() >= 0) j.put("number", (double) ch.getChapter_number());
            if (ch.getDate_upload() > 0) j.put("date", ch.getDate_upload());
            chs.put(j);
        }
        return new JSONObject().put("details", det).put("chapters", chs);
    }

    private static JSONObject pages(JSONObject a) throws Exception {
        Source s = source(a);
        SChapter ch = SChapter.Companion.create();
        ch.setUrl(a.getString("url"));
        ch.setName(a.optString("name", ""));
        memoIn(a, ch::setMemo);
        List<Page> pages = await(c -> s.getPageList(ch, (Continuation) c));
        JSONArray out = new JSONArray();
        for (Page p : pages) {
            out.put(new JSONObject().put("index", p.getIndex()).put("url", nz(p.getUrl()))
                .put("imageUrl", nz(p.getImageUrl())));
        }
        return new JSONObject().put("data", out);
    }

    /** The exact request the extension would make for an image (URL + headers), so Swift can fetch it natively. */
    private static JSONObject imageRequest(JSONObject a) throws Exception {
        HttpSource src = http(a);
        Page p = page(a);
        if (p.getImageUrl() == null || p.getImageUrl().isEmpty()) p.setImageUrl(await(c -> src.getImageUrl(p, (Continuation) c)));
        Request req = imageRequestOf(src, p);
        JSONObject h = new JSONObject();
        for (kotlin.Pair<? extends String, ? extends String> kv : req.headers()) h.put(kv.getFirst(), kv.getSecond());
        return new JSONObject().put("url", req.url().toString()).put("method", req.method()).put("headers", h)
            .put("imageUrl", p.getImageUrl());
    }

    // ---------------------------------------------------------------- helpers

    private static Source source(JSONObject a) {
        if (!ready) throw new IllegalStateException("bridge not initialised");
        Source s = sources.get(a.getString("sourceId"));
        if (s == null) throw new IllegalStateException("source not loaded: " + a.getString("sourceId"));
        return s;
    }

    private static HttpSource http(JSONObject a) {
        if (source(a) instanceof HttpSource h) return h;
        throw new IllegalStateException("not an HttpSource");
    }

    private static Page page(JSONObject a) {
        String img = a.optString("imageUrl", "");
        return new Page(a.optInt("index", 0), a.optString("pageUrl", ""), img.isEmpty() ? null : img, null);
    }

    private static Request imageRequestOf(HttpSource src, Page p) throws Exception {
        Method m = findMethod(src.getClass(), "imageRequest", Page.class);
        m.setAccessible(true);
        return (Request) m.invoke(src, p);
    }

    private static Method findMethod(Class<?> c, String name, Class<?>... types) throws NoSuchMethodException {
        for (Class<?> k = c; k != null; k = k.getSuperclass()) {
            try { return k.getDeclaredMethod(name, types); } catch (NoSuchMethodException ignored) {}
        }
        throw new NoSuchMethodException(name);
    }

    @SuppressWarnings("unchecked")
    private static <T> T await(Function<Continuation<? super T>, Object> call) throws InterruptedException {
        return (T) BuildersKt.runBlocking(EmptyCoroutineContext.INSTANCE,
            (scope, cont) -> call.apply((Continuation<? super T>) cont));
    }

    /**
     * extensions-lib 1.6 lets sources stash data on SManga/SChapter in a JsonObject "memo". The host must
     * persist it and hand it back (e.g. 3asq throws "Refresh the chapter list." without it). We carry it as a
     * JSON string so Swift can store it opaquely.
     */
    private static Object memoOut(kotlinx.serialization.json.JsonObject memo) {
        return memo == null || memo.isEmpty() ? JSONObject.NULL : memo.toString();
    }

    private static void memoIn(JSONObject a, java.util.function.Consumer<kotlinx.serialization.json.JsonObject> set) {
        String m = a.optString("memo", "");
        if (m.isEmpty() || m.equals("null")) return;
        kotlinx.serialization.json.JsonElement el = kotlinx.serialization.json.Json.Default.parseToJsonElement(m);
        if (el instanceof kotlinx.serialization.json.JsonObject o) set.accept(o);
    }

    private static Object nz(String s) { return s == null ? JSONObject.NULL : s; }

    private static String status(int s) {
        return switch (s) {
            case 1 -> "ongoing"; case 2 -> "completed"; case 3 -> "licensed";
            case 4 -> "publishing finished"; case 5 -> "cancelled"; case 6 -> "hiatus";
            default -> "unknown";
        };
    }

    private static JSONObject error(Throwable t) {
        System.err.println("ManakoBridge error:");
        t.printStackTrace();
        Throwable root = t;
        while (root.getCause() != null && root.getCause() != root) root = root.getCause();
        String msg = root.getClass().getSimpleName() + (root.getMessage() != null ? ": " + root.getMessage() : "");
        boolean cf = msg.toLowerCase().contains("cloudflare")
            || (root instanceof HttpException he && (he.getCode() == 403 || he.getCode() == 503));
        return new JSONObject().put("ok", false).put("error", msg).put("cloudflare", cf);
    }

    /** Keiyoushi jars carry a plain-text AndroidManifest.xml; extract package + meta-data name/value pairs. */
    private static Map<String, String> manifestMeta(JarFile jar) throws Exception {
        Map<String, String> m = new java.util.HashMap<>();
        JarEntry e = jar.getJarEntry("AndroidManifest.xml");
        if (e == null) return m;
        String xml;
        try (InputStream in = jar.getInputStream(e)) { xml = new String(in.readAllBytes(), StandardCharsets.UTF_8); }
        Matcher pkg = Pattern.compile("package=\"([^\"]+)\"").matcher(xml);
        if (pkg.find()) m.put("@package", pkg.group(1));
        Matcher md = Pattern.compile("<meta-data\\s+android:name=\"([^\"]+)\"\\s+android:value=\"([^\"]*)\"").matcher(xml);
        while (md.find()) m.put(md.group(1), md.group(2));
        return m;
    }

    /** Reads every entry (required for JarFile verification) and returns the single signer's cert SHA-256. */
    private static String signerSha256(JarFile jar) throws Exception {
        Certificate signer = null;
        byte[] buf = new byte[16384];
        for (Enumeration<JarEntry> en = jar.entries(); en.hasMoreElements(); ) {
            JarEntry e = en.nextElement();
            if (e.isDirectory() || e.getName().startsWith("META-INF/")) continue;
            try (InputStream in = jar.getInputStream(e)) { while (in.read(buf) != -1) { /* verify digest */ } }
            Certificate[] certs = e.getCertificates();
            if (certs == null || certs.length == 0) throw new SecurityException("unsigned entry: " + e.getName());
            if (signer == null) signer = certs[0];
            else if (!signer.equals(certs[0])) throw new SecurityException("mixed signers");
        }
        if (signer == null) throw new SecurityException("no signed entries");
        byte[] d = MessageDigest.getInstance("SHA-256").digest(signer.getEncoded());
        StringBuilder sb = new StringBuilder();
        for (byte b : d) sb.append(String.format("%02x", b));
        return sb.toString();
    }

    // ---------------------------------------------------------------- Mac smoke test

    public static void main(String[] args) {
        String root = args[0], jar = args[1];
        System.out.println(call("init", new JSONObject().put("root", root).toString()));
        String ins = call("inspect", new JSONObject().put("jar", jar).toString());
        System.out.println(ins);
        JSONObject i = new JSONObject(ins);
        String loaded = call("load", new JSONObject().put("jar", jar).put("factory", i.getString("factory")).toString());
        JSONArray srcs = new JSONObject(loaded).getJSONArray("sources");
        String id = null;
        for (int k = 0; k < srcs.length(); k++) if (srcs.getJSONObject(k).getString("lang").equals("en")) id = srcs.getJSONObject(k).getString("id");
        System.out.println("sources=" + srcs.length() + " en=" + id);
        JSONObject pop = new JSONObject(call("popular", new JSONObject().put("sourceId", id).put("page", 1).toString()));
        System.out.println("popular ok=" + pop.getBoolean("ok") + " n=" + pop.getJSONArray("data").length());
        JSONObject srch = new JSONObject(call("search", new JSONObject().put("sourceId", id).put("query", "solo").toString()));
        System.out.println("search ok=" + srch.getBoolean("ok") + " n=" + (srch.has("data") ? srch.getJSONArray("data").length() : srch));
        JSONArray items = pop.getJSONArray("data");
        for (int k = 0; k < items.length(); k++) {
            JSONObject it = items.getJSONObject(k);
            JSONObject up = new JSONObject(call("update", new JSONObject().put("sourceId", id).put("url", it.getString("url")).put("title", it.getString("title")).toString()));
            int n = up.getJSONArray("chapters").length();
            System.out.println("update " + it.getString("title") + " chapters=" + n + " status=" + up.getJSONObject("details").get("status"));
            if (n == 0) continue;
            JSONObject ch = up.getJSONArray("chapters").getJSONObject(0);
            JSONObject pg = new JSONObject(call("pages", new JSONObject().put("sourceId", id).put("url", ch.getString("url")).toString()));
            JSONObject p0 = pg.getJSONArray("data").getJSONObject(0);
            JSONObject ir = new JSONObject(call("imageRequest", new JSONObject().put("sourceId", id).put("pageUrl", p0.get("url").toString()).put("imageUrl", p0.get("imageUrl") == JSONObject.NULL ? "" : p0.getString("imageUrl")).put("index", 0).toString()));
            System.out.println("pages=" + pg.getJSONArray("data").length() + " imageRequest=" + ir.optString("url") + " headers=" + ir.optJSONObject("headers"));
            byte[] img = callBytes("image", new JSONObject().put("sourceId", id).put("pageUrl", p0.get("url").toString()).put("imageUrl", p0.get("imageUrl") == JSONObject.NULL ? "" : p0.getString("imageUrl")).put("index", 0).toString());
            System.out.println("image bytes=" + (img == null ? -1 : img.length));
            break;
        }
        System.out.println("BRIDGE DONE");
    }
}

package app.cash.quickjs;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.Closeable;

/**
 * Manako override of {@code app.cash.quickjs.QuickJs}. Suwayomi backs this class with GraalJS, which is
 * huge and would run as an interpreter on top of our interpreter-only JVM. Here the same API runs on
 * Apple's JavaScriptCore through three JNI natives that ManakoJVM registers at boot
 * (Sources/JVM/ManakoJSC.c).
 *
 * Used by extensions directly ({@code QuickJs.create().evaluate(...)}) and by Mihon's
 * {@code JavaScriptEngine.evaluate}. Result conversion mirrors Suwayomi's {@code translateType}.
 *
 * Mac testing: {@code -Dmanako.jsc.lib=/path/libmanakojsc.dylib} loads the same C code as a JNI library.
 */
public final class QuickJs implements Closeable {
    static {
        String lib = System.getProperty("manako.jsc.lib");
        if (lib != null && !lib.isEmpty()) System.load(lib);
    }

    private static native long nativeCreate();
    /** Returns a tagged string: b:/n:/s:/a:&lt;json&gt;/o:&lt;json&gt;/u: or e:&lt;error message&gt;. */
    private static native String nativeEvaluate(long ctx, String script);
    private static native void nativeRelease(long ctx);

    private long ctx;

    public static QuickJs create() { return new QuickJs(); }

    public QuickJs() {
        ctx = nativeCreate();
        if (ctx == 0) throw new QuickJsException("JavaScriptCore context could not be created", null);
    }

    public Object evaluate(String script, String ignoredFileName) { return evaluate(script); }

    public Object evaluate(String script) {
        if (ctx == 0) throw new QuickJsException("QuickJs is closed", null);
        String r = nativeEvaluate(ctx, script);
        if (r == null || r.length() < 2) return null;
        String body = r.substring(2);
        switch (r.charAt(0)) {
            case 'e': throw new QuickJsException(body, null);
            case 'b': return "1".equals(body);
            case 'n': return number(Double.parseDouble(body));
            case 's': return body;
            case 'a': return array(new JSONArray(body));
            case 'o': return body;          // plain object → its JSON (GraalJS returned an opaque Value)
            default: return null;           // undefined / null
        }
    }

    private static Object number(double d) {
        if (d == Math.rint(d) && !Double.isInfinite(d)) {
            if (d >= Integer.MIN_VALUE && d <= Integer.MAX_VALUE) return (int) d;
            if (d >= Long.MIN_VALUE && d <= Long.MAX_VALUE) return (long) d;
        }
        return d;
    }

    /** Same element-type rules as Suwayomi: decided by the first element. */
    private static Object array(JSONArray a) {
        int n = a.length();
        if (n == 0) return new int[0];
        Object first = a.get(0);
        if (first instanceof Boolean) {
            boolean[] out = new boolean[n];
            for (int i = 0; i < n; i++) out[i] = a.optBoolean(i);
            return out;
        }
        if (first instanceof Number) {
            Object f = number(((Number) first).doubleValue());
            if (f instanceof Integer) {
                int[] out = new int[n];
                for (int i = 0; i < n; i++) out[i] = a.optInt(i);
                return out;
            }
            if (f instanceof Long) {
                long[] out = new long[n];
                for (int i = 0; i < n; i++) out[i] = a.optLong(i);
                return out;
            }
            double[] out = new double[n];
            for (int i = 0; i < n; i++) out[i] = a.optDouble(i);
            return out;
        }
        if (first instanceof String) {
            String[] out = new String[n];
            for (int i = 0; i < n; i++) out[i] = a.isNull(i) ? null : String.valueOf(a.get(i));
            return out;
        }
        Object[] out = new Object[n];
        for (int i = 0; i < n; i++) out[i] = a.isNull(i) ? null : a.get(i).toString();
        return out;
    }

    public byte[] compile(String sourceCode, String ignoredFileName) { return sourceCode.getBytes(); }

    public Object execute(byte[] bytecode) { return evaluate(new String(bytecode)); }

    /** Only primitives/strings can cross into JavaScriptCore (GraalJS also allowed Java host objects). */
    public <T> void set(String name, Class<T> ignoredType, T object) {
        String js;
        if (object == null) js = "null";
        else if (object instanceof String s) js = JSONObject.quote(s);
        else if (object instanceof Number || object instanceof Boolean) js = object.toString();
        else throw new QuickJsException("Manako's JavaScriptCore engine can't expose Java objects (" + object.getClass().getName() + ")", null);
        evaluate("globalThis[" + JSONObject.quote(name) + "] = " + js + ";");
    }

    @Override
    public void close() {
        if (ctx != 0) {
            nativeRelease(ctx);
            ctx = 0;
        }
    }
}

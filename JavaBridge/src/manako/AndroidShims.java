package manako;

import android.app.ActivityManager;
import android.content.Context;
import android.content.res.Configuration;
import android.content.res.Resources;
import android.util.DisplayMetrics;

import java.lang.reflect.Field;
import java.util.Locale;

/**
 * Real implementations for Android APIs that Suwayomi's AndroidCompat leaves as {@code throw new RuntimeException("Stub!")}.
 * {@code JavaBridge/tools/AndroidPatcher.java} rewrites the stubbed methods (at build time, via ASM) to call these.
 *
 * Seen in the wild: MangaTek (ar) builds a browser fingerprint from
 * {@code Resources.getSystem().getDisplayMetrics()} and {@code ActivityManager.getMemoryInfo()}.
 *
 * Static methods named {@code <Class>_<method>}; instance methods take the receiver as the first parameter.
 * Screen values come from -Dmanako.screen.* (set by ManakoJVM.m from UIScreen); defaults = iPhone 16 Pro Max.
 */
public final class AndroidShims {
    private AndroidShims() {}

    private static final sun.misc.Unsafe UNSAFE;
    static {
        try {
            Field f = sun.misc.Unsafe.class.getDeclaredField("theUnsafe");
            f.setAccessible(true);
            UNSAFE = (sun.misc.Unsafe) f.get(null);
        } catch (Exception e) { throw new ExceptionInInitializerError(e); }
    }

    /** Instantiate without running the stubbed constructor. */
    @SuppressWarnings("unchecked")
    static <T> T allocate(Class<T> c) {
        try { return (T) UNSAFE.allocateInstance(c); } catch (InstantiationException e) { throw new RuntimeException(e); }
    }

    private static int intProp(String k, int d) { try { return Integer.parseInt(System.getProperty(k, "" + d)); } catch (Exception e) { return d; } }
    private static float floatProp(String k, float d) { try { return Float.parseFloat(System.getProperty(k, "" + d)); } catch (Exception e) { return d; } }

    // ---------------------------------------------------------------- android.os.Build

    /**
     * AndroidCompat initialises every android.os.Build / Build.VERSION string to null; extensions use them
     * for user agents and fingerprints (MangaTek null-checks Build.FINGERPRINT). Fill a consistent generic
     * Android 14 / Pixel 8 identity, only where the value is still null. Call after Koin is up.
     */
    public static void initBuild() {
        setIfNull(android.os.Build.class, new Object[][]{
            {"MANUFACTURER", "Google"}, {"BRAND", "google"}, {"MODEL", "Pixel 8"}, {"DEVICE", "shiba"},
            {"PRODUCT", "shiba"}, {"HARDWARE", "shiba"}, {"BOARD", "shiba"}, {"ID", "AP2A.240805.005"},
            {"DISPLAY", "AP2A.240805.005"}, {"FINGERPRINT", "google/shiba/shiba:14/AP2A.240805.005/12025142:user/release-keys"},
            {"TAGS", "release-keys"}, {"TYPE", "user"}, {"USER", "android-build"}, {"HOST", "abfarm-release"},
            {"BOOTLOADER", "ripcurrent-14.5-11878137"}, {"RADIO", "unknown"}, {"SERIAL", "unknown"},
            {"CPU_ABI", "arm64-v8a"}, {"CPU_ABI2", ""},
            {"SUPPORTED_ABIS", new String[]{"arm64-v8a"}}, {"SUPPORTED_64_BIT_ABIS", new String[]{"arm64-v8a"}},
            {"SUPPORTED_32_BIT_ABIS", new String[0]},
        });
        setIfNull(android.os.Build.VERSION.class, new Object[][]{
            {"RELEASE", "14"}, {"SDK", "34"}, {"CODENAME", "REL"}, {"INCREMENTAL", "12025142"},
            {"BASE_OS", ""}, {"SECURITY_PATCH", "2024-08-05"}, {"RELEASE_OR_CODENAME", "14"},
        });
    }

    private static void setIfNull(Class<?> c, Object[][] values) {
        // Run the class's static initialiser first, or it would overwrite our values with null later.
        try { Class.forName(c.getName(), true, c.getClassLoader()); } catch (Throwable t) {
            System.err.println("AndroidShims.initBuild: cannot initialise " + c.getName() + ": " + t);
            return;
        }
        for (Object[] kv : values) {
            try {
                Field f = c.getField((String) kv[0]);
                Object base = UNSAFE.staticFieldBase(f);
                long off = UNSAFE.staticFieldOffset(f);
                if (UNSAFE.getObject(base, off) == null) UNSAFE.putObject(base, off, kv[1]);
            } catch (NoSuchFieldException ignored) {
            } catch (Throwable t) {
                System.err.println("AndroidShims.initBuild " + c.getSimpleName() + "." + kv[0] + ": " + t);
            }
        }
    }

    // ---------------------------------------------------------------- Resources

    private static volatile Resources system;
    private static volatile DisplayMetrics metrics;
    private static volatile Configuration configuration;

    public static Resources Resources_getSystem() {
        if (system == null) {
            synchronized (AndroidShims.class) { if (system == null) system = allocate(Resources.class); }
        }
        return system;
    }

    public static DisplayMetrics Resources_getDisplayMetrics(Resources self) {
        if (metrics == null) {
            DisplayMetrics m = allocate(DisplayMetrics.class);
            float scale = floatProp("manako.screen.scale", 3f);
            m.widthPixels = intProp("manako.screen.width", 1320);
            m.heightPixels = intProp("manako.screen.height", 2868);
            m.density = scale;
            m.scaledDensity = scale;
            m.densityDpi = Math.round(160 * scale);
            m.xdpi = m.ydpi = floatProp("manako.screen.ppi", 460f);
            metrics = m;
        }
        return metrics;
    }

    public static Configuration Resources_getConfiguration(Resources self) {
        if (configuration == null) {
            Configuration c = allocate(Configuration.class);
            DisplayMetrics m = Resources_getDisplayMetrics(self);
            c.densityDpi = m.densityDpi;
            c.screenWidthDp = Math.round(m.widthPixels / m.density);
            c.screenHeightDp = Math.round(m.heightPixels / m.density);
            c.smallestScreenWidthDp = Math.min(c.screenWidthDp, c.screenHeightDp);
            c.orientation = Configuration.ORIENTATION_PORTRAIT;
            c.fontScale = 1f;
            c.locale = Locale.getDefault();
            configuration = c;
        }
        return configuration;
    }

    // ---------------------------------------------------------------- Context.getSystemService(Class)

    private static volatile ActivityManager activityManager;

    /** Same as Context.getSystemService(Class) (name lookup) plus ActivityManager, which AndroidCompat lacks. */
    public static Object Context_getSystemService(Context self, Class<?> cls) {
        if (cls == ActivityManager.class) {
            if (activityManager == null) activityManager = allocate(ActivityManager.class);
            return activityManager;
        }
        String name = self.getSystemServiceName(cls);
        return name == null ? null : self.getSystemService(name);
    }

    // ---------------------------------------------------------------- ActivityManager

    public static void ActivityManager_getMemoryInfo(ActivityManager self, ActivityManager.MemoryInfo out) {
        long total = Runtime.getRuntime().maxMemory();
        try {
            java.lang.management.OperatingSystemMXBean os = java.lang.management.ManagementFactory.getOperatingSystemMXBean();
            if (os instanceof com.sun.management.OperatingSystemMXBean sun) {
                total = sun.getTotalMemorySize();
                out.availMem = sun.getFreeMemorySize();
            }
        } catch (Throwable ignored) {}
        out.totalMem = total;
        if (out.availMem == 0) out.availMem = total / 2;
        out.threshold = total / 10;
        out.lowMemory = false;
    }

    public static boolean ActivityManager_isLowRamDevice(ActivityManager self) { return false; }
}

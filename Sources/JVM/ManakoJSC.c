// JavaScriptCore-backed natives for the app.cash.quickjs.QuickJs override (JavaBridge/src/app/cash/quickjs).
// Mihon extensions call QuickJs / JavaScriptEngine to run site JavaScript; on iOS we hand that to JSC.
//
// iOS: ManakoJVM.m calls ManakoRegisterJSCNatives(env) after JNI_CreateJavaVM.
// macOS test build: compile with -DMANAKO_JSC_DYLIB to get a JNI_OnLoad that registers the same natives.
#include <TargetConditionals.h>
#if !TARGET_OS_SIMULATOR
#include <jni.h>
#include <JavaScriptCore/JavaScriptCore.h>
#include <stdlib.h>
#include <string.h>

static jlong qjs_create(JNIEnv *env, jclass cls) {
    (void)env; (void)cls;
    return (jlong)(intptr_t)JSGlobalContextCreate(NULL);
}

static void qjs_release(JNIEnv *env, jclass cls, jlong h) {
    (void)env; (void)cls;
    if (h) JSGlobalContextRelease((JSGlobalContextRef)(intptr_t)h);
}

/// Builds a Java string "<tag>:" + JS string (UTF-16 throughout, no lossy conversions).
static jstring tagged(JNIEnv *env, char tag, JSStringRef s) {
    size_t n = s ? JSStringGetLength(s) : 0;
    jchar *buf = (jchar *)malloc((n + 2) * sizeof(jchar));
    buf[0] = (jchar)tag; buf[1] = ':';
    if (n) memcpy(buf + 2, JSStringGetCharactersPtr(s), n * sizeof(jchar));
    jstring out = (*env)->NewString(env, buf, (jsize)(n + 2));
    free(buf);
    return out;
}

static jstring tagged_c(JNIEnv *env, const char *s) { return (*env)->NewStringUTF(env, s); }

static jstring qjs_eval(JNIEnv *env, jclass cls, jlong h, jstring script) {
    (void)cls;
    JSGlobalContextRef ctx = (JSGlobalContextRef)(intptr_t)h;
    if (!ctx || !script) return tagged_c(env, "e:no context");

    const jchar *chars = (*env)->GetStringChars(env, script, NULL);
    jsize len = (*env)->GetStringLength(env, script);
    JSStringRef src = JSStringCreateWithCharacters((const JSChar *)chars, (size_t)len);
    (*env)->ReleaseStringChars(env, script, chars);

    JSValueRef exc = NULL;
    JSValueRef v = JSEvaluateScript(ctx, src, NULL, NULL, 1, &exc);
    JSStringRelease(src);

    if (exc) {
        JSStringRef m = JSValueToStringCopy(ctx, exc, NULL);
        jstring out = tagged(env, 'e', m);
        if (m) JSStringRelease(m);
        return out;
    }

    switch (JSValueGetType(ctx, v)) {
        case kJSTypeBoolean:
            return tagged_c(env, JSValueToBoolean(ctx, v) ? "b:1" : "b:0");
        case kJSTypeNumber: {
            char num[64];
            snprintf(num, sizeof num, "n:%.17g", JSValueToNumber(ctx, v, NULL));
            return tagged_c(env, num);
        }
        case kJSTypeString: {
            JSStringRef s = JSValueToStringCopy(ctx, v, NULL);
            jstring out = tagged(env, 's', s);
            JSStringRelease(s);
            return out;
        }
        case kJSTypeObject: {
            JSValueRef jexc = NULL;
            JSStringRef json = JSValueCreateJSONString(ctx, v, 0, &jexc);
            if (!json) {   // functions, cyclic objects… fall back to String(v)
                JSStringRef s = JSValueToStringCopy(ctx, v, NULL);
                jstring out = tagged(env, 's', s);
                if (s) JSStringRelease(s);
                return out;
            }
            jstring out = tagged(env, JSValueIsArray(ctx, v) ? 'a' : 'o', json);
            JSStringRelease(json);
            return out;
        }
        default:
            return tagged_c(env, "u:");
    }
}

static JNINativeMethod kMethods[] = {
    {"nativeCreate", "()J", (void *)qjs_create},
    {"nativeEvaluate", "(JLjava/lang/String;)Ljava/lang/String;", (void *)qjs_eval},
    {"nativeRelease", "(J)V", (void *)qjs_release},
};

/// Registers the natives on app.cash.quickjs.QuickJs. Returns 0 on success.
int ManakoRegisterJSCNatives(JNIEnv *env) {
    jclass c = (*env)->FindClass(env, "app/cash/quickjs/QuickJs");
    if (!c) { (*env)->ExceptionClear(env); return -1; }
    int rc = (*env)->RegisterNatives(env, c, kMethods, sizeof kMethods / sizeof kMethods[0]);
    if (rc != 0) (*env)->ExceptionClear(env);
    return rc;
}

#ifdef MANAKO_JSC_DYLIB
JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *reserved) {
    (void)reserved;
    JNIEnv *env;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_8) != JNI_OK) return JNI_ERR;
    return ManakoRegisterJSCNatives(env) == 0 ? JNI_VERSION_1_8 : JNI_ERR;
}
#endif
#endif

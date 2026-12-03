#import "ManakoJVM.h"
#import <TargetConditionals.h>

#if !TARGET_OS_SIMULATOR
#include <jni.h>
extern int ManakoRegisterJSCNatives(JNIEnv *env);   // ManakoJSC.c
#endif
#import <UIKit/UIKit.h>

/*
 Requirements learned in the M0/M1b spikes (see spikes/M0-results.md):
  - Runtime must sit at <App>.app/lib (static HotSpot on iOS derives java.home from the binary's dir).
  - ENABLE_DEBUG_DYLIB = NO: HotSpot resolves JNI symbols with dlopen(NULL, RTLD_FIRST).
  - java.io.tmpdir / user.home must point inside the sandbox.
  - Zero interpreter: give Java threads big stacks.
*/

@implementation ManakoJVM {
    NSThread *_thread;
    NSCondition *_cond;
    NSMutableArray<dispatch_block_t> *_queue;
    BOOL _running;
    BOOL _starting;
    NSString *_startError;
    NSMutableArray *_startWaiters;
    NSString *_screenArgs;   // captured on the main thread (UIScreen is main-thread only)
#if !TARGET_OS_SIMULATOR
    JavaVM *_vm;
    JNIEnv *_env;
    jclass _bridge;
    jmethodID _call;
    jmethodID _callBytes;
#endif
}

+ (instancetype)shared {
    static ManakoJVM *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [ManakoJVM new]; });
    return s;
}

+ (BOOL)isAvailable {
#if TARGET_OS_SIMULATOR
    return NO;
#else
    return YES;
#endif
}

- (instancetype)init {
    if ((self = [super init])) {
        _cond = [NSCondition new];
        _queue = [NSMutableArray new];
        _startWaiters = [NSMutableArray new];
    }
    return self;
}

- (BOOL)isRunning { return _running; }

#pragma mark - Worker thread

/// Worker pool: extension calls block on network I/O inside the JVM (runBlocking), so one thread made every
/// request wait for the previous one (library refresh ≈ 1.8 s × titles). Each worker has a big native stack (Zero
/// interpreter) and its own JNIEnv; the first one boots the VM, the others attach to it.
static const int kWorkers = 4;
#if !TARGET_OS_SIMULATOR
static __thread JNIEnv *tEnv;
#endif

- (void)ensureThread {
    @synchronized (self) {
        if (_thread) return;
        for (int i = 0; i < kWorkers; i++) {
            NSThread *t = [[NSThread alloc] initWithTarget:self selector:@selector(threadMain) object:nil];
            t.name = [NSString stringWithFormat:@"ManakoJVM-%d", i];
            t.stackSize = 16 * 1024 * 1024;
            t.qualityOfService = NSQualityOfServiceUserInitiated;
            [t start];
            if (i == 0) _thread = t;
        }
    }
}

- (void)threadMain {
    for (;;) {
        dispatch_block_t work;
        [_cond lock];
        while (_queue.count == 0) [_cond wait];
        work = _queue.firstObject;
        [_queue removeObjectAtIndex:0];
        [_cond unlock];
#if !TARGET_OS_SIMULATOR
        if (!tEnv && _vm) {   // VM booted by another worker: attach this thread
            JavaVMAttachArgs aa = {.version = JNI_VERSION_21, .name = (char *)NSThread.currentThread.name.UTF8String, .group = NULL};
            (*_vm)->AttachCurrentThread(_vm, (void **)&tEnv, &aa);
        }
#endif
        @autoreleasepool { work(); }
    }
}

- (void)enqueue:(dispatch_block_t)block {
    [self ensureThread];
    [_cond lock];
    [_queue addObject:[block copy]];
    [_cond signal];
    [_cond unlock];
}

#pragma mark - Boot

- (void)startWithCompletion:(void (^)(NSString *_Nullable))completion {
    @synchronized (self) {
        if (_running) { completion(nil); return; }
        if (_startError) { completion(_startError); return; }
        [_startWaiters addObject:[completion copy]];
        if (_starting) return;
        _starting = YES;
    }
    void (^capture)(void) = ^{
        UIScreen *s = UIScreen.mainScreen;
        CGSize px = s.nativeBounds.size;
        self->_screenArgs = [NSString stringWithFormat:@"%d|%d|%g", (int)MIN(px.width, px.height), (int)MAX(px.width, px.height), s.nativeScale];
    };
    if (NSThread.isMainThread) capture(); else dispatch_sync(dispatch_get_main_queue(), capture);
    [self enqueue:^{
        NSString *err = [self bootOnWorker];
        NSArray *waiters;
        @synchronized (self) {
            self->_starting = NO;
            if (err) self->_startError = err; else self->_running = YES;
            waiters = [self->_startWaiters copy];
            [self->_startWaiters removeAllObjects];
        }
        for (void (^w)(NSString *) in waiters) w(err);
    }];
}

- (NSString *)bootOnWorker {
#if TARGET_OS_SIMULATOR
    return @"The Mihon extension runtime is only available on a real device.";
#else
    NSString *res = NSBundle.mainBundle.resourcePath;
    NSString *javaDir = [res stringByAppendingPathComponent:@"java"];
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)[0];
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0];
    NSString *cp = [NSString stringWithFormat:@"-Djava.class.path=%@:%@/suwayomi-ext-runtime.jar", javaDir, javaDir];
    NSString *tmp = [@"-Djava.io.tmpdir=" stringByAppendingString:NSTemporaryDirectory()];
    NSString *home = [@"-Duser.home=" stringByAppendingString:support];
    (void)docs;
    NSArray *scr = [_screenArgs ?: @"1320|2868|3" componentsSeparatedByString:@"|"];
    NSString *sw = [@"-Dmanako.screen.width=" stringByAppendingString:scr[0]];
    NSString *sh = [@"-Dmanako.screen.height=" stringByAppendingString:scr[1]];
    NSString *ss = [@"-Dmanako.screen.scale=" stringByAppendingString:scr[2]];
    JavaVMOption opts[] = {
        {.optionString = (char *)sw.UTF8String},
        {.optionString = (char *)sh.UTF8String},
        {.optionString = (char *)ss.UTF8String},
        {.optionString = (char *)cp.UTF8String},
        {.optionString = (char *)tmp.UTF8String},
        {.optionString = (char *)home.UTF8String},
        {.optionString = "-Xmx1g"},
        {.optionString = "-Xss4m"},
        {.optionString = "-XX:+UseSerialGC"},
        {.optionString = "-Xshare:off"},
        {.optionString = "-Xlog:disable"},
        {.optionString = "-Xlog:all=warning:stdout"},
        {.optionString = "-Dfile.encoding=UTF-8"},
    };
    JavaVMInitArgs args = {.version = JNI_VERSION_21, .nOptions = sizeof(opts) / sizeof(opts[0]), .options = opts, .ignoreUnrecognized = JNI_TRUE};
    jint rc = JNI_CreateJavaVM(&_vm, (void **)&_env, &args);
    tEnv = _env;
    if (rc != JNI_OK) return [NSString stringWithFormat:@"JNI_CreateJavaVM failed (%d)", rc];

    jclass local = (*_env)->FindClass(_env, "ManakoBridge");
    if (!local) { (*_env)->ExceptionDescribe(_env); (*_env)->ExceptionClear(_env); return @"ManakoBridge class not found"; }
    _bridge = (*_env)->NewGlobalRef(_env, local);
    _call = (*_env)->GetStaticMethodID(_env, _bridge, "call", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;");
    _callBytes = (*_env)->GetStaticMethodID(_env, _bridge, "callBytes", "(Ljava/lang/String;Ljava/lang/String;)[B");
    if (!_call || !_callBytes) return @"ManakoBridge methods not found";

    // QuickJs / JavaScriptEngine → JavaScriptCore (app.cash.quickjs.QuickJs override's natives).
    if (ManakoRegisterJSCNatives(_env) != 0) NSLog(@"ManakoJVM: JavaScriptCore natives not registered");

    NSString *root = [support stringByAppendingPathComponent:@"mihon"];
    NSString *initJSON = [NSString stringWithFormat:@"{\"root\":\"%@\"}", root];
    NSString *r = [self callOnWorker:@"init" json:initJSON];
    if (!r || ![r containsString:@"\"ok\":true"]) return [NSString stringWithFormat:@"Bridge init failed: %@", r];
    return nil;
#endif
}

#pragma mark - Calls

#if !TARGET_OS_SIMULATOR
/// Strings cross JNI as UTF-16. NewStringUTF / GetStringUTFChars use *modified* UTF-8, where emoji and other
/// characters outside the BMP become surrogate pairs — invalid UTF-8, so NSString came back nil ("No response from
/// the extension runtime" on titles whose chapter names have emoji).
static jstring MKNewJString(JNIEnv *env, NSString *s) {
    NSUInteger n = s.length;
    unichar *buf = malloc(MAX(n, 1) * sizeof(unichar));
    [s getCharacters:buf range:NSMakeRange(0, n)];
    jstring j = (*env)->NewString(env, (const jchar *)buf, (jsize)n);
    free(buf);
    return j;
}

static NSString *MKFromJString(JNIEnv *env, jstring j) {
    jsize n = (*env)->GetStringLength(env, j);
    const jchar *c = (*env)->GetStringChars(env, j, NULL);
    NSString *s = [NSString stringWithCharacters:(const unichar *)c length:(NSUInteger)n];
    (*env)->ReleaseStringChars(env, j, c);
    return s;
}
- (NSString *)callOnWorker:(NSString *)op json:(NSString *)json {
    JNIEnv *env = tEnv ?: _env;
    (*env)->PushLocalFrame(env, 16);
    jstring jop = MKNewJString(env, op);
    jstring jjs = MKNewJString(env, json);
    jstring res = (jstring)(*env)->CallStaticObjectMethod(env, _bridge, _call, jop, jjs);
    NSString *out = nil;
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionDescribe(env); (*env)->ExceptionClear(env);
        out = @"{\"ok\":false,\"error\":\"uncaught Java exception\"}";
    } else if (res) {
        out = MKFromJString(env, res);
    }
    (*env)->PopLocalFrame(env, NULL);
    return out;
}
#endif

- (void)call:(NSString *)op json:(NSString *)json completion:(void (^)(NSString *_Nullable))completion {
#if TARGET_OS_SIMULATOR
    completion(nil);
#else
    if (!_running) { completion(nil); return; }
    [self enqueue:^{ completion([self callOnWorker:op json:json]); }];
#endif
}

- (void)callBytes:(NSString *)op json:(NSString *)json completion:(void (^)(NSData *_Nullable))completion {
#if TARGET_OS_SIMULATOR
    completion(nil);
#else
    if (!_running) { completion(nil); return; }
    [self enqueue:^{
        JNIEnv *env = tEnv ?: self->_env;
        (*env)->PushLocalFrame(env, 16);
        jstring jop = MKNewJString(env, op);
        jstring jjs = MKNewJString(env, json);
        jbyteArray arr = (jbyteArray)(*env)->CallStaticObjectMethod(env, self->_bridge, self->_callBytes, jop, jjs);
        NSData *data = nil;
        if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionDescribe(env); (*env)->ExceptionClear(env); }
        else if (arr) {
            jsize n = (*env)->GetArrayLength(env, arr);
            NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)n];
            (*env)->GetByteArrayRegion(env, arr, 0, n, (jbyte *)d.mutableBytes);
            data = d;
        }
        (*env)->PopLocalFrame(env, NULL);
        completion(data);
    }];
#endif
}

@end

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Owns the embedded OpenJDK (Zero interpreter) and runs every JNI call on one dedicated
/// thread with a large stack. All Java work goes through `ManakoBridge.call/callBytes`.
@interface ManakoJVM : NSObject

+ (instancetype)shared;

/// YES on device builds that link the JVM; NO in the Simulator.
@property (class, readonly) BOOL isAvailable;
@property (readonly) BOOL isRunning;

/// Boots the JVM (idempotent). `error` is nil on success.
- (void)startWithCompletion:(void (^)(NSString *_Nullable error))completion;

/// `ManakoBridge.call(op, json)` → JSON string (nil only if the JVM isn't running).
- (void)call:(NSString *)op json:(NSString *)json completion:(void (^)(NSString *_Nullable result))completion;

/// `ManakoBridge.callBytes(op, json)` → raw bytes or nil.
- (void)callBytes:(NSString *)op json:(NSString *)json completion:(void (^)(NSData *_Nullable data))completion;

@end

NS_ASSUME_NONNULL_END

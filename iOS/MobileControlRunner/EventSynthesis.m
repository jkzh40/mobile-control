#import "EventSynthesis.h"

#import <XCTest/XCTest.h>
#import <objc/message.h>
#import <objc/runtime.h>

// The private interfaces, as XCUIAutomation.framework declares them.
@protocol MCPointerEventPath <NSObject>
- (instancetype)initForTouchAtPoint:(CGPoint)point offset:(double)offset;
- (void)moveToPoint:(CGPoint)point atOffset:(double)offset;
- (void)liftUpAtOffset:(double)offset;
@end

@protocol MCSynthesizedEventRecord <NSObject>
- (instancetype)initWithName:(NSString *)name interfaceOrientation:(NSInteger)orientation;
- (void)addPointerEventPath:(id<MCPointerEventPath>)path;
- (BOOL)synthesizeWithError:(NSError **)error;
@end

static NSString *const MCErrorDomain = @"MobileControlEventSynthesis";

static BOOL MCFail(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:MCErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey : message}];
    return NO;
}

@implementation MCTouchSample

- (instancetype)initWithPoint:(CGPoint)point offset:(NSTimeInterval)offset {
    if ((self = [super init])) {
        _point = point;
        _offset = offset;
    }
    return self;
}

@end

@implementation MCEventSynthesis

+ (nullable NSNumber *)interfaceOrientationOfApplication:(XCUIApplication *)application error:(NSError **)error {
    SEL orientationSelector = NSSelectorFromString(@"interfaceOrientation");
    if (![application respondsToSelector:orientationSelector]) {
        MCFail(error, @"this Xcode's XCUIAutomation lacks -[XCUIApplication interfaceOrientation]");
        return nil;
    }
    return @(((NSInteger(*)(id, SEL))objc_msgSend)(application, orientationSelector));
}

+ (nullable NSNumber *)processIdentifierOfApplication:(XCUIApplication *)application error:(NSError **)error {
    SEL selector = NSSelectorFromString(@"processID");
    if (![application respondsToSelector:selector]) {
        MCFail(error, @"this Xcode's XCUIAutomation lacks -[XCUIApplication processID]");
        return nil;
    }
    return @(((int (*)(id, SEL))objc_msgSend)(application, selector));
}

+ (BOOL)synthesizeTouchPaths:(NSArray<NSArray<MCTouchSample *> *> *)paths
                        name:(NSString *)name
        interfaceOrientation:(NSInteger)orientation
                       error:(NSError **)error {
    Class pathClass = NSClassFromString(@"XCPointerEventPath");
    Class recordClass = NSClassFromString(@"XCSynthesizedEventRecord");
    if (!pathClass || !recordClass) {
        return MCFail(error, @"this Xcode's XCUIAutomation lacks XCPointerEventPath or XCSynthesizedEventRecord");
    }
    id<MCSynthesizedEventRecord> record = [(id<MCSynthesizedEventRecord>)[recordClass alloc] initWithName:name
                                                                                   interfaceOrientation:orientation];
    for (NSArray<MCTouchSample *> *samples in paths) {
        if (samples.count < 2) return MCFail(error, @"a touch path needs at least a press and a lift sample");
        MCTouchSample *first = samples.firstObject;
        id<MCPointerEventPath> path = [(id<MCPointerEventPath>)[pathClass alloc] initForTouchAtPoint:first.point
                                                                                               offset:first.offset];
        for (NSUInteger i = 1; i < samples.count; ++i) {
            if (samples[i].offset < samples[i - 1].offset) {
                return MCFail(error, @"a touch path's offsets must not decrease");
            }
            [path moveToPoint:samples[i].point atOffset:samples[i].offset];
        }
        [path liftUpAtOffset:samples.lastObject.offset];
        [record addPointerEventPath:path];
    }
    return [record synthesizeWithError:error];
}

+ (BOOL)setIdleWaitsEnabled:(BOOL)enabled error:(NSError **)error {
    static NSMutableDictionary<NSString *, NSValue *> *originals;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        originals = [NSMutableDictionary dictionary];
    });
    Class process = NSClassFromString(@"XCUIApplicationProcess");
    if (!process) return MCFail(error, @"this Xcode's XCUIAutomation lacks XCUIApplicationProcess");
    // Both return void in Xcode 26. The checks stop a changed signature from
    // getting a block of the wrong shape.
    struct {
        NSString *selector;
        id block;
    } waits[] = {
        {@"waitForQuiescenceIncludingAnimationsIdle:isPreEvent:",
         ^(__unused id me, __unused BOOL idle, __unused BOOL pre){
         }},
        {@"waitForQuiescenceIncludingAnimationsIdle:usingActivity:isPreEvent:",
         ^(__unused id me, __unused BOOL idle, __unused id activity, __unused BOOL pre){
         }},
    };
    for (size_t i = 0; i < sizeof(waits) / sizeof(waits[0]); ++i) {
        SEL selector = NSSelectorFromString(waits[i].selector);
        Method method = class_getInstanceMethod(process, selector);
        if (!method) return MCFail(error, [NSString stringWithFormat:@"XCUIApplicationProcess lacks %@", waits[i].selector]);
        char returnType[8] = {0};
        method_getReturnType(method, returnType, sizeof(returnType));
        NSUInteger expectedArguments = [waits[i].selector componentsSeparatedByString:@":"].count - 1 + 2;
        if (returnType[0] != 'v' || method_getNumberOfArguments(method) != expectedArguments) {
            return MCFail(error, [NSString stringWithFormat:@"%@ changed its signature", waits[i].selector]);
        }
        NSValue *original = originals[waits[i].selector];
        if (enabled) {
            if (original) method_setImplementation(method, (IMP)original.pointerValue);
            [originals removeObjectForKey:waits[i].selector];
        } else if (!original) {
            IMP replaced = method_setImplementation(method, imp_implementationWithBlock(waits[i].block));
            originals[waits[i].selector] = [NSValue valueWithPointer:(const void *)replaced];
        }
    }
    return YES;
}

@end

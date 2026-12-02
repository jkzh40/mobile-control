#import "EventSynthesis.h"

#import <XCTest/XCTest.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

// The private interfaces, as XCUIAutomation.framework declares them.
@protocol MCPointerEventPath <NSObject>
- (instancetype)initForTouchAtPoint:(CGPoint)point offset:(double)offset;
- (void)moveToPoint:(CGPoint)point atOffset:(double)offset;
- (void)liftUpAtOffset:(double)offset;
- (instancetype)initForTextInput;
- (void)typeText:(NSString *)text atOffset:(double)offset typingSpeed:(NSUInteger)speed shouldRedact:(BOOL)redact;
@end

@protocol MCSynthesizedEventRecord <NSObject>
- (instancetype)initWithName:(NSString *)name interfaceOrientation:(NSInteger)orientation;
- (void)addPointerEventPath:(id<MCPointerEventPath>)path;
- (BOOL)synthesizeWithError:(NSError **)error;
@end

@protocol MCApplicationProcess <NSObject>
- (void)waitForQuiescenceIncludingAnimationsIdle:(BOOL)animationsIdle isPreEvent:(BOOL)preEvent;
@end

@protocol MCImageEncoding <NSObject>
- (instancetype)initWithUniformTypeIdentifier:(NSString *)uti compressionQuality:(double)quality;
@end

@protocol MCScreenshotRequest <NSObject>
- (instancetype)initWithScreenID:(long long)screenID rect:(CGRect)rect encoding:(id)encoding;
@end

// XCTRunnerDaemonSession's screenshot and device state interfaces, which
// check the daemon's capabilities before they ask it.
@protocol MCDaemonSession <NSObject>
- (void)requestScreenshotWithRequest:(id)request withReply:(void (^)(id image, NSError *error))reply;
- (void)getInterfaceOrientationWithReply:(void (^)(long long orientation, NSError *error))reply;
@end

@protocol MCImage <NSObject>
@property(readonly) NSData *data;
@end

static NSString *const MCErrorDomain = @"MobileControlEventSynthesis";

static BOOL MCFail(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:MCErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey : message}];
    return NO;
}

@interface MCDroppedDebugLog : NSObject
- (void)logDebugMessage:(NSString *)message;
@end

@implementation MCDroppedDebugLog
- (void)logDebugMessage:(__unused NSString *)message {
}
@end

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

+ (nullable NSArray<NSNumber *> *)activeProcessIdentifiersWithError:(NSError **)error {
    SEL interfaceSelector = NSSelectorFromString(@"accessibilityInterface");
    XCUIDevice *device = XCUIDevice.sharedDevice;
    if (![device respondsToSelector:interfaceSelector]) {
        MCFail(error, @"this Xcode's XCUIAutomation lacks -[XCUIDevice accessibilityInterface]");
        return nil;
    }
    id interface = ((id(*)(id, SEL))objc_msgSend)(device, interfaceSelector);
    SEL applicationsSelector = NSSelectorFromString(@"activeApplications");
    if (![interface respondsToSelector:applicationsSelector]) {
        MCFail(error, @"this Xcode's accessibility interface lacks activeApplications");
        return nil;
    }
    NSArray *applications = ((id(*)(id, SEL))objc_msgSend)(interface, applicationsSelector);
    SEL pidSelector = NSSelectorFromString(@"processIdentifier");
    NSMutableArray<NSNumber *> *identifiers = [NSMutableArray array];
    for (id application in applications) {
        if (![application respondsToSelector:pidSelector]) {
            MCFail(error, @"an active application lacks processIdentifier");
            return nil;
        }
        [identifiers addObject:@(((int (*)(id, SEL))objc_msgSend)(application, pidSelector))];
    }
    return identifiers;
}

// Two rects that differ only in x. Their transforms give a quarter-turn
// rotation, its scale and its offset.
static const CGRect MCProbes[2] = {{{100, 100}, {10, 20}}, {{200, 100}, {10, 20}}};

static BOOL MCCanPlaceFrames(XCUIApplication *application) {
    Class snapshotClass = NSClassFromString(@"XCElementSnapshot");
    for (NSString *name in @[
             @"setDataSource:", @"setApplication:", @"setFrame:", @"windowContextID", @"displayID",
             @"interfaceOrientation",
             @"hostingAndOrientationTransformedRect:error:", @"userOrientationTransformedEventSynthesisRect:error:"
         ]) {
        if (![snapshotClass instancesRespondToSelector:NSSelectorFromString(name)]) return NO;
    }
    return [application respondsToSelector:NSSelectorFromString(@"currentProcess")];
}

// rect through XCTest's two frame steps: from node's window context to the
// screen, then to the app's interface orientation. NO when the first step
// fails, for one when the window closed after the snapshot. XCTest then
// keeps the frame the snapshot gave.
static BOOL MCTransformRect(id node, CGRect rect, CGRect *transformed) {
    SEL rectSelector = NSSelectorFromString(@"rect");
    id screen = ((id(*)(id, SEL, CGRect, NSError **))objc_msgSend)(
        node, NSSelectorFromString(@"hostingAndOrientationTransformedRect:error:"), rect, NULL);
    if (!screen) return NO;
    CGRect onScreen = ((CGRect(*)(id, SEL))objc_msgSend)(screen, rectSelector);
    id oriented = ((id(*)(id, SEL, CGRect, NSError **))objc_msgSend)(
        node, NSSelectorFromString(@"userOrientationTransformedEventSynthesisRect:error:"), onScreen, NULL);
    *transformed = oriented ? ((CGRect(*)(id, SEL))objc_msgSend)(oriented, rectSelector) : onScreen;
    return YES;
}

// CGRectApplyAffineTransform leaves an empty rect's size unturned.
static CGRect MCApply(CGRect rect, CGAffineTransform transform) {
    CGPoint a = CGPointApplyAffineTransform(rect.origin, transform);
    CGPoint b = CGPointApplyAffineTransform(CGPointMake(CGRectGetMaxX(rect), CGRectGetMaxY(rect)), transform);
    return CGRectMake(MIN(a.x, b.x), MIN(a.y, b.y), fabs(b.x - a.x), fabs(b.y - a.y));
}

static BOOL MCNear(CGRect a, CGRect b) {
    return fabs(a.origin.x - b.origin.x) < 0.01 && fabs(a.origin.y - b.origin.y) < 0.01 &&
           fabs(a.size.width - b.size.width) < 0.01 && fabs(a.size.height - b.size.height) < 0.01;
}

// The transform XCTest applies to the frames of node's window context. It
// probes the context with an AX request per probe.
static BOOL MCContextTransform(id node, id process, CGAffineTransform *transform, NSError **error) {
    SEL dataSourceSelector = NSSelectorFromString(@"setDataSource:");
    ((void (*)(id, SEL, id))objc_msgSend)(node, dataSourceSelector, process);
    // A probe that stays put means the identity: a window context does not
    // turn half a turn about the probe's centre.
    CGRect first = MCProbes[0], second = MCProbes[1];
    BOOL turned = MCTransformRect(node, MCProbes[0], &first) && !MCNear(first, MCProbes[0]) &&
                  MCTransformRect(node, MCProbes[1], &second);
    ((void (*)(id, SEL, id))objc_msgSend)(node, dataSourceSelector, nil);
    if (!turned) {
        *transform = CGAffineTransformIdentity;
        return YES;
    }
    CGFloat dx = MCProbes[1].origin.x - MCProbes[0].origin.x;
    CGFloat a = (CGRectGetMidX(second) - CGRectGetMidX(first)) / dx;
    CGFloat b = (CGRectGetMidY(second) - CGRectGetMidY(first)) / dx;
    CGAffineTransform m = CGAffineTransformMake(a, b, -b, a, 0, 0);
    CGPoint centre = CGPointApplyAffineTransform(CGPointMake(CGRectGetMidX(MCProbes[0]), CGRectGetMidY(MCProbes[0])), m);
    m.tx = CGRectGetMidX(first) - centre.x;
    m.ty = CGRectGetMidY(first) - centre.y;
    if (fabs(a * b) > 0.0001 || !MCNear(MCApply(MCProbes[0], m), first)) {
        unsigned long long context =
            ((unsigned long long (*)(id, SEL))objc_msgSend)(node, NSSelectorFromString(@"windowContextID"));
        return MCFail(error, [NSString stringWithFormat:@"XCTest's frame transform of window context %llu is not "
                                                        @"a quarter-turn rotation: %@ became %@",
                                                        context, NSStringFromCGRect(MCProbes[0]),
                                                        NSStringFromCGRect(first)]);
    }
    *transform = m;
    return YES;
}

// Puts each frame of the snapshot in the app's interface orientation, as
// XCTest's queries report it. The snapshot gives each frame in its window
// context's layout. XCTest's queries transform each frame on its first read,
// with an AX request per element. This transforms one window context at a
// time instead. Without it, SpringBoard's frames in landscape stay in the
// panel's portrait layout.
static BOOL MCPlaceFrames(id root, XCUIApplication *application, NSError **error) {
    NSMutableArray *nodes = [NSMutableArray arrayWithObject:root];
    for (NSUInteger i = 0; i < nodes.count; ++i) [nodes addObjectsFromArray:[nodes[i] children]];
    // Read before the probes set a data source, which makes a read transform the frame.
    NSMutableArray<NSValue *> *frames = [NSMutableArray arrayWithCapacity:nodes.count];
    for (id node in nodes) [frames addObject:[NSValue valueWithCGRect:[node frame]]];
    // The second frame step reads the root's interface orientation, which
    // the root loads from the app through a data source, once.
    id process = ((id(*)(id, SEL))objc_msgSend)(application, NSSelectorFromString(@"currentProcess"));
    SEL dataSourceSelector = NSSelectorFromString(@"setDataSource:");
    ((void (*)(id, SEL, id))objc_msgSend)(root, NSSelectorFromString(@"setApplication:"), application);
    ((void (*)(id, SEL, id))objc_msgSend)(root, dataSourceSelector, process);
    ((long long (*)(id, SEL))objc_msgSend)(root, NSSelectorFromString(@"interfaceOrientation"));
    ((void (*)(id, SEL, id))objc_msgSend)(root, dataSourceSelector, nil);
    SEL contextSelector = NSSelectorFromString(@"windowContextID");
    SEL displaySelector = NSSelectorFromString(@"displayID");
    SEL frameSelector = NSSelectorFromString(@"setFrame:");
    NSMutableDictionary<NSArray *, NSValue *> *transforms = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < nodes.count; ++i) {
        id node = nodes[i];
        unsigned long long context = ((unsigned long long (*)(id, SEL))objc_msgSend)(node, contextSelector);
        unsigned long long display = ((unsigned long long (*)(id, SEL))objc_msgSend)(node, displaySelector);
        // XCTest rejects a zero window or display and keeps the frame.
        if (context == 0 || display == 0 || CGRectIsNull(frames[i].CGRectValue)) continue;
        NSArray *key = @[ @(context), @(display) ];
        NSValue *known = transforms[key];
        CGAffineTransform transform;
        if (known) {
            transform = known.CGAffineTransformValue;
        } else {
            if (!MCContextTransform(node, process, &transform, error)) return NO;
            transforms[key] = [NSValue valueWithCGAffineTransform:transform];
        }
        if (CGAffineTransformIsIdentity(transform)) continue;
        ((void (*)(id, SEL, CGRect))objc_msgSend)(node, frameSelector, MCApply(frames[i].CGRectValue, transform));
    }
    return YES;
}

+ (nullable id<XCUIElementSnapshot>)snapshotOfApplication:(XCUIApplication *)application error:(NSError **)error {
    static NSArray<NSString *> *attributes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SEL selector = NSSelectorFromString(@"axAttributesForElementSnapshotKeyPaths:isMacOS:");
        Class snapshotClass = NSClassFromString(@"XCElementSnapshot");
        if (![snapshotClass respondsToSelector:selector]) return;
        NSArray *paths = @[
            @"elementType", @"identifier", @"label", @"title", @"value", @"placeholderValue", @"enabled", @"selected",
            @"frame"
        ];
        id found = ((id(*)(id, SEL, id, BOOL))objc_msgSend)(snapshotClass, selector, paths, NO);
        if ([found isKindOfClass:NSSet.class]) attributes = [found allObjects];
    });
    SEL interfaceSelector = NSSelectorFromString(@"accessibilityInterface");
    SEL elementSelector = NSSelectorFromString(@"accessibilityElement");
    SEL parametersSelector = NSSelectorFromString(@"defaultParameters");
    SEL requestSelector = NSSelectorFromString(@"requestSnapshotForElement:attributes:parameters:error:");
    if (!attributes || ![XCUIDevice.sharedDevice respondsToSelector:interfaceSelector] ||
        ![application respondsToSelector:elementSelector] || !MCCanPlaceFrames(application)) {
        return nil;
    }
    id interface = ((id(*)(id, SEL))objc_msgSend)(XCUIDevice.sharedDevice, interfaceSelector);
    if (![interface respondsToSelector:parametersSelector] || ![interface respondsToSelector:requestSelector]) return nil;
    id element = ((id(*)(id, SEL))objc_msgSend)(application, elementSelector);
    if (!element) {
        MCFail(error, @"the app has no accessibility element: it is not running");
        return nil;
    }
    NSDictionary *parameters = ((id(*)(id, SEL))objc_msgSend)(interface, parametersSelector);
    id result = ((id(*)(id, SEL, id, id, id, NSError **))objc_msgSend)(interface, requestSelector, element, attributes,
                                                                       parameters, error);
    if (!result) return nil;
    SEL rootSelector = NSSelectorFromString(@"rootElementSnapshot");
    id root = [result respondsToSelector:rootSelector] ? ((id(*)(id, SEL))objc_msgSend)(result, rootSelector) : nil;
    if (![root conformsToProtocol:@protocol(XCUIElementSnapshot)]) {
        MCFail(error, @"this Xcode's snapshot request returned no XCUIElementSnapshot");
        return nil;
    }
    return MCPlaceFrames(root, application, error) ? root : nil;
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

+ (BOOL)synthesizeRedactedText:(NSString *)text
          interfaceOrientation:(NSInteger)orientation
                         error:(NSError **)error {
    // XCUIElement's typeText types this many characters a second unless a
    // user default says otherwise.
    static const NSUInteger typingSpeed = 60;
    Class pathClass = NSClassFromString(@"XCPointerEventPath");
    Class recordClass = NSClassFromString(@"XCSynthesizedEventRecord");
    if (![pathClass instancesRespondToSelector:@selector(initForTextInput)] ||
        ![pathClass instancesRespondToSelector:@selector(typeText:atOffset:typingSpeed:shouldRedact:)] || !recordClass) {
        return MCFail(error, @"this Xcode's XCPointerEventPath lacks initForTextInput or "
                             @"typeText:atOffset:typingSpeed:shouldRedact:");
    }
    id<MCSynthesizedEventRecord> record = [(id<MCSynthesizedEventRecord>)[recordClass alloc] initWithName:@"type"
                                                                                   interfaceOrientation:orientation];
    id<MCPointerEventPath> path = [(id<MCPointerEventPath>)[pathClass alloc] initForTextInput];
    [path typeText:text atOffset:0 typingSpeed:typingSpeed shouldRedact:YES];
    [record addPointerEventPath:path];
    return [record synthesizeWithError:error];
}

+ (BOOL)silenceDebugLogWithError:(NSError **)error {
    // XCTestCore logs through XCSetDebugLogger's logger. XCUIAutomation's
    // element reads log through XCTAutomationSupport's, which is separate.
    static MCDroppedDebugLog *dropped;
    typedef void (*SetLogger)(id);
    SetLogger setCore = (SetLogger)dlsym(RTLD_DEFAULT, "XCSetDebugLogger");
    SetLogger setAutomation = (SetLogger)dlsym(RTLD_DEFAULT, "XCTASSetDebugLogger");
    if (!setCore || !setAutomation) {
        return MCFail(error, @"this Xcode's XCTest lacks XCSetDebugLogger or XCTASSetDebugLogger");
    }
    if (!dropped) dropped = [MCDroppedDebugLog new];
    setCore(dropped);
    setAutomation(dropped);
    return YES;
}

+ (BOOL)waitForIdleOfApplication:(XCUIApplication *)application preEvent:(BOOL)preEvent error:(NSError **)error {
    SEL processSelector = NSSelectorFromString(@"currentProcess");
    if (![application respondsToSelector:processSelector]) {
        return MCFail(error, @"this Xcode's XCUIAutomation lacks -[XCUIApplication currentProcess]");
    }
    id process = ((id(*)(id, SEL))objc_msgSend)(application, processSelector);
    if (![process respondsToSelector:@selector(waitForQuiescenceIncludingAnimationsIdle:isPreEvent:)]) {
        return MCFail(error, @"this Xcode's XCUIApplicationProcess lacks waitForQuiescenceIncludingAnimationsIdle:isPreEvent:");
    }
    [(id<MCApplicationProcess>)process waitForQuiescenceIncludingAnimationsIdle:YES isPreEvent:preEvent];
    return YES;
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

@implementation MCScreenCapture

- (instancetype)initWithData:(NSData *)data interfaceOrientation:(NSInteger)orientation {
    if ((self = [super init])) {
        _data = data;
        _interfaceOrientation = orientation;
    }
    return self;
}

// Waits for group, running the main run loop meanwhile on the main thread,
// in case XCTest answers there.
static BOOL MCWait(dispatch_group_t group, NSTimeInterval seconds) {
    if (!NSThread.isMainThread) {
        return dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC))) == 0;
    }
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (dispatch_group_wait(group, DISPATCH_TIME_NOW) != 0) {
        if ([deadline timeIntervalSinceNow] <= 0) return NO;
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
    }
    return YES;
}

// The daemon session and the main screen's ID, found once.
static id<MCDaemonSession> MCDaemon(long long *screenID, NSError **error) {
    static id<MCDaemonSession> session;
    static long long mainScreen;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class sessionClass = NSClassFromString(@"XCTRunnerDaemonSession");
        SEL shared = NSSelectorFromString(@"sharedSession");
        SEL display = NSSelectorFromString(@"displayID");
        if (![sessionClass respondsToSelector:shared] || ![XCUIScreen.mainScreen respondsToSelector:display]) return;
        id candidate = ((id(*)(id, SEL))objc_msgSend)(sessionClass, shared);
        if (![candidate respondsToSelector:@selector(requestScreenshotWithRequest:withReply:)] ||
            ![candidate respondsToSelector:@selector(getInterfaceOrientationWithReply:)]) {
            return;
        }
        mainScreen = ((long long (*)(id, SEL))objc_msgSend)(XCUIScreen.mainScreen, display);
        session = candidate;
    });
    if (!session) {
        MCFail(error, @"this Xcode's XCTest lacks XCTRunnerDaemonSession's screenshot or interface orientation request");
        return nil;
    }
    *screenID = mainScreen;
    return session;
}

+ (nullable MCScreenCapture *)captureWithUniformTypeIdentifier:(NSString *)uti
                                                       quality:(double)quality
                                                         error:(NSError **)error {
    long long screenID = 0;
    id<MCDaemonSession> session = MCDaemon(&screenID, error);
    if (!session) return nil;
    Class encodingClass = NSClassFromString(@"XCTImageEncoding");
    Class requestClass = NSClassFromString(@"XCTScreenshotRequest");
    if (![encodingClass instancesRespondToSelector:@selector(initWithUniformTypeIdentifier:compressionQuality:)] ||
        ![requestClass instancesRespondToSelector:@selector(initWithScreenID:rect:encoding:)]) {
        MCFail(error, @"this Xcode's XCTest lacks XCTImageEncoding or XCTScreenshotRequest");
        return nil;
    }
    id encoding = [(id<MCImageEncoding>)[encodingClass alloc] initWithUniformTypeIdentifier:uti
                                                                       compressionQuality:quality];
    id request = [(id<MCScreenshotRequest>)[requestClass alloc] initWithScreenID:screenID
                                                                           rect:CGRectNull
                                                                       encoding:encoding];
    dispatch_group_t answers = dispatch_group_create();
    __block long long orientation = 0;
    __block NSData *data;
    __block NSError *failure;
    dispatch_group_enter(answers);
    [session getInterfaceOrientationWithReply:^(long long value, NSError *orientationError) {
        orientation = orientationError ? 0 : value;
        dispatch_group_leave(answers);
    }];
    dispatch_group_enter(answers);
    [session requestScreenshotWithRequest:request
                                withReply:^(id image, NSError *screenshotError) {
                                    if ([image respondsToSelector:@selector(data)]) data = ((id<MCImage>)image).data;
                                    failure = screenshotError;
                                    dispatch_group_leave(answers);
                                }];
    if (!MCWait(answers, 10)) {
        MCFail(error, @"the test daemon did not answer a screenshot within 10 s");
        return nil;
    }
    if (!data) {
        if (error) *error = failure ?: [NSError errorWithDomain:MCErrorDomain code:1 userInfo:@{
            NSLocalizedDescriptionKey : @"the test daemon returned a screenshot without data"
        }];
        return nil;
    }
    return [[MCScreenCapture alloc] initWithData:data interfaceOrientation:(NSInteger)orientation];
}

+ (nullable NSNumber *)interfaceOrientationWithError:(NSError **)error {
    long long screenID = 0;
    id<MCDaemonSession> session = MCDaemon(&screenID, error);
    if (!session) return nil;
    dispatch_group_t answer = dispatch_group_create();
    __block long long orientation = 0;
    __block NSError *failure;
    dispatch_group_enter(answer);
    [session getInterfaceOrientationWithReply:^(long long value, NSError *orientationError) {
        orientation = value;
        failure = orientationError;
        dispatch_group_leave(answer);
    }];
    if (!MCWait(answer, 10)) {
        MCFail(error, @"the test daemon did not answer the interface orientation within 10 s");
        return nil;
    }
    if (failure) {
        if (error) *error = failure;
        return nil;
    }
    return @(orientation);
}

@end

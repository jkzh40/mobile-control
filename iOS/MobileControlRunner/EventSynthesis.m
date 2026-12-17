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

@protocol MCQuiescentProcess <NSObject>
@property(readonly) BOOL foreground;
- (BOOL)_supportsAnimationsIdleNotifications;
- (void)_notifyWhenAnimationsAreIdle:(void (^)(NSError *error))reply;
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

// Whether XCUIApplicationProcess's quiescence waits wait. XCTest runs them on
// the main thread only, and the runner sets it there.
static BOOL MCIdleWaitsEnabled = YES;

// The longest wait for an app's animations to end. XCTest waits until its
// application state timeout, 60 s, and an app whose animations never end,
// such as SpringBoard with an icon's menu open, then holds every action for
// that long. In 34 sessions on an iPad Pro, 26 of 17,589 animation waits that
// ended took more than 3 s, and 22 of them more than 10 s.
static const NSTimeInterval MCAnimationsIdleLimit = 3;

// Asks the process to report when its animations are idle. Nil when it
// cannot report that, or is not in front, which XCTest does not wait for.
static dispatch_semaphore_t MCAnimationsIdle(id<MCQuiescentProcess> process) {
    if (!process.foreground || ![process _supportsAnimationsIdleNotifications]) return nil;
    dispatch_semaphore_t idle = dispatch_semaphore_create(0);
    [process _notifyWhenAnimationsAreIdle:^(__unused NSError *error) {
        dispatch_semaphore_signal(idle);
    }];
    return idle;
}

// Waits until idle is signalled or the process leaves the front, at most
// MCAnimationsIdleLimit. XCTest's replies to its quiescence checks dispatch
// onto the main queue, so the main run loop runs meanwhile, as in XCTest's
// own waits.
static void MCWaitForAnimations(id<MCQuiescentProcess> process, dispatch_semaphore_t idle) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MCAnimationsIdleLimit];
    while (dispatch_semaphore_wait(idle, DISPATCH_TIME_NOW) != 0 && process.foreground &&
           deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
    }
}

// One of XCUIApplicationProcess's quiescence waits, with the signature the
// replacement blocks take: void, and a BOOL for each argument.
static Method MCQuiescenceWait(Class process, NSString *name, NSError **error) {
    Method method = class_getInstanceMethod(process, NSSelectorFromString(name));
    if (!method) {
        MCFail(error, [NSString stringWithFormat:@"XCUIApplicationProcess lacks %@", name]);
        return NULL;
    }
    char returnType[8] = {0};
    method_getReturnType(method, returnType, sizeof(returnType));
    NSUInteger arguments = [name componentsSeparatedByString:@":"].count - 1 + 2;
    if (returnType[0] != 'v' || method_getNumberOfArguments(method) != arguments) {
        MCFail(error, [NSString stringWithFormat:@"%@ changed its signature", name]);
        return NULL;
    }
    return method;
}

@implementation MCHit

- (instancetype)initWithPath:(NSArray<NSNumber *> *)path
                     element:(id<XCUIElementSnapshot>)element
                inAnotherApp:(BOOL)inAnotherApp {
    if ((self = [super init])) {
        _path = path;
        _element = element;
        _inAnotherApp = inAnotherApp;
    }
    return self;
}

@end

@implementation MCCustomAction

- (instancetype)initWithName:(NSString *)name identifier:(NSString *)identifier {
    if ((self = [super init])) {
        _name = name;
        _identifier = identifier;
    }
    return self;
}

@end

@implementation MCSliderTrack

- (instancetype)initWithMinimum:(CGPoint)minimum maximum:(CGPoint)maximum {
    if ((self = [super init])) {
        _minimum = minimum;
        _maximum = maximum;
    }
    return self;
}

@end

// The AX action that UIKit's accessibility runtime performs a custom action
// for, found by the identifier it takes as its value: UIAccessibility's
// -[NSObject _iosAccessibilityPerformAction:withValue:fencePort:] sends it
// to _accessibilityPerformCustomActionWithIdentifier:.
static const int MCPerformCustomActionAXAction = 2021;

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

+ (nullable NSDictionary<NSNumber *, NSString *> *)activeApplicationLabelsWithError:(NSError **)error {
    SEL interfaceSelector = NSSelectorFromString(@"accessibilityInterface");
    SEL applicationsSelector = NSSelectorFromString(@"activeApplications");
    SEL attributesSelector = NSSelectorFromString(@"attributesForElement:attributes:error:");
    SEL keyPathsSelector = NSSelectorFromString(@"axAttributesForElementSnapshotKeyPaths:isMacOS:");
    SEL pidSelector = NSSelectorFromString(@"processIdentifier");
    Class snapshotClass = NSClassFromString(@"XCElementSnapshot");
    id interface = [XCUIDevice.sharedDevice respondsToSelector:interfaceSelector]
                       ? ((id(*)(id, SEL))objc_msgSend)(XCUIDevice.sharedDevice, interfaceSelector)
                       : nil;
    if (![interface respondsToSelector:applicationsSelector] || ![interface respondsToSelector:attributesSelector] ||
        ![snapshotClass respondsToSelector:keyPathsSelector]) {
        MCFail(error, @"this Xcode lacks the accessibility interface's activeApplications or "
                      @"attributesForElement:attributes:error:, or XCElementSnapshot's "
                      @"axAttributesForElementSnapshotKeyPaths:isMacOS:");
        return nil;
    }
    id label = ((id(*)(id, SEL, id, BOOL))objc_msgSend)(snapshotClass, keyPathsSelector, @[ @"label" ], NO);
    if (![label isKindOfClass:NSSet.class] || [label count] != 1) {
        MCFail(error, @"this Xcode's XCElementSnapshot has no accessibility attribute for label");
        return nil;
    }
    NSMutableDictionary<NSNumber *, NSString *> *labels = [NSMutableDictionary dictionary];
    for (id application in ((id(*)(id, SEL))objc_msgSend)(interface, applicationsSelector)) {
        if (![application respondsToSelector:pidSelector]) {
            MCFail(error, @"an active application lacks processIdentifier");
            return nil;
        }
        NSDictionary *values = ((id(*)(id, SEL, id, id, NSError **))objc_msgSend)(
            interface, attributesSelector, application, [label allObjects], error);
        if (!values) return nil;
        id value = values[[label anyObject]];
        labels[@(((int (*)(id, SEL))objc_msgSend)(application, pidSelector))] =
            [value isKindOfClass:NSString.class] ? value : @"";
    }
    return labels;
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

static void MCSetDataSource(id node, id process) {
    ((void (*)(id, SEL, id))objc_msgSend)(node, NSSelectorFromString(@"setDataSource:"), process);
}

// The transform XCTest applies to the frames of node's window context, from
// an AX request per probe, when it is a quarter-turn rotation with an
// offset. The identity for any other, such as a window that scales during an
// animation: the frames then stay as XCTest's snapshot gives them, which
// keeps them still while the window moves.
static CGAffineTransform MCContextTransform(id node, id process) {
    MCSetDataSource(node, process);
    // A probe that stays put means the identity: a window context does not
    // turn half a turn about the probe's centre.
    CGRect first = MCProbes[0], second = MCProbes[1];
    BOOL turned = MCTransformRect(node, MCProbes[0], &first) && !MCNear(first, MCProbes[0]) &&
                  MCTransformRect(node, MCProbes[1], &second);
    MCSetDataSource(node, nil);
    if (!turned) return CGAffineTransformIdentity;
    CGFloat dx = MCProbes[1].origin.x - MCProbes[0].origin.x;
    CGFloat a = round((CGRectGetMidX(second) - CGRectGetMidX(first)) / dx);
    CGFloat b = round((CGRectGetMidY(second) - CGRectGetMidY(first)) / dx);
    // A screen transform does not mirror, so where x goes gives where y goes.
    CGAffineTransform m = CGAffineTransformMake(a, b, -b, a, 0, 0);
    CGPoint centre = CGPointApplyAffineTransform(CGPointMake(CGRectGetMidX(MCProbes[0]), CGRectGetMidY(MCProbes[0])), m);
    m.tx = CGRectGetMidX(first) - centre.x;
    m.ty = CGRectGetMidY(first) - centre.y;
    BOOL quarterTurn = fabs(a) + fabs(b) == 1;
    return quarterTurn && MCNear(MCApply(MCProbes[0], m), first) ? m : CGAffineTransformIdentity;
}

// Puts each frame of the snapshot in the app's interface orientation, as
// XCTest's queries report it. The snapshot gives each frame in its window
// context's layout. XCTest's queries transform each frame on its first read,
// with an AX request per element. This transforms one window context at a
// time instead. Without it, SpringBoard's frames in landscape stay in the
// panel's portrait layout.
static void MCPlaceFrames(id root, XCUIApplication *application) {
    NSMutableArray *nodes = [NSMutableArray arrayWithObject:root];
    for (NSUInteger i = 0; i < nodes.count; ++i) [nodes addObjectsFromArray:[nodes[i] children]];
    // Read before the probes set a data source, which makes a read transform the frame.
    NSMutableArray<NSValue *> *frames = [NSMutableArray arrayWithCapacity:nodes.count];
    for (id node in nodes) [frames addObject:[NSValue valueWithCGRect:[node frame]]];
    // The second frame step reads the root's interface orientation, which
    // the root loads from the app through a data source, once.
    id process = ((id(*)(id, SEL))objc_msgSend)(application, NSSelectorFromString(@"currentProcess"));
    ((void (*)(id, SEL, id))objc_msgSend)(root, NSSelectorFromString(@"setApplication:"), application);
    MCSetDataSource(root, process);
    ((long long (*)(id, SEL))objc_msgSend)(root, NSSelectorFromString(@"interfaceOrientation"));
    MCSetDataSource(root, nil);
    SEL contextSelector = NSSelectorFromString(@"windowContextID");
    SEL displaySelector = NSSelectorFromString(@"displayID");
    SEL frameSelector = NSSelectorFromString(@"setFrame:");
    NSMutableDictionary<NSArray *, NSValue *> *transforms = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < nodes.count; ++i) {
        id node = nodes[i];
        CGRect frame = frames[i].CGRectValue;
        unsigned long long context = ((unsigned long long (*)(id, SEL))objc_msgSend)(node, contextSelector);
        unsigned long long display = ((unsigned long long (*)(id, SEL))objc_msgSend)(node, displaySelector);
        // XCTest rejects a zero window or display and keeps the frame.
        if (context == 0 || display == 0 || CGRectIsNull(frame)) continue;
        NSArray *key = @[ @(context), @(display) ];
        NSValue *known = transforms[key];
        if (!known) {
            known = [NSValue valueWithCGAffineTransform:MCContextTransform(node, process)];
            transforms[key] = known;
        }
        CGAffineTransform transform = known.CGAffineTransformValue;
        if (CGAffineTransformIsIdentity(transform)) continue;
        ((void (*)(id, SEL, CGRect))objc_msgSend)(node, frameSelector, MCApply(frame, transform));
    }
}

// The accessibility attributes of the key paths the tree reads. Nil when
// this Xcode cannot name them.
static NSArray<NSString *> *MCSnapshotAttributes(void) {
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
    return attributes;
}

// The accessibility interface when it takes snapshot requests with
// attributes, else nil.
static id MCSnapshotInterface(void) {
    SEL interfaceSelector = NSSelectorFromString(@"accessibilityInterface");
    if (!MCSnapshotAttributes() || ![XCUIDevice.sharedDevice respondsToSelector:interfaceSelector]) return nil;
    id interface = ((id(*)(id, SEL))objc_msgSend)(XCUIDevice.sharedDevice, interfaceSelector);
    BOOL requests = [interface respondsToSelector:NSSelectorFromString(@"defaultParameters")] &&
                    [interface respondsToSelector:NSSelectorFromString(@"requestSnapshotForElement:attributes:parameters:error:")];
    return requests ? interface : nil;
}

// A snapshot of element and its descendants with the tree's attributes, from
// an interface MCSnapshotInterface gave. A maxDepth of 0 leaves the
// descendants out, and a negative one keeps the interface's default depth.
static id<XCUIElementSnapshot> MCRequestSnapshot(id interface, id element, NSInteger maxDepth, NSError **error) {
    NSMutableDictionary *parameters =
        [((id(*)(id, SEL))objc_msgSend)(interface, NSSelectorFromString(@"defaultParameters")) mutableCopy];
    if (maxDepth >= 0) parameters[@"maxDepth"] = @(maxDepth);
    id result = ((id(*)(id, SEL, id, id, id, NSError **))objc_msgSend)(
        interface, NSSelectorFromString(@"requestSnapshotForElement:attributes:parameters:error:"), element,
        MCSnapshotAttributes(), parameters, error);
    if (!result) return nil;
    SEL rootSelector = NSSelectorFromString(@"rootElementSnapshot");
    id root = [result respondsToSelector:rootSelector] ? ((id(*)(id, SEL))objc_msgSend)(result, rootSelector) : nil;
    if (![root conformsToProtocol:@protocol(XCUIElementSnapshot)]) {
        MCFail(error, @"this Xcode's snapshot request returned no XCUIElementSnapshot");
        return nil;
    }
    return root;
}

+ (nullable id<XCUIElementSnapshot>)snapshotOfApplication:(XCUIApplication *)application error:(NSError **)error {
    SEL elementSelector = NSSelectorFromString(@"accessibilityElement");
    id interface = MCSnapshotInterface();
    if (!interface || ![application respondsToSelector:elementSelector] || !MCCanPlaceFrames(application)) return nil;
    id element = ((id(*)(id, SEL))objc_msgSend)(application, elementSelector);
    if (!element) {
        MCFail(error, @"the app has no accessibility element: it is not running");
        return nil;
    }
    id root = MCRequestSnapshot(interface, element, -1, error);
    if (!root) return nil;
    MCPlaceFrames(root, application);
    return root;
}

+ (nullable id<XCUIElementSnapshot>)snapshotOfElement:(id<XCUIElementSnapshot>)element
                                        inApplication:(XCUIApplication *)application
                                                error:(NSError **)error {
    SEL elementSelector = NSSelectorFromString(@"accessibilityElement");
    id interface = MCSnapshotInterface();
    if (!interface || ![(id)element respondsToSelector:elementSelector] || !MCCanPlaceFrames(application)) return nil;
    id accessibilityElement = ((id(*)(id, SEL))objc_msgSend)(element, elementSelector);
    id root = MCRequestSnapshot(interface, accessibilityElement, 0, error);
    if (!root) return nil;
    MCPlaceFrames(root, application);
    return root;
}

// The attribute that holds an element's custom actions, XCTest's name for
// AXRuntime's kAXXCAttributeCustomActions. Nil when this Xcode lacks it.
static NSString *MCCustomActionsAttribute(void) {
    NSString *__unsafe_unretained *attribute =
        (NSString * __unsafe_unretained *)dlsym(RTLD_DEFAULT, "XC_kAXXCAttributeCustomActions");
    return attribute ? *attribute : nil;
}

// The accessibility element that element, a node of a snapshot, stands for.
static id MCAccessibilityElement(id<XCUIElementSnapshot> element, NSError **error) {
    SEL elementSelector = NSSelectorFromString(@"accessibilityElement");
    if (![(id)element respondsToSelector:elementSelector]) {
        MCFail(error, @"this Xcode's XCElementSnapshot lacks accessibilityElement");
        return nil;
    }
    return ((id(*)(id, SEL))objc_msgSend)(element, elementSelector);
}

+ (nullable NSArray<MCCustomAction *> *)customActionsOfElement:(id<XCUIElementSnapshot>)element
                                                         error:(NSError **)error {
    SEL attributesSelector = NSSelectorFromString(@"attributesForElement:attributes:error:");
    id interface = MCSnapshotInterface();
    NSString *attribute = MCCustomActionsAttribute();
    if (![interface respondsToSelector:attributesSelector] || !attribute) {
        MCFail(error, @"this Xcode lacks the accessibility interface's attributesForElement:attributes:error: or "
                      @"XCTAutomationSupport's XC_kAXXCAttributeCustomActions");
        return nil;
    }
    id accessibilityElement = MCAccessibilityElement(element, error);
    if (!accessibilityElement) return nil;
    NSDictionary *values = ((id(*)(id, SEL, id, id, NSError **))objc_msgSend)(interface, attributesSelector,
                                                                            accessibilityElement, @[ attribute ], error);
    if (!values) return nil;
    id list = values[attribute];
    if (!list || list == NSNull.null) return @[];
    if (![list isKindOfClass:NSArray.class]) {
        MCFail(error, [NSString stringWithFormat:@"the element's custom actions are a %@, not a list", [list class]]);
        return nil;
    }
    NSMutableArray<MCCustomAction *> *actions = [NSMutableArray array];
    for (id entry in list) {
        id name = [entry isKindOfClass:NSDictionary.class] ? entry[@"CustomActionName"] : nil;
        id identifier = [entry isKindOfClass:NSDictionary.class] ? entry[@"CustomActionIdentifier"] : nil;
        if (![name isKindOfClass:NSString.class] || ![identifier isKindOfClass:NSString.class]) {
            MCFail(error, [NSString stringWithFormat:@"a custom action lacks CustomActionName or "
                                                     @"CustomActionIdentifier: %@",
                                                     entry]);
            return nil;
        }
        [actions addObject:[[MCCustomAction alloc] initWithName:name identifier:identifier]];
    }
    return actions;
}

+ (BOOL)performCustomAction:(MCCustomAction *)action
                  onElement:(id<XCUIElementSnapshot>)element
                      error:(NSError **)error {
    SEL performSelector = NSSelectorFromString(@"performAction:onElement:value:error:");
    SEL initSelector = NSSelectorFromString(@"initWithAXAction:");
    Class actionClass = NSClassFromString(@"XCUIAccessibilityAction");
    id interface = MCSnapshotInterface();
    if (![interface respondsToSelector:performSelector] || ![actionClass instancesRespondToSelector:initSelector]) {
        return MCFail(error, @"this Xcode lacks the accessibility interface's performAction:onElement:value:error: "
                             @"or XCUIAccessibilityAction's initWithAXAction:");
    }
    id accessibilityElement = MCAccessibilityElement(element, error);
    if (!accessibilityElement) return NO;
    id axAction = ((id(*)(id, SEL, int))objc_msgSend)([actionClass alloc], initSelector, MCPerformCustomActionAXAction);
    NSError *failure;
    BOOL performed = ((BOOL(*)(id, SEL, id, id, id, NSError **))objc_msgSend)(
        interface, performSelector, axAction, accessibilityElement, action.identifier, &failure);
    if (performed) return YES;
    if (error) {
        *error = failure ?: [NSError errorWithDomain:MCErrorDomain code:1 userInfo:@{
            NSLocalizedDescriptionKey : [NSString stringWithFormat:@"the app did not perform \"%@\"", action.name]
        }];
    }
    return NO;
}

+ (nullable MCSliderTrack *)sliderTrackOfElement:(id<XCUIElementSnapshot>)element error:(NSError **)error {
    SEL attributesSelector = NSSelectorFromString(@"attributesForElement:attributes:error:");
    SEL transformSelector = NSSelectorFromString(@"hostingAndOrientationTransformedPoint:error:");
    SEL pointSelector = NSSelectorFromString(@"point");
    id interface = MCSnapshotInterface();
    NSString *__unsafe_unretained *minimumName =
        (NSString * __unsafe_unretained *)dlsym(RTLD_DEFAULT, "XC_kAXXCAttributeMinScrubberPosition");
    NSString *__unsafe_unretained *maximumName =
        (NSString * __unsafe_unretained *)dlsym(RTLD_DEFAULT, "XC_kAXXCAttributeMaxScrubberPosition");
    if (![interface respondsToSelector:attributesSelector] || !minimumName || !maximumName ||
        ![(id)element respondsToSelector:transformSelector]) {
        MCFail(error, @"this Xcode lacks the accessibility interface's attributesForElement:attributes:error:, "
                      @"XCTAutomationSupport's XC_kAXXCAttributeMinScrubberPosition or "
                      @"XC_kAXXCAttributeMaxScrubberPosition, or XCElementSnapshot's "
                      @"hostingAndOrientationTransformedPoint:error:");
        return nil;
    }
    id accessibilityElement = MCAccessibilityElement(element, error);
    if (!accessibilityElement) return nil;
    NSDictionary *values = ((id(*)(id, SEL, id, id, NSError **))objc_msgSend)(
        interface, attributesSelector, accessibilityElement, @[ *minimumName, *maximumName ], error);
    if (!values) return nil;
    CGPoint ends[2];
    NSArray<NSString *> *names = @[ *minimumName, *maximumName ];
    for (NSUInteger i = 0; i < 2; ++i) {
        id value = values[names[i]];
        CGPoint point;
        if (![value isKindOfClass:NSDictionary.class] ||
            !CGPointMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)value, &point)) {
            MCFail(error, [NSString stringWithFormat:@"the slider reports no %@: %@", names[i], value]);
            return nil;
        }
        id transformed =
            ((id(*)(id, SEL, CGPoint, NSError **))objc_msgSend)(element, transformSelector, point, error);
        if (!transformed) return nil;
        if (![transformed respondsToSelector:pointSelector]) {
            MCFail(error, [NSString stringWithFormat:@"hostingAndOrientationTransformedPoint:error: gave a %@, "
                                                     @"which has no point",
                                                     [transformed class]]);
            return nil;
        }
        ends[i] = ((CGPoint(*)(id, SEL))objc_msgSend)(transformed, pointSelector);
    }
    return [[MCSliderTrack alloc] initWithMinimum:ends[0] maximum:ends[1]];
}

// The child indices from root down to the snapshot of element, nil when
// root does not hold it.
static NSArray<NSNumber *> *MCPathOfElement(id<XCUIElementSnapshot> root, id element) {
    SEL elementSelector = NSSelectorFromString(@"accessibilityElement");
    NSMutableArray<NSArray *> *pending = [NSMutableArray arrayWithObject:@[ root, @[] ]];
    while (pending.count > 0) {
        NSArray *entry = pending.lastObject;
        [pending removeLastObject];
        id node = entry[0];
        NSArray<NSNumber *> *path = entry[1];
        if ([((id(*)(id, SEL))objc_msgSend)(node, elementSelector) isEqual:element]) return path;
        NSArray *children = [node children];
        for (NSUInteger i = 0; i < children.count; ++i) {
            [pending addObject:@[ children[i], [path arrayByAddingObject:@(i)] ]];
        }
    }
    return nil;
}

+ (nullable MCHit *)hitAtScreenPoint:(CGPoint)point
                          inSnapshot:(id<XCUIElementSnapshot>)snapshot
                         lookOutside:(BOOL)lookOutside
                               error:(NSError **)error {
    // XCAXClient_iOS's accessibilityElementForElementAtPoint:error: asserts
    // that it runs only on macOS. hitTestElement:withPoint:error: ignores
    // the element and asks the test daemon.
    SEL hitSelector = NSSelectorFromString(@"hitTestElement:withPoint:error:");
    SEL attributesSelector = NSSelectorFromString(@"attributesForElement:attributes:error:");
    SEL keyPathsSelector = NSSelectorFromString(@"axAttributesForElementSnapshotKeyPaths:isMacOS:");
    SEL elementSelector = NSSelectorFromString(@"accessibilityElement");
    SEL pidSelector = NSSelectorFromString(@"processIdentifier");
    Class snapshotClass = NSClassFromString(@"XCElementSnapshot");
    id interface = MCSnapshotInterface();
    if (![interface respondsToSelector:hitSelector] || ![interface respondsToSelector:attributesSelector] ||
        ![snapshotClass respondsToSelector:keyPathsSelector] || ![(id)snapshot respondsToSelector:elementSelector]) {
        MCFail(error, @"this Xcode lacks the accessibility interface's hitTestElement:withPoint:error:, "
                      @"attributesForElement:attributes:error: or "
                      @"requestSnapshotForElement:attributes:parameters:error:, or XCElementSnapshot's "
                      @"axAttributesForElementSnapshotKeyPaths:isMacOS: or accessibilityElement");
        return nil;
    }
    id parent = ((id(*)(id, SEL, id, BOOL))objc_msgSend)(snapshotClass, keyPathsSelector,
                                                          @[ @"parent" ], NO);
    if (![parent isKindOfClass:NSSet.class] || [parent count] != 1) {
        MCFail(error, @"this Xcode's XCElementSnapshot has no accessibility attribute for parent");
        return nil;
    }
    id hit = ((id(*)(id, SEL, id, CGPoint, NSError **))objc_msgSend)(interface, hitSelector, nil, point, error);
    if (!hit) {
        if (error && !*error) MCFail(error, @"the accessibility hit test found no element");
        return nil;
    }
    NSArray<NSNumber *> *path = MCPathOfElement(snapshot, hit);
    if (path) return [[MCHit alloc] initWithPath:path element:nil inAnotherApp:NO];
    if (!lookOutside) return [[MCHit alloc] initWithPath:nil element:nil inAnotherApp:NO];
    id element = MCRequestSnapshot(interface, hit, -1, error);
    if (!element) return nil;
    // XCTest's own hit test finds such an element's place through its
    // parents too: an app can leave an element out of its parent's children.
    id app = ((id(*)(id, SEL))objc_msgSend)(snapshot, elementSelector);
    int pid = ((int (*)(id, SEL))objc_msgSend)(app, pidSelector);
    if (((int (*)(id, SEL))objc_msgSend)(hit, pidSelector) != pid) {
        return [[MCHit alloc] initWithPath:nil element:element inAnotherApp:YES];
    }
    NSMutableSet *seen = [NSMutableSet set];
    for (id ancestor = hit; ancestor && ![seen containsObject:ancestor];) {
        [seen addObject:ancestor];
        NSDictionary *values = ((id(*)(id, SEL, id, id, NSError **))objc_msgSend)(interface, attributesSelector, ancestor,
                                                                                [parent allObjects], error);
        if (!values) return nil;
        ancestor = values[[parent anyObject]];
        path = ancestor ? MCPathOfElement(snapshot, ancestor) : nil;
        if (path) return [[MCHit alloc] initWithPath:path element:element inAnotherApp:NO];
    }
    return [[MCHit alloc] initWithPath:nil element:element inAnotherApp:NO];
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

+ (BOOL)installIdleWaitsWithError:(NSError **)error {
    Class process = NSClassFromString(@"XCUIApplicationProcess");
    if (!process) return MCFail(error, @"this Xcode's XCUIAutomation lacks XCUIApplicationProcess");
    NSArray<NSString *> *animationCalls =
        @[ @"foreground", @"_supportsAnimationsIdleNotifications", @"_notifyWhenAnimationsAreIdle:" ];
    for (NSString *name in animationCalls) {
        if (![process instancesRespondToSelector:NSSelectorFromString(name)]) {
            return MCFail(error, [NSString stringWithFormat:@"XCUIApplicationProcess lacks %@", name]);
        }
    }
    Method withActivity =
        MCQuiescenceWait(process, @"waitForQuiescenceIncludingAnimationsIdle:usingActivity:isPreEvent:", error);
    Method plain = MCQuiescenceWait(process, @"waitForQuiescenceIncludingAnimationsIdle:isPreEvent:", error);
    if (!withActivity || !plain) return NO;
    typedef void (*Wait)(id, SEL, BOOL, BOOL, BOOL);
    Wait original = (Wait)method_getImplementation(withActivity);
    SEL selector = method_getName(withActivity);
    void (^wait)(id, BOOL, BOOL, BOOL) = ^(id me, BOOL animationsIdle, BOOL usingActivity, BOOL preEvent) {
        if (!MCIdleWaitsEnabled) return;
        // Asked before the event loop wait, so the two run at once, as in XCTest.
        dispatch_semaphore_t idle = animationsIdle ? MCAnimationsIdle(me) : nil;
        original(me, selector, NO, usingActivity, preEvent);
        if (idle) MCWaitForAnimations(me, idle);
    };
    id withActivityBlock = ^(id me, BOOL animationsIdle, BOOL usingActivity, BOOL preEvent) {
        wait(me, animationsIdle, usingActivity, preEvent);
    };
    // XCTest's version forwards to the one above with an activity.
    id plainBlock = ^(id me, BOOL animationsIdle, BOOL preEvent) {
        wait(me, animationsIdle, YES, preEvent);
    };
    method_setImplementation(withActivity, imp_implementationWithBlock(withActivityBlock));
    method_setImplementation(plain, imp_implementationWithBlock(plainBlock));
    return YES;
}

+ (void)setIdleWaitsEnabled:(BOOL)enabled {
    MCIdleWaitsEnabled = enabled;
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

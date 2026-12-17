// Private XCTest calls: touch paths played as one synthesized event, text
// typed as one redacted event, XCTest's debug log turned off, the idle waits
// around each action bounded or turned off, the app's process identifier,
// the apps in front, the element at a point, an element's accessibility custom actions, a slider's
// track, and screen captures with an encoding and the interface orientation.
// They use undocumented classes, selectors and functions of XCTest's
// frameworks (Xcode 26 and 27), found by name at run time.

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

@class XCUIApplication;
@protocol XCUIElementSnapshot;

NS_ASSUME_NONNULL_BEGIN

// One point of a finger's path: where the finger is, in screen points as
// XCUICoordinate.screenPoint gives them, at offset seconds from the event's start.
@interface MCTouchSample : NSObject
@property(nonatomic, readonly) CGPoint point;
@property(nonatomic, readonly) NSTimeInterval offset;
- (instancetype)initWithPoint:(CGPoint)point offset:(NSTimeInterval)offset;
- (instancetype)init NS_UNAVAILABLE;
@end

// The element the system's accessibility hit test finds at a point.
@interface MCHit : NSObject
// The child index of each element from the snapshot's root down to the
// element at the point. When the snapshot does not hold that element, the
// path leads to its nearest ancestor that the snapshot holds. Nil when no
// ancestor is in the snapshot.
@property(nonatomic, readonly, nullable) NSArray<NSNumber *> *path;
// Whether the element belongs to another app's process, such as SpringBoard's.
@property(nonatomic, readonly) BOOL inAnotherApp;
// The element and its descendants, when the snapshot does not hold it. Its
// frames are as the system reports them, not turned to the app's interface
// orientation.
@property(nonatomic, readonly, nullable) id<XCUIElementSnapshot> element;
- (instancetype)initWithPath:(nullable NSArray<NSNumber *> *)path
                     element:(nullable id<XCUIElementSnapshot>)element
                inAnotherApp:(BOOL)inAnotherApp NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

// One of an element's accessibility custom actions, such as a row's Delete.
@interface MCCustomAction : NSObject
@property(nonatomic, readonly) NSString *name;
// What the app's accessibility runtime finds the action by when it performs it.
@property(nonatomic, readonly) NSString *identifier;
- (instancetype)init NS_UNAVAILABLE;
@end

// Where a slider's thumb centre is at the slider's minimum and at its
// maximum, in the app's points in its interface orientation, as the tree's
// frames are. Synthesized events take screen points, which differ in
// landscape.
@interface MCSliderTrack : NSObject
@property(nonatomic, readonly) CGPoint minimum;
@property(nonatomic, readonly) CGPoint maximum;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface MCEventSynthesis : NSObject
// Plays every path as one event, so the offsets between paths and between
// samples are exact. A path's first sample presses the finger down, its last
// lifts it, and the samples between move it. Returns when the event ends.
+ (BOOL)synthesizeTouchPaths:(NSArray<NSArray<MCTouchSample *> *> *)paths
                        name:(NSString *)name
        interfaceOrientation:(NSInteger)orientation
                       error:(NSError **)error;
// Types text into the focused element as one event marked for redaction, as
// XCUIElement's typeText does for a secure field. Unlike typeText, it logs no
// activity, so the text shows neither in the test's output nor in its result
// bundle. It does not check focus. Returns when the event ends.
+ (BOOL)synthesizeRedactedText:(NSString *)text
          interfaceOrientation:(NSInteger)orientation
                         error:(NSError **)error;
// Drops XCTest's debug log for the rest of the process. The result bundle
// keeps that log, and it shows the value of each element XCTest reads, a
// typed secret included.
+ (BOOL)silenceDebugLogWithError:(NSError **)error;
// The app's interface orientation as UIInterfaceOrientation's raw value,
// which the event needs and which screen points turn with.
+ (nullable NSNumber *)interfaceOrientationOfApplication:(XCUIApplication *)application error:(NSError **)error;
// The pid of the app's process as XCTest last knew it, 0 when it knew none.
// XCUIApplication.state keeps reporting an app that exited as running until
// a query touches the app; the pid lets the runner ask the system instead.
+ (nullable NSNumber *)processIdentifierOfApplication:(XCUIApplication *)application error:(NSError **)error;
// A snapshot of the app's elements with only the attributes the tree reads:
// type, identifier, label, title, value, placeholder, enabled, selected and
// frame. XCUIApplication's snapshot asks for every attribute and takes 30 to
// 80 % longer. Its frames are in the app's interface orientation, as XCTest's
// queries report them: XCTest's frame transform runs once per window
// context, not once per element. A context that scales, as during an
// animation, keeps the snapshot's frames. Nil, with no error, when this
// Xcode lacks the request or the transform: the caller then takes XCTest's
// snapshot, whose SpringBoard frames stay in the portrait layout in
// landscape.
+ (nullable id<XCUIElementSnapshot>)snapshotOfApplication:(XCUIApplication *)application
                                                 error:(NSError **)error __attribute__((swift_error(nonnull_error)));
// A snapshot of the element that element, a node of an earlier snapshot of
// the app, stands for, without its descendants. It reads the element's
// attributes again, and places its frame as snapshotOfApplication does.
// Nil, with no error, when this Xcode lacks the request or the transform.
+ (nullable id<XCUIElementSnapshot>)snapshotOfElement:(id<XCUIElementSnapshot>)element
                                        inApplication:(XCUIApplication *)application
                                                error:(NSError **)error __attribute__((swift_error(nonnull_error)));
// Finds the element at point, in screen points as synthesized events take
// them, with the accessibility system's hit test, and its place in snapshot.
// Without lookOutside, a hit the snapshot lacks has no path and no element,
// and the method skips reading that element and its ancestors.
+ (nullable MCHit *)hitAtScreenPoint:(CGPoint)point
                          inSnapshot:(id<XCUIElementSnapshot>)snapshot
                         lookOutside:(BOOL)lookOutside
                               error:(NSError **)error;
// The accessibility custom actions of the element that element, a node of
// a snapshot, stands for, read from the app for it alone. A snapshot that
// asks for them took more than 40 s on a tree of 401 elements.
+ (nullable NSArray<MCCustomAction *> *)customActionsOfElement:(id<XCUIElementSnapshot>)element
                                                         error:(NSError **)error;
// Performs action on the element that element stands for, as VoiceOver
// does. Returns once the app answers, before what the action starts ends.
+ (BOOL)performCustomAction:(MCCustomAction *)action
                  onElement:(id<XCUIElementSnapshot>)element
                      error:(NSError **)error;
// The track of the slider that element, a node of a snapshot, stands for,
// read from the app as XCUIElement's adjustToNormalizedSliderPosition: reads
// it.
+ (nullable MCSliderTrack *)sliderTrackOfElement:(id<XCUIElementSnapshot>)element error:(NSError **)error;
// The pids of the apps the accessibility system reports in front. XCTest's
// state of an app it activated earlier keeps reporting it in front after
// another app comes forward, until a query touches it.
+ (nullable NSArray<NSNumber *> *)activeProcessIdentifiersWithError:(NSError **)error;
// The accessibility label of each app the accessibility system reports in
// front, by pid: the app's name, such as Settings. SpringBoard's is a space.
+ (nullable NSDictionary<NSNumber *, NSString *> *)activeApplicationLabelsWithError:(NSError **)error;
// Waits as XCTest does before or after an action, until the app is idle,
// animations included. Returns at once while idle waits are off.
+ (BOOL)waitForIdleOfApplication:(XCUIApplication *)application preEvent:(BOOL)preEvent error:(NSError **)error;
// Replaces XCUIApplicationProcess's quiescence waits, which XCTest runs
// before and after every action, for the rest of the process. The
// replacements wait for the app's event loop to idle as XCTest does, then
// for its animations to end for a few seconds at most, where XCTest waits up
// to 60 s. Call it once, before the first action.
+ (BOOL)installIdleWaitsWithError:(NSError **)error;
// Turns the installed idle waits off or back on, for every later action.
+ (void)setIdleWaitsEnabled:(BOOL)enabled;
@end

// One capture of the main screen, in the panel's layout.
@interface MCScreenCapture : NSObject
@property(nonatomic, readonly) NSData *data;
// UIInterfaceOrientation's raw value while the capture was taken.
@property(nonatomic, readonly) NSInteger interfaceOrientation;
- (instancetype)init NS_UNAVAILABLE;
// Asks the test daemon for the screen encoded as uti, public.png or
// public.jpeg at quality, and for the interface orientation, both at once.
// XCUIScreen's screenshot asks for PNG alone and then encodes it again. Any
// thread may call it. Returns when both answers arrive.
+ (nullable MCScreenCapture *)captureWithUniformTypeIdentifier:(NSString *)uti
                                                       quality:(double)quality
                                                         error:(NSError **)error;
// The interface orientation alone, as UIInterfaceOrientation's raw value.
+ (nullable NSNumber *)interfaceOrientationWithError:(NSError **)error;
@end

NS_ASSUME_NONNULL_END

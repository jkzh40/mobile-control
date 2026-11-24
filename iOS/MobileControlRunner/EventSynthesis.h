// Private XCTest calls: touch paths played as one synthesized event, the idle
// waits around each action turned off, and the app's process identifier. They
// use undocumented classes and selectors of XCUIAutomation.framework (Xcode
// 26 and 27), found by name at run time.

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

@class XCUIApplication;

NS_ASSUME_NONNULL_BEGIN

// One point of a finger's path: where the finger is, in screen points as
// XCUICoordinate.screenPoint gives them, at offset seconds from the event's start.
@interface MCTouchSample : NSObject
@property(nonatomic, readonly) CGPoint point;
@property(nonatomic, readonly) NSTimeInterval offset;
- (instancetype)initWithPoint:(CGPoint)point offset:(NSTimeInterval)offset;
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
// The app's interface orientation as UIInterfaceOrientation's raw value,
// which the event needs and which screen points turn with.
+ (nullable NSNumber *)interfaceOrientationOfApplication:(XCUIApplication *)application error:(NSError **)error;
// The pid of the app's process as XCTest last knew it, 0 when it knew none.
// XCUIApplication.state keeps reporting an app that exited as running until
// a query touches the app; the pid lets the runner ask the system instead.
+ (nullable NSNumber *)processIdentifierOfApplication:(XCUIApplication *)application error:(NSError **)error;
// Turns XCUIApplicationProcess's quiescence waits off or back on, for every
// later action in the process. XCTest otherwise waits before and after every
// action until the app is idle, animations included.
+ (BOOL)setIdleWaitsEnabled:(BOOL)enabled error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END

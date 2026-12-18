// Shows that a library reached the app: it logs at load and puts a label
// in the app's key window, so a plan can wait for that label.

#import <UIKit/UIKit.h>
#import <os/log.h>

static NSString *const ProbeLabel = @"mobile-control-probe loaded";

__attribute__((constructor)) static void ProbeLoaded(void) {
    fprintf(stderr, "mobile-control-probe: loaded in %s\n", getprogname());
    os_log(OS_LOG_DEFAULT, "mobile-control-probe: loaded in %{public}s", getprogname());
    static id observer;
    observer = [NSNotificationCenter.defaultCenter
        addObserverForName:UIWindowDidBecomeKeyNotification
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
                    [NSNotificationCenter.defaultCenter removeObserver:observer];
                    UIWindow *window = note.object;
                    UILabel *label = [UILabel new];
                    label.text = ProbeLabel;
                    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
                    label.backgroundColor = UIColor.systemYellowColor;
                    label.textColor = UIColor.blackColor;
                    label.translatesAutoresizingMaskIntoConstraints = NO;
                    [window addSubview:label];
                    [NSLayoutConstraint activateConstraints:@[
                        [label.centerXAnchor constraintEqualToAnchor:window.centerXAnchor],
                        [label.bottomAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.bottomAnchor
                                                           constant:-24],
                    ]];
                }];
}

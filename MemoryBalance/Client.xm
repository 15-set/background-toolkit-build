#import <UIKit/UIKit.h>
#import <mach/mach.h>

#import "BTCommon.h"

@interface UIApplication (MBMemoryWarning)
- (void)_performMemoryWarning;
@end

@interface MBObserver : NSObject
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, strong) NSSet<NSString *> *selectedApps;
@property (nonatomic, strong) NSSet<NSString *> *protectedApps;
@property (nonatomic) BOOL enabled;
@property (nonatomic) BOOL includeSystemApps;
@property (nonatomic) BOOL backgroundWarningEnabled;
@property (nonatomic) BOOL pressureWarningEnabled;
@property (nonatomic) BOOL respectHelloMemoryStatus;
@property (nonatomic) BOOL helloForegroundProtected;
@property (nonatomic) BOOL fileLogging;
@property (nonatomic) NSTimeInterval warningDelay;
@property (nonatomic) NSTimeInterval cooldown;
@property (nonatomic) NSUInteger generation;
@property (nonatomic) BOOL warningPending;
@property (nonatomic) BOOL warnedThisBackground;
@property (nonatomic) NSTimeInterval lastWarning;
@property (nonatomic) dispatch_source_t pressureSource;
+ (instancetype)sharedObserver;
- (void)start;
- (void)reloadPreferences;
@end

static void MBPreferencesChanged(CFNotificationCenterRef center, void *observer,
                                 CFNotificationName name, const void *object, CFDictionaryRef userInfo) {
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    dispatch_async(dispatch_get_main_queue(), ^{
        [MBObserver.sharedObserver reloadPreferences];
    });
}

@implementation MBObserver

+ (instancetype)sharedObserver {
    static MBObserver *observer;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        observer = [MBObserver new];
    });
    return observer;
}

- (void)log:(NSString *)format, ... {
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    BTLog(@"MemoryBalance.log", self.fileLogging, @"bundle=%@ %@", self.bundleIdentifier, message);
}

- (void)start {
    self.bundleIdentifier = NSBundle.mainBundle.bundleIdentifier.lowercaseString;
    [self reloadPreferences];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(didEnterBackground) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [center addObserver:self selector:@selector(willEnterForeground) name:UIApplicationWillEnterForegroundNotification object:nil];
    [center addObserver:self selector:@selector(didBecomeActive) name:UIApplicationDidBecomeActiveNotification object:nil];

    self.pressureSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
                                                  DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL,
                                                  dispatch_get_main_queue());
    __weak MBObserver *weakSelf = self;
    dispatch_source_set_event_handler(self.pressureSource, ^{
        MBObserver *strongSelf = weakSelf;
        if (strongSelf.pressureWarningEnabled) {
            [strongSelf requestWarningForReason:@"system_pressure"];
        }
    });
    dispatch_resume(self.pressureSource);
    [self log:@"event=loaded version=0.2.0"];
}

- (void)reloadPreferences {
    self.enabled = BTBoolPreference(@"MBEnabled", YES);
    self.selectedApps = BTBundleSetPreference(@"MBSelectedApps");
    self.protectedApps = BTProtectedBundleIdentifiers();
    self.includeSystemApps = BTBoolPreference(@"MBIncludeSystemApps", NO);
    self.backgroundWarningEnabled = BTBoolPreference(@"MBBackgroundWarning", YES);
    self.pressureWarningEnabled = BTBoolPreference(@"MBPressureWarning", YES);
    self.respectHelloMemoryStatus = BTBoolPreference(@"MBRespectHelloMemoryStatus", YES);
    self.helloForegroundProtected = self.respectHelloMemoryStatus
        && BTIsHelloMemoryStatusForegroundBundle(self.bundleIdentifier);
    self.fileLogging = BTBoolPreference(@"MBFileLogging", YES);
    self.warningDelay = MIN(15.0, MAX(1.0, BTDoublePreference(@"MBWarningDelay", 3.0)));
    self.cooldown = MIN(3600.0, MAX(60.0, BTDoublePreference(@"MBCooldown", 600.0)));
    if (![self isEligible]) {
        self.generation += 1;
        self.warningPending = NO;
    }
    [self log:@"event=preferences enabled=%d eligible=%d protected=%lu",
     self.enabled, [self isEligible], (unsigned long)self.protectedApps.count];
}

- (BOOL)isEligible {
    if (!self.enabled || self.helloForegroundProtected || ![self.selectedApps containsObject:self.bundleIdentifier]
        || [self.protectedApps containsObject:self.bundleIdentifier]) {
        return NO;
    }
    if (!self.includeSystemApps && [self.bundleIdentifier hasPrefix:@"com.apple."]) {
        return NO;
    }
    if ([self.bundleIdentifier isEqualToString:@"com.apple.springboard"]) {
        return NO;
    }
    return YES;
}

- (void)didEnterBackground {
    self.generation += 1;
    self.warningPending = NO;
    self.warnedThisBackground = NO;
    if (![self isEligible] || !self.backgroundWarningEnabled) {
        return;
    }
    self.warningPending = YES;
    NSUInteger generation = self.generation;
    [self log:@"event=warning_scheduled delay=%.1f", self.warningDelay];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self.warningDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (generation != self.generation || !self.warningPending) {
            return;
        }
        self.warningPending = NO;
        [self requestWarningForReason:@"entered_background"];
    });
}

- (void)willEnterForeground {
    self.generation += 1;
    self.warningPending = NO;
}

- (void)didBecomeActive {
    self.generation += 1;
    self.warningPending = NO;
}

- (uint64_t)physicalFootprint {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    memset(&info, 0, sizeof(info));
    kern_return_t result = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
    return result == KERN_SUCCESS ? (uint64_t)info.phys_footprint : 0;
}

- (void)requestWarningForReason:(NSString *)reason {
    if (![self isEligible] || self.warnedThisBackground) {
        return;
    }
    UIApplication *application = UIApplication.sharedApplication;
    if (application.applicationState != UIApplicationStateBackground) {
        return;
    }
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (self.lastWarning > 0 && now - self.lastWarning < self.cooldown) {
        [self log:@"event=warning_skip reason=cooldown remaining=%.0f", self.cooldown - (now - self.lastWarning)];
        return;
    }
    if (![application respondsToSelector:@selector(_performMemoryWarning)]) {
        [self log:@"event=warning_failed reason=api_unavailable"];
        return;
    }

    self.warnedThisBackground = YES;
    self.lastWarning = now;
    uint64_t before = [self physicalFootprint];
    [self log:@"event=memory_warning reason=%@ before_mb=%.2f", reason, before / 1048576.0];
    [application _performMemoryWarning];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        uint64_t after = [self physicalFootprint];
        double delta = before >= after ? (double)(before - after) / 1048576.0
                                       : -(double)(after - before) / 1048576.0;
        [self log:@"event=memory_sample active=%d after_mb=%.2f delta_mb=%.2f",
         application.applicationState == UIApplicationStateBackground, after / 1048576.0, delta];
    });
}

@end

%ctor {
    @autoreleasepool {
        NSString *bundlePath = NSBundle.mainBundle.bundlePath;
        if ([bundlePath.pathExtension.lowercaseString isEqualToString:@"appex"]) {
            return;
        }
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                        MBPreferencesChanged, (__bridge CFStringRef)BTPreferencesChangedNotification,
                                        NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                        MBPreferencesChanged, CFSTR("cn.zqbb.hello.memorystatusd.notif"),
                                        NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                        MBPreferencesChanged, CFSTR("cn.zqbb.hello.memorystatusd.reboot"),
                                        NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        dispatch_async(dispatch_get_main_queue(), ^{
            [MBObserver.sharedObserver start];
        });
    }
}

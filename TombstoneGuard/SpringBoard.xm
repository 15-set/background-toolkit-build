#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <errno.h>
#import <objc/runtime.h>
#import <signal.h>

#import "BTCommon.h"

@interface FBProcess : NSObject
@property (nonatomic, readonly) int pid;
@property (nonatomic, readonly, getter=isRunning) BOOL running;
@property (nonatomic, copy, readonly) NSString *bundleIdentifier;
- (BOOL)isApplicationProcess;
- (BOOL)isSystemApplicationProcess;
@end

@interface FBSSceneSettings : NSObject
@property (getter=isForeground, nonatomic, readonly) BOOL foreground;
@property (getter=isBackgrounded, nonatomic, readonly) BOOL backgrounded;
@end

@interface FBScene : NSObject
@property (nonatomic, readonly) FBProcess *clientProcess;
@property (nonatomic, readonly) FBSSceneSettings *settings;
- (void)_invalidateWithTransitionContext:(id)context;
@end

@interface NSObject (TGMediaController)
+ (id)sharedInstance;
- (id)nowPlayingApplication;
- (BOOL)isPlaying;
@end

typedef int (*TGPidAction)(int);
static TGPidAction TGSuspendPID;
static TGPidAction TGResumePID;
static TGPidAction TGHibernatePID;

@interface TGProcessEntry : NSObject
@property (nonatomic, weak) FBProcess *process;
@property (nonatomic, weak) FBScene *scene;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic) pid_t pid;
@property (nonatomic) uint64_t startTime;
@property (nonatomic) NSUInteger generation;
@property (nonatomic) BOOL backgrounded;
@property (nonatomic) BOOL pending;
@property (nonatomic) BOOL inFlight;
@property (nonatomic) BOOL suspended;
@end

@implementation TGProcessEntry
@end

@interface TGManager : NSObject
@property (nonatomic, strong) NSMutableDictionary<NSString *, TGProcessEntry *> *entries;
@property (nonatomic, strong) NSSet<NSString *> *selectedApps;
@property (nonatomic, strong) NSSet<NSString *> *protectedApps;
@property (nonatomic) BOOL enabled;
@property (nonatomic) BOOL includeSystemApps;
@property (nonatomic) BOOL respectImmortalizer;
@property (nonatomic) BOOL respectHelloMemoryStatus;
@property (nonatomic) BOOL nativeFreezerEnabled;
@property (nonatomic) BOOL fileLogging;
@property (nonatomic) NSTimeInterval freezeDelay;
@property (nonatomic) dispatch_queue_t operationQueue;
+ (instancetype)sharedManager;
- (void)reloadPreferences;
- (void)sceneDidUpdate:(FBScene *)scene;
- (void)processDidExit:(FBProcess *)process;
- (void)resumeEverything;
@end

static void TGPreferencesChanged(CFNotificationCenterRef center, void *observer,
                                 CFNotificationName name, const void *object, CFDictionaryRef userInfo) {
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    dispatch_async(dispatch_get_main_queue(), ^{
        [TGManager.sharedManager reloadPreferences];
    });
}

static void TGRecoveryRequested(CFNotificationCenterRef center, void *observer,
                                CFNotificationName name, const void *object, CFDictionaryRef userInfo) {
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    dispatch_async(dispatch_get_main_queue(), ^{
        [TGManager.sharedManager resumeEverything];
    });
}

@implementation TGManager

+ (instancetype)sharedManager {
    static TGManager *manager;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        manager = [TGManager new];
    });
    return manager;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _entries = [NSMutableDictionary dictionary];
        _operationQueue = dispatch_queue_create("com.colorblack.tombstoneguard.operations", DISPATCH_QUEUE_SERIAL);
        [self reloadPreferences];
        dispatch_async(_operationQueue, ^{
            [self recoverPersistentProcesses];
        });
    }
    return self;
}

- (void)log:(NSString *)format, ... {
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    BTLog(@"TombstoneGuard.log", self.fileLogging, @"%@", message);
}

- (void)reloadPreferences {
    self.enabled = BTBoolPreference(@"TGEnabled", YES);
    self.selectedApps = BTBundleSetPreference(@"TGSelectedApps");
    self.protectedApps = BTProtectedBundleIdentifiers();
    self.includeSystemApps = BTBoolPreference(@"TGIncludeSystemApps", NO);
    self.respectImmortalizer = BTBoolPreference(@"TGRespectImmortalizer", YES);
    self.respectHelloMemoryStatus = BTBoolPreference(@"TGRespectHelloMemoryStatus", YES);
    self.nativeFreezerEnabled = BTBoolPreference(@"TGNativeFreezer", NO);
    self.fileLogging = BTBoolPreference(@"TGFileLogging", YES);
    self.freezeDelay = MIN(60.0, MAX(3.0, BTDoublePreference(@"TGFreezeDelay", 10.0)));
    [self log:@"event=preferences enabled=%d selected=%lu protected=%lu delay=%.1f native_freezer=%d",
     self.enabled, (unsigned long)self.selectedApps.count, (unsigned long)self.protectedApps.count,
     self.freezeDelay, self.nativeFreezerEnabled];

    for (TGProcessEntry *entry in self.entries.allValues) {
        if (entry.backgrounded && ![self shouldManageProcess:entry.process bundleIdentifier:entry.bundleIdentifier]) {
            [self resumeEntry:entry reason:@"preference_excluded"];
        }
    }
}

- (BOOL)isPlayingAudioForBundle:(NSString *)bundleIdentifier {
    Class mediaClass = objc_getClass("SBMediaController");
    if (!mediaClass || ![mediaClass respondsToSelector:@selector(sharedInstance)]) {
        return NO;
    }
    id controller = [mediaClass sharedInstance];
    if (!controller || ![controller respondsToSelector:@selector(isPlaying)] || ![controller isPlaying]) {
        return NO;
    }
    if (![controller respondsToSelector:@selector(nowPlayingApplication)]) {
        return NO;
    }
    id application = [controller nowPlayingApplication];
    if (![application respondsToSelector:@selector(bundleIdentifier)]) {
        return NO;
    }
    return [[application bundleIdentifier] caseInsensitiveCompare:bundleIdentifier] == NSOrderedSame;
}

- (BOOL)shouldManageProcess:(FBProcess *)process bundleIdentifier:(NSString *)bundleIdentifier {
    NSString *bundle = bundleIdentifier.lowercaseString;
    if (!self.enabled || ![self.selectedApps containsObject:bundle] || [self.protectedApps containsObject:bundle]) {
        return NO;
    }
    if (self.respectImmortalizer && BTIsImmortalizerEnabledBundle(bundle)) {
        return NO;
    }
    if (self.respectHelloMemoryStatus && BTIsHelloMemoryStatusForegroundBundle(bundle)) {
        return NO;
    }
    if ([bundle isEqualToString:@"com.apple.springboard"] || [bundle isEqualToString:@"com.apple.backboardd"]) {
        return NO;
    }
    if (!self.includeSystemApps && [bundle hasPrefix:@"com.apple."]) {
        return NO;
    }
    if (process && [process respondsToSelector:@selector(isApplicationProcess)] && ![process isApplicationProcess]) {
        return NO;
    }
    if (!self.includeSystemApps && process && [process respondsToSelector:@selector(isSystemApplicationProcess)]
        && [process isSystemApplicationProcess]) {
        return NO;
    }
    return YES;
}

- (BOOL)entryStillRepresentsSameProcess:(TGProcessEntry *)entry {
    FBProcess *process = entry.process;
    if (!process || process.pid != entry.pid || entry.pid <= 1 || entry.pid == getpid()) {
        return NO;
    }
    if (![process.bundleIdentifier.lowercaseString isEqualToString:entry.bundleIdentifier.lowercaseString]) {
        return NO;
    }
    if ([process respondsToSelector:@selector(isRunning)] && ![process isRunning]) {
        return NO;
    }
    uint64_t currentStart = BTProcessStartTime(entry.pid);
    return entry.startTime != 0 && currentStart == entry.startTime;
}

- (BOOL)writePersistentRecordForEntry:(TGProcessEntry *)entry {
    NSMutableDictionary *state = [NSMutableDictionary dictionaryWithContentsOfFile:BTFrozenStatePath];
    if (![state isKindOfClass:[NSMutableDictionary class]]) {
        state = [NSMutableDictionary dictionary];
    }
    state[entry.bundleIdentifier] = @{
        @"pid": @(entry.pid),
        @"startTime": @(entry.startTime),
        @"method": @"pid_suspend",
        @"updated": @([NSDate date].timeIntervalSince1970)
    };
    BOOL written = [state writeToFile:BTFrozenStatePath atomically:YES];
    if (!written) {
        [self log:@"event=state_write_failed bundle=%@ pid=%d", entry.bundleIdentifier, entry.pid];
    }
    return written;
}

- (void)clearPersistentBundle:(NSString *)bundleIdentifier pid:(pid_t)pid startTime:(uint64_t)startTime {
    NSMutableDictionary *state = [NSMutableDictionary dictionaryWithContentsOfFile:BTFrozenStatePath];
    if (![state isKindOfClass:[NSMutableDictionary class]]) {
        return;
    }
    NSDictionary *record = state[bundleIdentifier];
    if (record && pid > 0 && [record[@"pid"] intValue] != pid) {
        return;
    }
    if (record && startTime != 0 && [record[@"startTime"] unsignedLongLongValue] != startTime) {
        return;
    }
    [state removeObjectForKey:bundleIdentifier];
    if (state.count) {
        [state writeToFile:BTFrozenStatePath atomically:YES];
    } else {
        [NSFileManager.defaultManager removeItemAtPath:BTFrozenStatePath error:nil];
    }
}

- (void)recoverPersistentProcesses {
    NSDictionary *state = [NSDictionary dictionaryWithContentsOfFile:BTFrozenStatePath];
    if (![state isKindOfClass:[NSDictionary class]]) {
        return;
    }
    for (NSString *bundle in state) {
        NSDictionary *record = state[bundle];
        if (![record isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        pid_t pid = [record[@"pid"] intValue];
        uint64_t expectedStart = [record[@"startTime"] unsignedLongLongValue];
        uint64_t currentStart = BTProcessStartTime(pid);
        BOOL identityMatches = pid > 1 && expectedStart != 0 && currentStart == expectedStart;
        BOOL shouldClear = !identityMatches;
        if (TGResumePID && identityMatches) {
            int result = TGResumePID(pid);
            int recoveryError = errno;
            shouldClear = (result == 0 || recoveryError == ESRCH);
            [self log:@"event=startup_recovery bundle=%@ pid=%d result=%d errno=%d", bundle, pid, result, recoveryError];
        } else {
            [self log:@"event=startup_recovery_skip bundle=%@ pid=%d identity_match=%d", bundle, pid, identityMatches];
        }
        if (shouldClear) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self clearPersistentBundle:bundle pid:pid startTime:expectedStart];
            });
        }
    }
}

- (void)sceneDidUpdate:(FBScene *)scene {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self sceneDidUpdate:scene];
        });
        return;
    }
    FBProcess *process = scene.clientProcess;
    NSString *bundleIdentifier = process.bundleIdentifier;
    FBSSceneSettings *settings = scene.settings;
    if (!process || bundleIdentifier.length == 0 || !settings || process.pid <= 1) {
        return;
    }
    BOOL foreground = [settings isForeground];
    BOOL backgrounded = [settings isBackgrounded];
    if (!foreground && !backgrounded) {
        return;
    }

    NSString *key = bundleIdentifier.lowercaseString;
    TGProcessEntry *entry = self.entries[key];
    if (entry && (entry.process != process || entry.pid != process.pid)) {
        if (entry.pending || entry.inFlight || entry.suspended) {
            [self resumeEntry:entry reason:@"process_replaced"];
        }
        entry = nil;
    }
    if (!entry) {
        entry = [TGProcessEntry new];
        entry.process = process;
        entry.scene = scene;
        entry.bundleIdentifier = key;
        entry.pid = process.pid;
        entry.startTime = BTProcessStartTime(process.pid);
        self.entries[key] = entry;
    }
    entry.scene = scene;

    if (foreground) {
        entry.backgrounded = NO;
        entry.generation += 1;
        entry.pending = NO;
        if (entry.inFlight || entry.suspended) {
            [self resumeEntry:entry reason:@"foreground"];
        }
        return;
    }

    entry.backgrounded = YES;
    if (entry.suspended || entry.inFlight || entry.pending) {
        return;
    }
    if (![self shouldManageProcess:process bundleIdentifier:key]) {
        return;
    }
    if (entry.startTime == 0) {
        entry.startTime = BTProcessStartTime(entry.pid);
    }
    if (entry.startTime == 0) {
        [self log:@"event=freeze_skip reason=no_process_identity bundle=%@ pid=%d", key, entry.pid];
        return;
    }

    entry.pending = YES;
    entry.generation += 1;
    NSUInteger generation = entry.generation;
    [self log:@"event=freeze_scheduled bundle=%@ pid=%d delay=%.1f", key, entry.pid, self.freezeDelay];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self.freezeDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        TGProcessEntry *current = self.entries[key];
        if (current != entry || current.generation != generation || !current.backgrounded || !current.pending) {
            return;
        }
        if (![current.scene.settings isBackgrounded] || [current.scene.settings isForeground]) {
            current.pending = NO;
            return;
        }
        if (![self shouldManageProcess:current.process bundleIdentifier:key]) {
            current.pending = NO;
            return;
        }
        if ([self isPlayingAudioForBundle:key]) {
            current.pending = NO;
            [self log:@"event=freeze_skip reason=audio_playing bundle=%@ pid=%d", key, current.pid];
            return;
        }
        [self freezeEntry:current generation:generation];
    });
}

- (void)freezeEntry:(TGProcessEntry *)entry generation:(NSUInteger)generation {
    entry.pending = NO;
    entry.inFlight = YES;
    if (![self entryStillRepresentsSameProcess:entry]) {
        entry.inFlight = NO;
        [self log:@"event=freeze_skip reason=identity_changed bundle=%@ pid=%d", entry.bundleIdentifier, entry.pid];
        return;
    }
    if (!TGResumePID || !TGSuspendPID) {
        entry.inFlight = NO;
        [self log:@"event=freeze_failed reason=pid_api_unavailable bundle=%@ pid=%d", entry.bundleIdentifier, entry.pid];
        return;
    }
    if (![self writePersistentRecordForEntry:entry]) {
        entry.inFlight = NO;
        return;
    }

    pid_t pid = entry.pid;
    uint64_t startTime = entry.startTime;
    NSString *bundle = entry.bundleIdentifier;
    dispatch_async(self.operationQueue, ^{
        __block BOOL shouldContinue = NO;
        dispatch_sync(dispatch_get_main_queue(), ^{
            TGProcessEntry *current = self.entries[bundle];
            shouldContinue = current == entry && current.generation == generation
                && current.backgrounded && current.inFlight && !current.suspended;
        });
        if (!shouldContinue || BTProcessStartTime(pid) != startTime) {
            dispatch_async(dispatch_get_main_queue(), ^{
                entry.inFlight = NO;
                [self clearPersistentBundle:bundle pid:pid startTime:startTime];
            });
            return;
        }

        errno = 0;
        int result = TGSuspendPID(pid);
        int suspendError = errno;
        int hibernateResult = -1;
        int hibernateError = 0;
        if (result == 0 && self.nativeFreezerEnabled && TGHibernatePID) {
            errno = 0;
            hibernateResult = TGHibernatePID(pid);
            hibernateError = errno;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            entry.inFlight = NO;
            entry.suspended = (result == 0);
            [self log:@"event=%@ bundle=%@ pid=%d result=%d errno=%d hibernate=%d hibernate_errno=%d",
             result == 0 ? @"frozen" : @"freeze_failed", bundle, pid, result, suspendError,
             hibernateResult, hibernateError];
            TGProcessEntry *current = self.entries[bundle];
            if (result != 0) {
                [self clearPersistentBundle:bundle pid:pid startTime:startTime];
            } else if (current != entry || current.generation != generation || !current.backgrounded) {
                [self resumeEntry:entry reason:@"foreground_during_freeze"];
            }
        });
    });
}

- (void)resumeEntry:(TGProcessEntry *)entry reason:(NSString *)reason {
    BOOL hadActivity = entry.pending || entry.inFlight || entry.suspended;
    entry.generation += 1;
    entry.pending = NO;
    entry.backgrounded = NO;
    if (!hadActivity) {
        return;
    }
    pid_t pid = entry.pid;
    uint64_t startTime = entry.startTime;
    NSString *bundle = entry.bundleIdentifier;
    dispatch_async(self.operationQueue, ^{
        int result = -1;
        int resumeError = 0;
        if (TGResumePID && BTProcessStartTime(pid) == startTime) {
            for (int attempt = 0; attempt < 3; attempt++) {
                errno = 0;
                result = TGResumePID(pid);
                resumeError = errno;
                if (result == 0 || resumeError == ESRCH) {
                    break;
                }
                usleep(100000);
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            entry.inFlight = NO;
            if (result == 0 || resumeError == ESRCH || BTProcessStartTime(pid) != startTime) {
                entry.suspended = NO;
                [self clearPersistentBundle:bundle pid:pid startTime:startTime];
            }
            [self log:@"event=resume bundle=%@ pid=%d reason=%@ result=%d errno=%d",
             bundle, pid, reason, result, resumeError];
        });
    });
}

- (void)processDidExit:(FBProcess *)process {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *bundle = process.bundleIdentifier.lowercaseString;
        if (bundle.length == 0) {
            return;
        }
        TGProcessEntry *entry = self.entries[bundle];
        if (entry && entry.process == process) {
            [self.entries removeObjectForKey:bundle];
            [self clearPersistentBundle:bundle pid:entry.pid startTime:entry.startTime];
            [self log:@"event=process_exit bundle=%@ pid=%d", bundle, entry.pid];
        }
    });
}

- (void)resumeEverything {
    for (TGProcessEntry *entry in self.entries.allValues) {
        [self resumeEntry:entry reason:@"recovery_requested"];
    }
    dispatch_async(self.operationQueue, ^{
        [self recoverPersistentProcesses];
    });
}

@end

%hook FBScene

- (void)updateSettings:(id)settings withTransitionContext:(id)context {
    %orig;
    [TGManager.sharedManager sceneDidUpdate:self];
}

- (void)updateSettings:(id)settings withTransitionContext:(id)context completion:(id)completion {
    %orig;
    [TGManager.sharedManager sceneDidUpdate:self];
}

%end

%hook FBProcess

- (void)_queue_processDidExit {
    %orig;
    [TGManager.sharedManager processDidExit:self];
}

%end

%ctor {
    @autoreleasepool {
        if (![NSBundle.mainBundle.bundleIdentifier.lowercaseString isEqualToString:@"com.apple.springboard"]) {
            return;
        }
        TGSuspendPID = (TGPidAction)dlsym(RTLD_DEFAULT, "pid_suspend");
        TGResumePID = (TGPidAction)dlsym(RTLD_DEFAULT, "pid_resume");
        TGHibernatePID = (TGPidAction)dlsym(RTLD_DEFAULT, "pid_hibernate");
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                        TGPreferencesChanged, (__bridge CFStringRef)BTPreferencesChangedNotification,
                                        NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                        TGRecoveryRequested, (__bridge CFStringRef)BTRecoveryNotification,
                                        NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                        TGPreferencesChanged, CFSTR("cn.zqbb.hello.memorystatusd.notif"),
                                        NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                        TGPreferencesChanged, CFSTR("cn.zqbb.hello.memorystatusd.reboot"),
                                        NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        dispatch_async(dispatch_get_main_queue(), ^{
            [TGManager.sharedManager log:@"event=loaded version=0.1.0 suspend_api=%d resume_api=%d hibernate_api=%d",
             TGSuspendPID != NULL, TGResumePID != NULL, TGHibernatePID != NULL];
        });
    }
}

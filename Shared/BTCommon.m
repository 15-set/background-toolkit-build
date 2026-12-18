#import "BTCommon.h"

#import <os/log.h>
#import <string.h>
#import <sys/sysctl.h>
#import <sys/types.h>

NSString *const BTPreferencesDomain = @"com.colorblack.backgroundtoolkit";
NSString *const BTPreferencesChangedNotification = @"com.colorblack.backgroundtoolkit/prefsChanged";
NSString *const BTRecoveryNotification = @"com.colorblack.tombstoneguard/recovery";
NSString *const BTFrozenStatePath = @"/var/mobile/Library/Preferences/com.colorblack.tombstoneguard.frozen.plist";

id BTPreference(NSString *key) {
    CFTypeRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                 (__bridge CFStringRef)BTPreferencesDomain);
    return CFBridgingRelease(value);
}

BOOL BTBoolPreference(NSString *key, BOOL fallback) {
    id value = BTPreference(key);
    return value ? [value boolValue] : fallback;
}

double BTDoublePreference(NSString *key, double fallback) {
    id value = BTPreference(key);
    return value ? [value doubleValue] : fallback;
}

static NSSet<NSString *> *BTNormalizedBundleSet(id value) {
    NSMutableSet<NSString *> *result = [NSMutableSet set];
    if ([value isKindOfClass:[NSArray class]] || [value isKindOfClass:[NSSet class]]) {
        for (id item in (id<NSFastEnumeration>)value) {
            if ([item isKindOfClass:[NSString class]] && [item length] > 0) {
                [result addObject:[item lowercaseString]];
            }
        }
    } else if ([value isKindOfClass:[NSDictionary class]]) {
        for (id key in (NSDictionary *)value) {
            id selected = ((NSDictionary *)value)[key];
            if ([key isKindOfClass:[NSString class]] && [selected boolValue]) {
                [result addObject:[key lowercaseString]];
            }
        }
    }
    return result;
}

NSSet<NSString *> *BTBundleSetPreference(NSString *key) {
    return BTNormalizedBundleSet(BTPreference(key));
}

BOOL BTIsImmortalizerEnabledBundle(NSString *bundleIdentifier) {
    if (![NSBundle.mainBundle.bundleIdentifier.lowercaseString isEqualToString:@"com.apple.springboard"]) {
        return NO;
    }
    NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:@"com.sergy.immortalizer.prefs"];
    BOOL enabled = [prefs objectForKey:@"isEnabled"] ? [prefs boolForKey:@"isEnabled"] : YES;
    if (!enabled) {
        return NO;
    }
    NSArray *items = [NSUserDefaults.standardUserDefaults arrayForKey:@"ImmortalForegroundBundleIDs"];
    return [BTNormalizedBundleSet(items) containsObject:bundleIdentifier.lowercaseString];
}

BOOL BTIsHelloMemoryStatusForegroundBundle(NSString *bundleIdentifier) {
    NSDictionary *configuration = [NSDictionary dictionaryWithContentsOfFile:
                                   @"/var/mobile/zqbb/cn.zqbb.hello.memorystatus.plist"];
    NSDictionary *appList = [configuration isKindOfClass:[NSDictionary class]] ? configuration[@"applist"] : nil;
    if (![appList isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    for (id key in appList) {
        if (![key isKindOfClass:[NSString class]]
            || [key caseInsensitiveCompare:bundleIdentifier] != NSOrderedSame) {
            continue;
        }
        id record = appList[key];
        return [record isKindOfClass:[NSDictionary class]] && [record[@"wantsForeground"] boolValue];
    }
    return NO;
}

NSSet<NSString *> *BTProtectedBundleIdentifiers(void) {
    return BTBundleSetPreference(@"ProtectedApps");
}

uint64_t BTProcessStartTime(pid_t pid) {
    if (pid <= 0) {
        return 0;
    }
    int mib[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
    struct kinfo_proc processInfo;
    size_t size = sizeof(processInfo);
    memset(&processInfo, 0, sizeof(processInfo));
    if (sysctl(mib, 4, &processInfo, &size, NULL, 0) != 0 || size < sizeof(processInfo)) {
        return 0;
    }
    struct timeval start = processInfo.kp_proc.p_starttime;
    if (start.tv_sec <= 0) {
        return 0;
    }
    return ((uint64_t)start.tv_sec * 1000000ULL) + (uint64_t)start.tv_usec;
}

void BTLog(NSString *logName, BOOL fileEnabled, NSString *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);

    os_log_with_type(os_log_create("com.colorblack.backgroundtoolkit", logName.UTF8String),
                     OS_LOG_TYPE_INFO, "%{public}@", message);
    if (!fileEnabled) {
        return;
    }

    static dispatch_queue_t logQueue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        logQueue = dispatch_queue_create("com.colorblack.backgroundtoolkit.log", DISPATCH_QUEUE_SERIAL);
    });
    dispatch_async(logQueue, ^{
        @autoreleasepool {
            NSString *directory = @"/var/mobile/Library/Logs";
            NSString *path = [directory stringByAppendingPathComponent:logName];
            [NSFileManager.defaultManager createDirectoryAtPath:directory
                                    withIntermediateDirectories:YES attributes:nil error:nil];
            if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
                [NSFileManager.defaultManager createFileAtPath:path contents:nil attributes:nil];
            }
            unsigned long long fileSize = [[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil]
                                           fileSize];
            if (fileSize > 512 * 1024) {
                NSString *oldPath = [[path stringByDeletingPathExtension] stringByAppendingString:@".old.log"];
                [NSFileManager.defaultManager removeItemAtPath:oldPath error:nil];
                [NSFileManager.defaultManager moveItemAtPath:path toPath:oldPath error:nil];
                [NSFileManager.defaultManager createFileAtPath:path contents:nil attributes:nil];
            }
            NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
            if (!handle) {
                return;
            }
            [handle seekToEndOfFile];
            NSString *line = [NSString stringWithFormat:@"%@ pid=%d %@\n",
                              [NSDate date], getpid(), message];
            [handle writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
            [handle closeFile];
        }
    });
}

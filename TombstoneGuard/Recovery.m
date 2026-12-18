#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <errno.h>
#import <string.h>
#import <sys/sysctl.h>

typedef int (*TGPidAction)(int);

static uint64_t TGProcessStartTime(pid_t pid) {
    int mib[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
    struct kinfo_proc info;
    size_t size = sizeof(info);
    memset(&info, 0, sizeof(info));
    if (pid <= 1 || sysctl(mib, 4, &info, &size, NULL, 0) != 0 || size < sizeof(info)) {
        return 0;
    }
    return (uint64_t)info.kp_proc.p_starttime.tv_sec * 1000000ULL
        + (uint64_t)info.kp_proc.p_starttime.tv_usec;
}

int main(void) {
    @autoreleasepool {
        NSString *path = @"/var/mobile/Library/Preferences/com.colorblack.tombstoneguard.frozen.plist";
        NSMutableDictionary *state = [NSMutableDictionary dictionaryWithContentsOfFile:path];
        if (![state isKindOfClass:[NSMutableDictionary class]] || state.count == 0) {
            return 0;
        }
        TGPidAction resumePID = (TGPidAction)dlsym(RTLD_DEFAULT, "pid_resume");
        if (!resumePID) {
            fprintf(stderr, "TombstoneGuardRecovery: pid_resume is unavailable\n");
            return 1;
        }
        int failures = 0;
        for (NSString *bundle in state.allKeys) {
            NSDictionary *record = state[bundle];
            pid_t pid = [record[@"pid"] intValue];
            uint64_t expectedStart = [record[@"startTime"] unsignedLongLongValue];
            if (expectedStart != 0 && TGProcessStartTime(pid) == expectedStart) {
                if (resumePID(pid) != 0 && errno != ESRCH) {
                    fprintf(stderr, "TombstoneGuardRecovery: %s (%d): %s\n", bundle.UTF8String, pid, strerror(errno));
                    failures++;
                    continue;
                }
            }
            [state removeObjectForKey:bundle];
        }
        if (state.count) {
            [state writeToFile:path atomically:YES];
        } else {
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        }
        return failures ? 1 : 0;
    }
}

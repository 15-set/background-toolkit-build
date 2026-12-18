#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const BTPreferencesDomain;
extern NSString *const BTPreferencesChangedNotification;
extern NSString *const BTRecoveryNotification;
extern NSString *const BTFrozenStatePath;

id _Nullable BTPreference(NSString *key);
BOOL BTBoolPreference(NSString *key, BOOL fallback);
double BTDoublePreference(NSString *key, double fallback);
NSSet<NSString *> *BTBundleSetPreference(NSString *key);
NSSet<NSString *> *BTProtectedBundleIdentifiers(void);
BOOL BTIsImmortalizerEnabledBundle(NSString *bundleIdentifier);
uint64_t BTProcessStartTime(pid_t pid);
void BTLog(NSString *logName, BOOL fileEnabled, NSString *format, ...) NS_FORMAT_FUNCTION(3, 4);

NS_ASSUME_NONNULL_END

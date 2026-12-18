#import "TGRootListController.h"

static NSString *const TGDomain = @"com.colorblack.backgroundtoolkit";
static NSString *const TGChanged = @"com.colorblack.backgroundtoolkit/prefsChanged";
static NSString *const TGRecovery = @"com.colorblack.tombstoneguard/recovery";

@implementation TGRootListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"墓碑休眠守护";
    if (self.specifiers.count == 0) {
        self.specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [super setPreferenceValue:value specifier:specifier];
    CFPreferencesAppSynchronize((__bridge CFStringRef)TGDomain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)TGChanged, NULL, NULL, true);
}

- (void)resumeAllNow {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)TGRecovery, NULL, NULL, true);
}

@end

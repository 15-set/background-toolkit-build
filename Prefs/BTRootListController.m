#import "BTRootListController.h"

static NSString *const BTDomain = @"com.colorblack.backgroundtoolkit";
static NSString *const BTChanged = @"com.colorblack.backgroundtoolkit/prefsChanged";
static NSString *const BTRecovery = @"com.colorblack.tombstoneguard/recovery";

@implementation BTRootListController {
    NSArray *_btSpecifiers;
}

- (NSArray *)specifiers {
    if (!_btSpecifiers) {
        _btSpecifiers = [[self loadSpecifiersFromPlistName:@"Root" target:self] copy];
    }
    return _btSpecifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"后台与内存工具";
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [super setPreferenceValue:value specifier:specifier];
    CFPreferencesAppSynchronize((__bridge CFStringRef)BTDomain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)BTChanged, NULL, NULL, true);
}

- (void)resumeAllNow {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)BTRecovery, NULL, NULL, true);
}

@end

#import "MBRootListController.h"

static NSString *const MBDomain = @"com.colorblack.backgroundtoolkit";
static NSString *const MBChanged = @"com.colorblack.backgroundtoolkit/prefsChanged";

@implementation MBRootListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"运行内存优化";
    if (self.specifiers.count == 0) {
        self.specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [super setPreferenceValue:value specifier:specifier];
    CFPreferencesAppSynchronize((__bridge CFStringRef)MBDomain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)MBChanged, NULL, NULL, true);
}

@end

// MiKeepAlive - Vòng 1 (dò): chỉ hiện 1 hộp thoại khi app mở xong.
// Không hook, không Substrate, không đụng đăng nhập/mạng/dữ liệu của app.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreLocation/CoreLocation.h>

static BOOL MKAShown = NO;
static NSInteger MKAAttempts = 0;

static UIViewController *MKATopViewController(void) {
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        if (scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *candidate in ((UIWindowScene *)scene).windows) {
            if (candidate.isKeyWindow) { window = candidate; break; }
            if (!window && !candidate.hidden) window = candidate;
        }
        if (window) break;
    }
    UIViewController *top = window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if ([top isKindOfClass:[UINavigationController class]]) {
        top = ((UINavigationController *)top).visibleViewController ?: top;
    } else if ([top isKindOfClass:[UITabBarController class]]) {
        top = ((UITabBarController *)top).selectedViewController ?: top;
    }
    while (top.presentedViewController) top = top.presentedViewController;
    return top;
}

static NSString *MKALocationStatusText(CLAuthorizationStatus status) {
    switch (status) {
        case kCLAuthorizationStatusNotDetermined: return @"notDetermined (chưa hỏi)";
        case kCLAuthorizationStatusRestricted: return @"restricted (bị hạn chế)";
        case kCLAuthorizationStatusDenied: return @"denied (đã từ chối)";
        case kCLAuthorizationStatusAuthorizedAlways: return @"authorizedAlways (luôn luôn)";
        case kCLAuthorizationStatusAuthorizedWhenInUse: return @"authorizedWhenInUse (khi dùng app)";
        default: return [NSString stringWithFormat:@"không rõ (%ld)", (long)status];
    }
}

static void MKAShowProbe(void) {
    if (MKAShown) return;
    UIViewController *top = MKATopViewController();
    if (!top || top.view.window == nil || [top isKindOfClass:[UIAlertController class]]) {
        if (++MKAAttempts <= 20) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ MKAShowProbe(); });
        }
        return;
    }
    MKAShown = YES;

    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    id modes = info[@"UIBackgroundModes"];
    NSString *modesText = @"(không có / trống)";
    if ([modes isKindOfClass:[NSArray class]] && [(NSArray *)modes count] > 0) {
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        for (id item in (NSArray *)modes) {
            [parts addObject:[item isKindOfClass:[NSString class]] ? item : [item description]];
        }
        modesText = [parts componentsJoinedByString:@", "];
    } else if (modes != nil) {
        modesText = [modes description];
    }

    NSString *version = info[@"CFBundleShortVersionString"];
    if (![version isKindOfClass:[NSString class]] || version.length == 0) version = @"?";
    NSString *build = info[@"CFBundleVersion"];
    if (![build isKindOfClass:[NSString class]] || build.length == 0) build = @"?";

    CLLocationManager *manager = [[CLLocationManager alloc] init];
    NSString *locationText = MKALocationStatusText(manager.authorizationStatus);

    NSString *message = [NSString stringWithFormat:
        @"Phiên bản app: %@ (build %@)\n\nUIBackgroundModes:\n%@\n\nQuyền vị trí: %@",
        version, build, modesText, locationText];

    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"MiKeepAlive - Vòng 1 (dò)"
                         message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [top presentViewController:alert animated:YES completion:nil];
}

__attribute__((constructor))
static void MKAInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                                       dispatch_get_main_queue(), ^{ MKAShowProbe(); });
                    }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ MKAShowProbe(); });
    });
}

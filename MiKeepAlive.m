// MiKeepAlive - Vòng 2 (giữ sống bằng audio), giao diện log đẹp.
// Chỉ phát vòng im lặng khi app ở nền; foreground thì dừng.
// Playback + mixWithOthers. Không Now Playing, không remote command.
// Không hook, không Substrate, không location, không đụng đăng nhập/mạng/dữ liệu.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>

static const unsigned long long MKALogMaxBytes = 200 * 1024;

@interface MKAController : NSObject <AVAudioPlayerDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, strong) AVAudioPlayer *player;
@property (nonatomic, strong) dispatch_source_t checkTimer;
@property (nonatomic, strong) dispatch_source_t heartbeatTimer;
@property (nonatomic, assign) BOOL standingDown;
@property (nonatomic, assign) BOOL interrupted;
+ (instancetype)shared;
- (void)start;
- (void)log:(NSString *)format, ... NS_FORMAT_FUNCTION(1, 2);
@end

@implementation MKAController

+ (instancetype)shared {
    static MKAController *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[MKAController alloc] init]; });
    return instance;
}

#pragma mark - Log

- (NSString *)logPath {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"mikeepalive.log"];
}

- (void)log:(NSString *)format, ... {
    @try {
        va_list args;
        va_start(args, format);
        NSString *body = [[NSString alloc] initWithFormat:format arguments:args];
        va_end(args);
        NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"yyyy-MM-dd HH:mm:ss";
        fmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        NSString *line = [NSString stringWithFormat:@"%@ %@\n", [fmt stringFromDate:[NSDate date]], body];
        @synchronized (self) {
            NSString *path = [self logPath];
            NSFileManager *fm = NSFileManager.defaultManager;
            if (![fm fileExistsAtPath:path]) {
                [fm createFileAtPath:path contents:nil attributes:nil];
            }
            NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
            unsigned long long size = [attrs[NSFileSize] unsignedLongLongValue];
            if (size > MKALogMaxBytes) {
                NSData *data = [NSData dataWithContentsOfFile:path];
                NSUInteger keep = 100 * 1024;
                if (data.length > keep) {
                    data = [data subdataWithRange:NSMakeRange(data.length - keep, keep)];
                    NSUInteger nl = 0;
                    const char *bytes = data.bytes;
                    while (nl < data.length && bytes[nl] != '\n') nl++;
                    if (nl + 1 < data.length) {
                        data = [data subdataWithRange:NSMakeRange(nl + 1, data.length - nl - 1)];
                    }
                }
                [data writeToFile:path atomically:YES];
            }
            NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
            if (handle) {
                [handle seekToEndOfFile];
                [handle writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
                [handle closeFile];
            }
        }
    } @catch (NSException *e) {
        // Ghi log lỗi thì bỏ qua, tuyệt đối không crash app.
    }
}

#pragma mark - Trạng thái

- (NSString *)stateText {
    switch (UIApplication.sharedApplication.applicationState) {
        case UIApplicationStateActive: return @"active";
        case UIApplicationStateInactive: return @"inactive";
        case UIApplicationStateBackground: return @"background";
    }
    return @"?";
}

// App đang tự dùng audio kiểu ghi âm / thoại thì không giành session.
- (BOOL)appUsingAudioForRecordOrCall {
    AVAudioSession *session = AVAudioSession.sharedInstance;
    NSString *category = session.category;
    NSString *mode = session.mode;
    if ([category isEqualToString:AVAudioSessionCategoryRecord] ||
        [category isEqualToString:AVAudioSessionCategoryPlayAndRecord]) return YES;
    if ([mode isEqualToString:AVAudioSessionModeVoiceChat] ||
        [mode isEqualToString:AVAudioSessionModeVideoChat]) return YES;
    return NO;
}

#pragma mark - Player im lặng tạo trong code

- (NSData *)silentWavData {
    const uint32_t sampleRate = 8000;
    const uint32_t seconds = 1;
    const uint16_t channels = 1;
    const uint16_t bits = 16;
    uint32_t dataBytes = sampleRate * seconds * channels * (bits / 8);
    NSMutableData *data = [NSMutableData dataWithCapacity:44 + dataBytes];
    void (^append32)(uint32_t) = ^(uint32_t v) { [data appendBytes:&v length:4]; };
    void (^append16)(uint16_t) = ^(uint16_t v) { [data appendBytes:&v length:2]; };
    [data appendBytes:"RIFF" length:4]; append32(36 + dataBytes);
    [data appendBytes:"WAVE" length:4];
    [data appendBytes:"fmt " length:4]; append32(16); append16(1); append16(channels);
    append32(sampleRate); append32(sampleRate * channels * (bits / 8));
    append16(channels * (bits / 8)); append16(bits);
    [data appendBytes:"data" length:4]; append32(dataBytes);
    [data increaseLengthBy:dataBytes]; // toàn mẫu 0 = im lặng
    return data;
}

- (BOOL)ensurePlayer {
    if (self.player) return YES;
    NSError *error = nil;
    AVAudioPlayer *player = [[AVAudioPlayer alloc] initWithData:[self silentWavData] error:&error];
    if (!player) {
        [self log:@"LỖI tạo player: %@", error.localizedDescription ?: @"?"];
        return NO;
    }
    player.numberOfLoops = -1;
    player.volume = 0.01;
    player.delegate = self;
    [player prepareToPlay];
    self.player = player;
    return YES;
}

#pragma mark - Bật / tắt

- (void)startSilentLoopWithReason:(NSString *)reason {
    @try {
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateBackground) return;
        if (self.player.isPlaying) return;
        if ([self appUsingAudioForRecordOrCall]) {
            if (!self.standingDown) {
                self.standingDown = YES;
                [self log:@"App đang tự dùng audio (category=%@ mode=%@), không giành session",
                     AVAudioSession.sharedInstance.category, AVAudioSession.sharedInstance.mode];
            }
            return;
        }
        self.standingDown = NO;
        AVAudioSession *session = AVAudioSession.sharedInstance;
        NSError *error = nil;
        BOOL needCategory = ![session.category isEqualToString:AVAudioSessionCategoryPlayback] ||
            (session.categoryOptions & AVAudioSessionCategoryOptionMixWithOthers) == 0;
        if (needCategory &&
            ![session setCategory:AVAudioSessionCategoryPlayback
                      withOptions:AVAudioSessionCategoryOptionMixWithOthers
                            error:&error]) {
            [self log:@"LỖI setCategory playback+mixWithOthers: %@", error.localizedDescription ?: @"?"];
            return;
        }
        error = nil;
        if (![session setActive:YES error:&error]) {
            [self log:@"LỖI setActive session: %@", error.localizedDescription ?: @"?"];
            return;
        }
        if (![self ensurePlayer]) return;
        if ([self.player play]) {
            [self log:@"Phát vòng im lặng (%@)", reason];
        } else {
            [self log:@"LỖI player.play trả về NO (%@)", reason];
        }
    } @catch (NSException *e) {
        [self log:@"LỖI ngoại lệ khi bật vòng im lặng: %@", e.reason ?: e.name];
    }
}

- (void)stopSilentLoopWithReason:(NSString *)reason {
    @try {
        BOOL wasPlaying = self.player.isPlaying;
        if (wasPlaying) [self.player stop];
        AVAudioSession *session = AVAudioSession.sharedInstance;
        if (wasPlaying &&
            [session.category isEqualToString:AVAudioSessionCategoryPlayback] &&
            [session.mode isEqualToString:AVAudioSessionModeDefault] &&
            ![self appUsingAudioForRecordOrCall]) {
            NSError *error = nil;
            [session setActive:NO
                   withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                         error:&error];
            if (error) [self log:@"LỖI tắt session: %@", error.localizedDescription];
        }
        if (wasPlaying) [self log:@"Dừng vòng im lặng (%@)", reason];
    } @catch (NSException *e) {
        [self log:@"LỖI ngoại lệ khi dừng vòng im lặng: %@", e.reason ?: e.name];
    }
}

#pragma mark - Kiểm tra định kỳ + nhịp sống

- (void)periodicCheck {
    @try {
        UIApplicationState state = UIApplication.sharedApplication.applicationState;
        if (state == UIApplicationStateBackground && !self.player.isPlaying && !self.interrupted) {
            [self startSilentLoopWithReason:@"kiểm tra định kỳ 60 giây, player đang dừng"];
        } else if (state == UIApplicationStateActive && self.player.isPlaying) {
            [self stopSilentLoopWithReason:@"kiểm tra định kỳ, app ở foreground"];
        }
    } @catch (NSException *e) {
        [self log:@"LỖI ngoại lệ kiểm tra định kỳ: %@", e.reason ?: e.name];
    }
}

- (void)heartbeat {
    [self log:@"Nhịp sống: state=%@ player=%@ category=%@",
         [self stateText], self.player.isPlaying ? @"đang phát" : @"dừng",
         AVAudioSession.sharedInstance.category];
}

- (dispatch_source_t)timerWithInterval:(NSTimeInterval)interval handler:(void (^)(void))handler {
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                                      dispatch_get_main_queue());
    dispatch_source_set_timer(timer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(interval * NSEC_PER_SEC)),
                              (uint64_t)(interval * NSEC_PER_SEC),
                              (uint64_t)(5 * NSEC_PER_SEC));
    dispatch_source_set_event_handler(timer, handler);
    dispatch_resume(timer);
    return timer;
}

#pragma mark - Xem log bằng chạm 3 ngón

- (UIViewController *)topViewController {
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
    return top;
}

- (void)attachGesture {
    @try {
        UIViewController *top = [self topViewController];
        UIWindow *window = top.view.window;
        if (!window) return;
        for (UIGestureRecognizer *existing in window.gestureRecognizers) {
            if (existing.delegate == self &&
                [existing isKindOfClass:[UITapGestureRecognizer class]] &&
                ((UITapGestureRecognizer *)existing).numberOfTouchesRequired == 3) return;
        }
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
            initWithTarget:self action:@selector(showLog)];
        tap.numberOfTouchesRequired = 3;
        tap.cancelsTouchesInView = NO;
        tap.delegate = self;
        [window addGestureRecognizer:tap];
    } @catch (NSException *e) {
        [self log:@"LỖI gắn cử chỉ 3 ngón: %@", e.reason ?: e.name];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

- (NSAttributedString *)coloredLogText:(NSString *)text {
    NSMutableAttributedString *result = [[NSMutableAttributedString alloc] init];
    UIFont *font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    UIFont *bold = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightSemibold];
    UIColor *gray = [UIColor colorWithWhite:0.55 alpha:1];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (line.length == 0) continue;
        UIColor *color = [UIColor colorWithWhite:0.92 alpha:1];
        UIFont *lineFont = font;
        if ([line containsString:@"LỖI"]) color = [UIColor colorWithRed:1 green:0.45 blue:0.45 alpha:1];
        else if ([line containsString:@"gián đoạn"] || [line containsString:@"không giành"])
            color = [UIColor colorWithRed:1 green:0.72 blue:0.35 alpha:1];
        else if ([line containsString:@"Phát vòng"])
            color = [UIColor colorWithRed:0.45 green:0.95 blue:0.6 alpha:1];
        else if ([line containsString:@"Nhịp sống"]) color = gray;
        else if ([line containsString:@"Khởi động"]) lineFont = bold;
        else if ([line containsString:@"Vào nền"] || [line containsString:@"Về foreground"] ||
                 [line containsString:@"Dừng vòng"])
            color = [UIColor colorWithRed:0.55 green:0.8 blue:1 alpha:1];
        if (line.length > 20) {
            [result appendAttributedString:[[NSAttributedString alloc]
                initWithString:[line substringToIndex:20]
                    attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: gray}]];
            [result appendAttributedString:[[NSAttributedString alloc]
                initWithString:[[line substringFromIndex:20] stringByAppendingString:@"\n"]
                    attributes:@{NSFontAttributeName: lineFont, NSForegroundColorAttributeName: color}]];
        } else {
            [result appendAttributedString:[[NSAttributedString alloc]
                initWithString:[line stringByAppendingString:@"\n"]
                    attributes:@{NSFontAttributeName: lineFont, NSForegroundColorAttributeName: color}]];
        }
    }
    return result;
}

- (void)showLog {
    @try {
        UIViewController *top = [self topViewController];
        if (!top || top.view.window == nil) return;
        NSString *text = [NSString stringWithContentsOfFile:[self logPath]
                                                   encoding:NSUTF8StringEncoding error:nil];
        if (!text) text = @"(chưa có log)";
        if (text.length > 20000) text = [text substringFromIndex:text.length - 20000];

        UIColor *bg = [UIColor colorWithRed:0.04 green:0.07 blue:0.13 alpha:1];
        UIColor *bar = [UIColor colorWithRed:0.08 green:0.12 blue:0.22 alpha:1];
        UIViewController *vc = [[UIViewController alloc] init];
        vc.view.backgroundColor = bg;
        vc.modalPresentationStyle = UIModalPresentationFullScreen;

        UIView *header = [[UIView alloc] init];
        header.backgroundColor = bar;
        header.translatesAutoresizingMaskIntoConstraints = NO;
        [vc.view addSubview:header];

        UILabel *title = [[UILabel alloc] init];
        title.text = @"MiKeepAlive · Log";
        title.font = [UIFont systemFontOfSize:18 weight:UIFontWeightBold];
        title.textColor = UIColor.whiteColor;
        title.translatesAutoresizingMaskIntoConstraints = NO;
        [header addSubview:title];

        UILabel *status = [[UILabel alloc] init];
        status.text = [NSString stringWithFormat:@"%@ · player %@",
                       [self stateText], self.player.isPlaying ? @"đang phát" : @"dừng"];
        status.font = [UIFont systemFontOfSize:13];
        status.textColor = [UIColor colorWithWhite:0.7 alpha:1];
        status.translatesAutoresizingMaskIntoConstraints = NO;
        [header addSubview:status];

        UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
        [close setTitle:@"Đóng" forState:UIControlStateNormal];
        close.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
        [close setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        close.backgroundColor = [UIColor colorWithRed:0.15 green:0.45 blue:0.95 alpha:1];
        close.layer.cornerRadius = 16;
        close.translatesAutoresizingMaskIntoConstraints = NO;
        [close addTarget:self action:@selector(closeLog:) forControlEvents:UIControlEventTouchUpInside];
        [header addSubview:close];

        UITextView *textView = [[UITextView alloc] init];
        textView.editable = NO;
        textView.backgroundColor = bg;
        textView.attributedText = [self coloredLogText:text];
        textView.textContainerInset = UIEdgeInsetsMake(12, 8, 24, 8);
        textView.translatesAutoresizingMaskIntoConstraints = NO;
        [vc.view addSubview:textView];

        UILayoutGuide *safe = vc.view.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[
            [header.topAnchor constraintEqualToAnchor:vc.view.topAnchor],
            [header.leadingAnchor constraintEqualToAnchor:vc.view.leadingAnchor],
            [header.trailingAnchor constraintEqualToAnchor:vc.view.trailingAnchor],
            [header.bottomAnchor constraintEqualToAnchor:safe.topAnchor constant:64],
            [title.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
            [title.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
            [status.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
            [status.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:2],
            [close.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
            [close.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
            [close.widthAnchor constraintEqualToConstant:76],
            [close.heightAnchor constraintEqualToConstant:36],
            [textView.topAnchor constraintEqualToAnchor:header.bottomAnchor],
            [textView.leadingAnchor constraintEqualToAnchor:vc.view.leadingAnchor],
            [textView.trailingAnchor constraintEqualToAnchor:vc.view.trailingAnchor],
            [textView.bottomAnchor constraintEqualToAnchor:vc.view.bottomAnchor],
        ]];
        [top presentViewController:vc animated:YES completion:^{
            [textView scrollRangeToVisible:NSMakeRange(textView.text.length, 0)];
        }];
    } @catch (NSException *e) {
        [self log:@"LỖI hiện log: %@", e.reason ?: e.name];
    }
}

- (void)closeLog:(UIButton *)sender {
    UIViewController *vc = (UIViewController *)sender.nextResponder;
    while (vc && ![vc isKindOfClass:[UIViewController class]]) vc = (UIViewController *)vc.nextResponder;
    [vc dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - Khởi động + thông báo hệ thống

- (void)start {
    @try {
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        [nc addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
            [self log:@"App mở xong (didFinishLaunching), state=%@", [self stateText]];
            if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
                [self startSilentLoopWithReason:@"iOS mở app ngầm"];
            }
            [self attachGesture];
        }];
        [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
            [self log:@"Vào nền"];
            [self startSilentLoopWithReason:@"vào nền"];
        }];
        [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
            [self log:@"Về foreground"];
            [self stopSilentLoopWithReason:@"về foreground"];
        }];
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
            [self attachGesture];
            if (self.player.isPlaying) [self stopSilentLoopWithReason:@"app active ở foreground"];
        }];
        [nc addObserverForName:AVAudioSessionInterruptionNotification
                        object:AVAudioSession.sharedInstance
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
            AVAudioSessionInterruptionType type =
                [note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
            if (type == AVAudioSessionInterruptionTypeBegan) {
                self.interrupted = YES;
                [self log:@"Bị gián đoạn audio (interruption began)"];
            } else if (type == AVAudioSessionInterruptionTypeEnded) {
                self.interrupted = NO;
                [self log:@"Hết gián đoạn audio, phát lại nếu đang ở nền"];
                [self startSilentLoopWithReason:@"hết gián đoạn"];
            }
        }];
        [nc addObserverForName:AVAudioSessionMediaServicesWereResetNotification
                        object:AVAudioSession.sharedInstance
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
            [self log:@"mediaServicesWereReset, tạo lại player"];
            self.player = nil;
            [self startSilentLoopWithReason:@"mediaServicesWereReset"];
        }];
        [nc addObserverForName:AVAudioSessionRouteChangeNotification
                        object:AVAudioSession.sharedInstance
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
            [self log:@"Đổi đường audio (route change)"];
            if (!self.player.isPlaying && !self.interrupted) {
                [self startSilentLoopWithReason:@"route change, player đang dừng"];
            }
        }];

        NSDictionary *info = NSBundle.mainBundle.infoDictionary;
        [self log:@"Khởi động MiKeepAlive vòng 2 (log đẹp), app %@ (build %@), state=%@",
             info[@"CFBundleShortVersionString"] ?: @"?", info[@"CFBundleVersion"] ?: @"?",
             [self stateText]];

        __weak MKAController *weakSelf = self;
        self.checkTimer = [self timerWithInterval:60 handler:^{ [weakSelf periodicCheck]; }];
        self.heartbeatTimer = [self timerWithInterval:300 handler:^{ [weakSelf heartbeat]; }];

        // iOS mở app ngầm (Bluetooth): constructor chạy khi app đã ở nền,
        // không chờ người dùng mở app.
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
            [self startSilentLoopWithReason:@"khởi động đã ở nền (mở ngầm)"];
        }
        for (NSNumber *delay in @[@2, @10]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground &&
                    !self.player.isPlaying && !self.interrupted) {
                    [self startSilentLoopWithReason:@"kiểm tra sau khởi động, app ở nền"];
                }
                [self attachGesture];
            });
        }
    } @catch (NSException *e) {
        [self log:@"LỖI ngoại lệ khởi động: %@", e.reason ?: e.name];
    }
}

#pragma mark - AVAudioPlayerDelegate

- (void)audioPlayerDecodeErrorDidOccur:(AVAudioPlayer *)player error:(NSError *)error {
    [self log:@"LỖI giải mã player: %@", error.localizedDescription ?: @"?"];
    self.player = nil;
    [self startSilentLoopWithReason:@"lỗi giải mã, tạo lại player"];
}

@end

__attribute__((constructor))
static void MKAInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[MKAController shared] start];
    });
}

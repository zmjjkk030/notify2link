// SPDX-License-Identifier: GPL-3.0-or-later
//
// NotifyLink.app —— 在 iDroid 里接收宿主手机的通知，发成 iOS 本地通知。
//
// 传输：TCP 到 127.0.0.1:8765（host 端是 Android 的小 APK）。
// iDroid 的 guest 网络直通宿主 socket（kernel/bsd_net.cpp:2654），
// 所以 127.0.0.1 命中的是 Android 上的监听端口，不需要局域网。
//
// 保活：UIBackgroundModes = audio + 循环播放 1 秒 8-bit 静音。
// iOS 挂起后台 app，socket 就断，这是自签应用才敢用的老办法，代价是耗电。

#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#import <AVFoundation/AVFoundation.h>
#include <string.h>

static NSString *const kHostKey = @"host";
static NSString *const kPortKey = @"port";
static NSString *const kAutoKey = @"auto";

#pragma mark - 静音 WAV

static NSData *IDMakeSilentWAV(void) {
  const uint32_t sampleRate = 8000, seconds = 1, channels = 1, bits = 8;
  const uint32_t dataBytes = sampleRate * channels * (bits / 8) * seconds;
  NSMutableData *data = [NSMutableData dataWithCapacity:44 + dataBytes];
  uint32_t u32;
  uint16_t u16;

  [data appendBytes:"RIFF" length:4];
  u32 = 36 + dataBytes; [data appendBytes:&u32 length:4];
  [data appendBytes:"WAVEfmt " length:8];
  u32 = 16; [data appendBytes:&u32 length:4];
  u16 = 1; [data appendBytes:&u16 length:2];                    // PCM
  u16 = (uint16_t)channels; [data appendBytes:&u16 length:2];
  u32 = sampleRate; [data appendBytes:&u32 length:4];
  u32 = sampleRate * channels * (bits / 8); [data appendBytes:&u32 length:4];
  u16 = (uint16_t)(channels * (bits / 8)); [data appendBytes:&u16 length:2];
  u16 = (uint16_t)bits; [data appendBytes:&u16 length:2];
  [data appendBytes:"data" length:4];
  u32 = dataBytes; [data appendBytes:&u32 length:4];

  NSMutableData *silence = [NSMutableData dataWithLength:dataBytes];
  memset(silence.mutableBytes, 0x80, dataBytes);                // 8-bit PCM 静音
  [data appendData:silence];
  return data;
}

@interface IDKeepAlive : NSObject
+ (void)start;
+ (void)stop;
@end

@implementation IDKeepAlive {
  AVAudioPlayer *_player;
}

+ (IDKeepAlive *)shared {
  static IDKeepAlive *shared;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ shared = [self new]; });
  return shared;
}

+ (void)start { [[self shared] start]; }
+ (void)stop { [[self shared] stop]; }

- (void)start {
  if (_player.playing) return;
  AVAudioSession *session = [AVAudioSession sharedInstance];
  [session setCategory:AVAudioSessionCategoryPlayback
           withOptions:AVAudioSessionCategoryOptionMixWithOthers
                 error:NULL];
  [session setActive:YES error:NULL];
  NSError *err = nil;
  _player = [[AVAudioPlayer alloc] initWithData:IDMakeSilentWAV() error:&err];
  if (!_player) return;
  _player.numberOfLoops = -1;
  _player.volume = 0;
  [_player play];
}

- (void)stop {
  [_player stop];
  _player = nil;
  [[AVAudioSession sharedInstance] setActive:NO
                                 withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                       error:NULL];
}

@end

#pragma mark - 通知

@interface IDNotifier : NSObject <UNUserNotificationCenterDelegate>
+ (instancetype)shared;
- (void)requestAuthorizationIfNeeded;
- (void)post:(NSDictionary *)payload;
@end

@implementation IDNotifier {
  NSMutableOrderedSet<NSString *> *_seen;
}

+ (instancetype)shared {
  static IDNotifier *shared;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    shared = [self new];
    shared->_seen = [NSMutableOrderedSet orderedSet];
  });
  return shared;
}

- (void)requestAuthorizationIfNeeded {
  UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
  center.delegate = self;
  [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert |
                                          UNAuthorizationOptionSound |
                                          UNAuthorizationOptionBadge)
                        completionHandler:^(BOOL granted, NSError *error) {
    NSLog(@"NotifyLink: notification permission granted=%d error=%@", granted, error);
  }];
}

- (void)post:(NSDictionary *)payload {
  NSString *ident = payload[@"id"];
  if (![ident isKindOfClass:[NSString class]] || ident.length == 0) {
    ident = [NSString stringWithFormat:@"%@|%@", payload[@"pkg"] ?: @"", payload[@"time"] ?: @""];
  }
  // 补发/重连会重放同样的 payload：用「id+时间+标题+正文」去重。
  // 只按 id 去重会误杀同一通知 key 的正文更新（聊天 app 常复用 key）。
  NSString *fingerprint = [NSString stringWithFormat:@"%@|%@|%@|%@",
      ident, payload[@"time"] ?: @"", payload[@"title"] ?: @"", payload[@"text"] ?: @""];
  @synchronized (_seen) {
    if ([_seen containsObject:fingerprint]) return;
    [_seen addObject:fingerprint];
    while (_seen.count > 200) [_seen removeObjectAtIndex:0];
  }

  UNMutableNotificationContent *content = [UNMutableNotificationContent new];
  NSString *app = payload[@"app"];
  NSString *title = payload[@"title"];
  NSString *text = payload[@"text"];
  content.title = title.length ? title : (app.length ? app : @"通知");
  content.subtitle = title.length && app.length ? app : @"";
  content.body = text.length ? text : @"";
  content.sound = [UNNotificationSound defaultSound];
  content.threadIdentifier = payload[@"pkg"] ?: @"host";
  content.userInfo = payload;

  // 每次新内容都用新的通知标识，避免同 key 的更新把旧横幅静默替换掉。
  UNNotificationRequest *request =
      [UNNotificationRequest requestWithIdentifier:[NSUUID UUID].UUIDString
                                            content:content
                                            trigger:nil];
  [[UNUserNotificationCenter currentNotificationCenter]
      addNotificationRequest:request
       withCompletionHandler:^(NSError *error) {
    if (error) NSLog(@"NotifyLink: add failed %@", error);
  }];
}

// app 在前台也要弹横幅，否则"打开着就看不到通知"。
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
  completionHandler(UNNotificationPresentationOptionBanner |
                    UNNotificationPresentationOptionList |
                    UNNotificationPresentationOptionSound);
}

@end

#pragma mark - 连接

@protocol IDClientDelegate <NSObject>
- (void)clientStateChanged:(NSString *)state;
@end

@interface IDClient : NSObject <NSStreamDelegate>
@property (nonatomic, weak) id<IDClientDelegate> delegate;
@property (nonatomic, copy) NSString *host;
@property (nonatomic, assign) NSInteger port;
- (void)connect;
- (void)disconnect;
@end

@implementation IDClient {
  CFReadStreamRef _read;
  CFWriteStreamRef _write;
  NSMutableData *_buffer;
  BOOL _wanted;   // 用户希望保持连接（断开后要不要自动重连，看这个）
  BOOL _open;     // 当前这条连接已经通了
  NSUInteger _gen; // 连接代数：teardown 时 +1，让旧的 6 秒超时回调失效
}

- (instancetype)init {
  if ((self = [super init])) {
    _buffer = [NSMutableData data];
    _host = @"127.0.0.1";
    _port = 8765;
  }
  return self;
}

- (void)connect {
  _wanted = YES;
  [self teardown];
  NSUInteger gen = _gen;
  [_buffer setData:[NSData data]];   // 清掉上一次断线残留的半截行

  CFStringRef host = (__bridge CFStringRef)_host;
  // 这个函数返回 void，不能拿返回值判断成败；看两个流指针有没有被创建出来。
  CFStreamCreatePairWithSocketToHost(kCFAllocatorDefault, host,
                                     (UInt32)_port, &_read, &_write);
  if (!_read || !_write) {
    if (_read) { CFRelease(_read); _read = NULL; }
    if (_write) { CFRelease(_write); _write = NULL; }
    [self report:@"创建连接失败"];
    [self retry];
    return;
  }
  [(__bridge NSInputStream *)_read setDelegate:self];
  [(__bridge NSOutputStream *)_write setDelegate:self];
  [(__bridge NSInputStream *)_read scheduleInRunLoop:[NSRunLoop mainRunLoop]
                                             forMode:NSRunLoopCommonModes];
  [(__bridge NSOutputStream *)_write scheduleInRunLoop:[NSRunLoop mainRunLoop]
                                               forMode:NSRunLoopCommonModes];
  [(__bridge NSInputStream *)_read open];
  [(__bridge NSOutputStream *)_write open];
  [self report:[NSString stringWithFormat:@"连接 %@:%ld …", _host, (long)_port]];

  // 没有超时的话，宿主那个服务没起时这里会永远停在「连接 …」。
  __weak IDClient *weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
    IDClient *me = weakSelf;
    // 只认自己这一次连接的定时器：重连/断线后旧定时器必须失效，否则状态会被
    // 「连接超时」反复覆盖，还会把正在建立的新连接拆掉。
    if (!me || me->_gen != gen || me->_open || !me->_wanted) return;
    [me report:@"连接超时，3 秒后重试"];
    [me teardown];
    [me retry];
  });
}

// 用户主动断开：不再自动重连。
- (void)disconnect {
  _wanted = NO;
  [self teardown];
}

// 只拆连接，不改「想不想连」的意图。
- (void)teardown {
  _gen++;
  _open = NO;
  if (_read) {
    NSInputStream *in = (__bridge NSInputStream *)_read;
    in.delegate = nil;
    [in close];
    CFRelease(_read);
    _read = NULL;
  }
  if (_write) {
    NSOutputStream *out = (__bridge NSOutputStream *)_write;
    out.delegate = nil;
    [out close];
    CFRelease(_write);
    _write = NULL;
  }
}

- (void)report:(NSString *)state {
  dispatch_async(dispatch_get_main_queue(), ^{
    [self.delegate clientStateChanged:state];
  });
}

// 断线后的重连。注意原来的写法是 if (_stopped) return，而 _stopped 刚在
// disconnect 里被置成 YES，于是「3 秒后重连」其实永远不会发生，必须手点连接。
- (void)retry {
  if (!_wanted) return;
  __weak IDClient *weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
    IDClient *me = weakSelf;
    if (me && me->_wanted) [me connect];
  });
}

- (void)stream:(NSStream *)stream handleEvent:(NSStreamEvent)event {
  // 已拆掉的旧流还可能把事件送过来，一律忽略，免得触发重复的重连。
  if (stream != (__bridge NSStream *)_read && stream != (__bridge NSStream *)_write) return;

  switch (event) {
    case NSStreamEventOpenCompleted: {
      if (stream == (__bridge NSStream *)_write) {
        _open = YES;
        [self report:@"已连接"];
        NSData *hello = [@"{\"hello\":1,\"client\":\"NotifyLink/1.0\"}\n"
                            dataUsingEncoding:NSUTF8StringEncoding];
        [(__bridge NSOutputStream *)_write write:hello.bytes maxLength:hello.length];
      }
      break;
    }
    case NSStreamEventHasBytesAvailable: {
      uint8_t chunk[4096];
      NSInteger n = [(__bridge NSInputStream *)_read read:chunk maxLength:sizeof chunk];
      if (n <= 0) break;
      [_buffer appendBytes:chunk length:(NSUInteger)n];
      [self drainLines];
      break;
    }
    case NSStreamEventErrorOccurred: {
      if (!_read && !_write) break;    // 已经拆过了，别重复排重连
      if (!_wanted) break;
      NSString *why = stream.streamError.localizedDescription ?: @"未知错误";
      [self report:[NSString stringWithFormat:@"断开（%@），3 秒后重连", why]];
      [self teardown];
      [self retry];
      break;
    }
    case NSStreamEventEndEncountered: {
      if (!_read && !_write) break;
      if (!_wanted) break;
      [self report:@"断开，3 秒后重连"];
      [self teardown];
      [self retry];
      break;
    }
    default:
      break;
  }
}

- (void)drainLines {
  const uint8_t *bytes = _buffer.bytes;
  NSUInteger length = _buffer.length, start = 0;
  for (NSUInteger i = 0; i < length; i++) {
    if (bytes[i] != '\n') continue;
    NSData *line = [_buffer subdataWithRange:NSMakeRange(start, i - start)];
    start = i + 1;
    if (line.length == 0) continue;
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
    if (![json isKindOfClass:[NSDictionary class]]) continue;
    // 控制行（hello / ping）没有 pkg，不能当通知发出去，否则会弹一堆空横幅。
    NSString *pkg = json[@"pkg"];
    if (![pkg isKindOfClass:[NSString class]] || pkg.length == 0) continue;
    [[IDNotifier shared] post:json];
  }
  if (start > 0) [_buffer replaceBytesInRange:NSMakeRange(0, start) withBytes:NULL length:0];
}

@end

#pragma mark - 界面

@interface NotifyLinkController : UIViewController <IDClientDelegate, UITextFieldDelegate>
@end

@implementation NotifyLinkController {
  UITextField *_host;
  UITextField *_port;
  UISwitch *_auto;
  UIButton *_connect;
  UILabel *_status;
  IDClient *_client;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.title = @"通知桥";
  self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

  NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
  NSString *host = [defaults stringForKey:kHostKey] ?: @"127.0.0.1";
  NSInteger port = [defaults integerForKey:kPortKey];
  if (port <= 0) port = 8765;
  BOOL autoConnect = [defaults objectForKey:kAutoKey] ? [defaults boolForKey:kAutoKey] : YES;

  UIScrollView *scroll = [UIScrollView new];
  scroll.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:scroll];

  UIStackView *stack = [UIStackView new];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.spacing = 14;
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [scroll addSubview:stack];

  UILabel *intro = [self caption:@"宿主手机上先装「通知桥」APK、授权通知使用权并启动，"
                                  "这里保持 127.0.0.1:8765 即可。"];
  [stack addArrangedSubview:intro];

  _host = [self fieldWithPlaceholder:@"127.0.0.1" text:host keyboard:UIKeyboardTypeNumbersAndPunctuation];
  _port = [self fieldWithPlaceholder:@"8765" text:[NSString stringWithFormat:@"%ld", (long)port]
                            keyboard:UIKeyboardTypeNumberPad];
  [stack addArrangedSubview:[self row:@"宿主地址" trailing:_host]];
  [stack addArrangedSubview:[self row:@"端口" trailing:_port]];

  _auto = [UISwitch new];
  _auto.on = autoConnect;
  [stack addArrangedSubview:[self row:@"打开即连接" trailing:_auto]];

  UIButtonConfiguration *conf = UIButtonConfiguration.filledButtonConfiguration;
  conf.title = @"连接";
  _connect = [UIButton buttonWithConfiguration:conf primaryAction:nil];
  [_connect addTarget:self action:@selector(toggleConnect) forControlEvents:UIControlEventTouchUpInside];
  [stack addArrangedSubview:_connect];

  _status = [self caption:@"未连接"];
  [stack addArrangedSubview:_status];

  [stack addArrangedSubview:[self caption:@"保活：本 app 靠静音音频留在后台，耗电会比平时多一点；"
                                            "不想常驻就在多任务里划掉它。"]];

  [NSLayoutConstraint activateConstraints:@[
    [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
    [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
    [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:20],
    [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
    [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:20],
    [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-20],
  ]];

  [[IDNotifier shared] requestAuthorizationIfNeeded];
  if (autoConnect) [self toggleConnect];
}

- (void)toggleConnect {
  if (_client) {
    [_client disconnect];
    _client.delegate = nil;
    _client = nil;
    [self setConnectTitle:@"连接"];
    _status.text = @"未连接";
    [IDKeepAlive stop];
    return;
  }

  NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
  NSString *host = _host.text.length ? _host.text : @"127.0.0.1";
  NSInteger port = _port.text.length ? _port.text.integerValue : 8765;
  [defaults setObject:host forKey:kHostKey];
  [defaults setInteger:port forKey:kPortKey];
  [defaults setBool:_auto.on forKey:kAutoKey];

  [IDKeepAlive start];
  _client = [IDClient new];
  _client.host = host;
  _client.port = port;
  _client.delegate = self;
  [_client connect];
  [self setConnectTitle:@"断开"];
}

- (void)clientStateChanged:(NSString *)state {
  _status.text = state;
}

// UIButton.configuration 的 getter 返回副本，改它的字段不会生效，必须整份写回。
- (void)setConnectTitle:(NSString *)title {
  UIButtonConfiguration *conf = _connect.configuration;
  conf.title = title;
  _connect.configuration = conf;
}

#pragma mark 小工具

- (UILabel *)caption:(NSString *)text {
  UILabel *label = [UILabel new];
  label.text = text;
  label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
  label.textColor = UIColor.secondaryLabelColor;
  label.numberOfLines = 0;
  return label;
}

- (UITextField *)fieldWithPlaceholder:(NSString *)placeholder
                                 text:(NSString *)text
                             keyboard:(UIKeyboardType)keyboard {
  UITextField *field = [UITextField new];
  field.text = text;
  field.placeholder = placeholder;
  field.keyboardType = keyboard;
  field.textAlignment = NSTextAlignmentRight;
  field.borderStyle = UITextBorderStyleNone;
  field.delegate = self;
  field.returnKeyType = UIReturnKeyDone;
  field.translatesAutoresizingMaskIntoConstraints = NO;
  [field.widthAnchor constraintEqualToConstant:160].active = YES;
  return field;
}

- (UIView *)row:(NSString *)title trailing:(UIView *)trailing {
  UIView *row = [UIView new];
  row.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
  row.layer.cornerRadius = 12;
  row.layer.cornerCurve = kCACornerCurveContinuous;

  UILabel *name = [UILabel new];
  name.text = title;
  name.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
  name.translatesAutoresizingMaskIntoConstraints = NO;
  trailing.translatesAutoresizingMaskIntoConstraints = NO;

  [row addSubview:name];
  [row addSubview:trailing];
  [NSLayoutConstraint activateConstraints:@[
    [name.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:16],
    [name.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
    [trailing.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-16],
    [trailing.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
    [trailing.leadingAnchor constraintGreaterThanOrEqualToAnchor:name.trailingAnchor constant:12],
    [row.heightAnchor constraintGreaterThanOrEqualToConstant:52],
  ]];
  return row;
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
  [textField resignFirstResponder];
  return YES;
}

@end

#pragma mark - 入口

@interface NotifyLinkDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation NotifyLinkDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
  [UNUserNotificationCenter currentNotificationCenter].delegate = [IDNotifier shared];
  [[IDNotifier shared] requestAuthorizationIfNeeded];
  return YES;
}

@end

@interface NotifyLinkScene : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation NotifyLinkScene

- (void)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
                 options:(UISceneConnectionOptions *)options {
  self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
  UINavigationController *nav =
      [[UINavigationController alloc] initWithRootViewController:[NotifyLinkController new]];
  self.window.rootViewController = nav;
  [self.window makeKeyAndVisible];
}

- (void)sceneDidDisconnect:(UIScene *)scene { self.window = nil; }

@end

int main(int argc, char **argv) {
  @autoreleasepool {
    return UIApplicationMain(argc, argv, nil, NSStringFromClass(NotifyLinkDelegate.class));
  }
}

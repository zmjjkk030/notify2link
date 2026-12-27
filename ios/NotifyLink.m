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
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/select.h>
#include <sys/time.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>

static NSString *const kHostKey = @"host";
static NSString *const kPortKey = @"port";
static NSString *const kAutoKey = @"auto";
static NSString *const kTokenKey = @"pairToken";
// 通知权限/收到条数/投递结果发生变化时，UI 用这个通知刷新诊断信息。
static NSString *const IDNotifyStateChanged = @"IDNotifyStateChanged";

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
+ (BOOL)isPlaying;
@end

@implementation IDKeepAlive {
  AVAudioPlayer *_player;
  BOOL _started;
}

+ (IDKeepAlive *)shared {
  static IDKeepAlive *shared;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    shared = [self new];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:shared
           selector:@selector(onInterruption:)
               name:AVAudioSessionInterruptionNotification
             object:nil];
    [nc addObserver:shared
           selector:@selector(onReset:)
               name:AVAudioSessionMediaServicesWereResetNotification
             object:nil];
  });
  return shared;
}

+ (void)start { [[self shared] start]; }
+ (void)stop { [[self shared] stop]; }
+ (BOOL)isPlaying { return [[self shared] isPlaying]; }

- (BOOL)isPlaying { return _player.playing; }

- (void)start {
  _started = YES;
  if (_player.playing) return;

  AVAudioSession *session = [AVAudioSession sharedInstance];
  NSError *err = nil;
  [session setCategory:AVAudioSessionCategoryPlayback
           withOptions:AVAudioSessionCategoryOptionMixWithOthers
                 error:&err];
  if (err) NSLog(@"NotifyLink: audio category error %@", err);
  [session setActive:YES error:&err];
  if (err) NSLog(@"NotifyLink: audio activate error %@", err);

  _player = [[AVAudioPlayer alloc] initWithData:IDMakeSilentWAV() error:&err];
  if (!_player) {
    NSLog(@"NotifyLink: silent player init error %@", err);
    return;
  }
  _player.numberOfLoops = -1;
  // 不能真的设 0：iOS 可能认为没在播放音频，进后台约 30 秒后就把 app 挂起。
  _player.volume = 0.01;
  [_player prepareToPlay];
  if (![_player play]) NSLog(@"NotifyLink: silent player failed to start");
}

- (void)stop {
  _started = NO;
  [_player stop];
  _player = nil;
  [[AVAudioSession sharedInstance] setActive:NO
                                 withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                       error:NULL];
}

- (void)onInterruption:(NSNotification *)note {
  if (!_started) return;
  NSNumber *type = note.userInfo[AVAudioSessionInterruptionTypeKey];
  if (type.unsignedIntegerValue == AVAudioSessionInterruptionTypeEnded) {
    _player = nil;   // 被电话等打断过，旧 player 可能已经废了
    [self start];
  }
}

- (void)onReset:(NSNotification *)note {
  if (!_started) return;
  _player = nil;
  [self start];
}

@end

#pragma mark - 历史记录

@interface IDHistoryStore : NSObject
+ (instancetype)shared;
- (NSArray<NSDictionary *> *)entries;
/** 按来源 App 分组：每组 {key, app, pkg, count, entries}，组内消息按时间倒序，组间按最近消息倒序。 */
- (NSArray<NSDictionary *> *)groups;
- (void)add:(NSDictionary *)payload;
- (void)clear;
@end

@implementation IDHistoryStore {
  NSMutableArray<NSDictionary *> *_entries;
  NSURL *_url;
}

+ (instancetype)shared {
  static IDHistoryStore *shared;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ shared = [self new]; });
  return shared;
}

- (instancetype)init {
  if ((self = [super init])) {
    _entries = [NSMutableArray array];
    NSURL *docs = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory
                                                          inDomains:NSUserDomainMask] firstObject];
    _url = [docs URLByAppendingPathComponent:@"history.json"];
    NSData *data = [NSData dataWithContentsOfURL:_url];
    if (data) {
      id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
      if ([obj isKindOfClass:[NSArray class]]) {
        [_entries addObjectsFromArray:(NSArray *)obj];
      }
    }
  }
  return self;
}

- (NSArray<NSDictionary *> *)entries {
  @synchronized (self) {
    return [_entries copy];
  }
}

- (NSArray<NSDictionary *> *)groups {
  NSArray<NSDictionary *> *all = [self entries];
  NSMutableArray<NSMutableDictionary *> *groups = [NSMutableArray array];
  NSMutableDictionary<NSString *, NSMutableDictionary *> *map = [NSMutableDictionary dictionary];
  for (NSDictionary *e in all) {
    NSString *app = [e[@"app"] isKindOfClass:[NSString class]] && [e[@"app"] length] ? e[@"app"] : @"未知";
    NSString *pkg = [e[@"pkg"] isKindOfClass:[NSString class]] ? e[@"pkg"] : @"";
    NSString *key = [NSString stringWithFormat:@"%@|%@", pkg, app];
    NSMutableDictionary *g = map[key];
    if (!g) {
      g = [NSMutableDictionary dictionary];
      g[@"key"] = key;
      g[@"app"] = app;
      g[@"pkg"] = pkg;
      g[@"entries"] = [NSMutableArray array];
      map[key] = g;
      [groups addObject:g];
    }
    NSMutableArray *list = g[@"entries"];
    [list addObject:e];
  }
  for (NSMutableDictionary *g in groups) {
    NSArray *list = g[@"entries"];
    g[@"count"] = @(list.count);
  }
  return [groups copy];
}

- (void)add:(NSDictionary *)payload {
  NSString *app = [payload[@"app"] isKindOfClass:[NSString class]] ? payload[@"app"] : @"未知";
  NSString *title = [payload[@"title"] isKindOfClass:[NSString class]] ? payload[@"title"] : @"";
  NSString *text = [payload[@"text"] isKindOfClass:[NSString class]] ? payload[@"text"] : @"";
  NSString *pkg = [payload[@"pkg"] isKindOfClass:[NSString class]] ? payload[@"pkg"] : @"";
  NSNumber *time = [payload[@"time"] isKindOfClass:[NSNumber class]] ? payload[@"time"] : @0;
  NSDictionary *entry = @{@"app": app, @"title": title, @"text": text, @"pkg": pkg, @"time": time};
  @synchronized (self) {
    [_entries insertObject:entry atIndex:0];
    while (_entries.count > 300) [_entries removeLastObject];
    [self saveLocked];
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter] postNotificationName:IDNotifyStateChanged object:nil];
  });
}

- (void)clear {
  @synchronized (self) {
    [_entries removeAllObjects];
    [self saveLocked];
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter] postNotificationName:IDNotifyStateChanged object:nil];
  });
}

- (void)saveLocked {
  NSData *data = [NSJSONSerialization dataWithJSONObject:_entries options:0 error:NULL];
  if (data) [data writeToURL:_url atomically:YES];
}

@end

#pragma mark - 应用图标缓存

/** 来源 App 的图标：Android 端在 iOS 第一次要的时候给一次，存到 Documents/icons/<pkg>.png，之后一直复用。 */
@interface IDIconStore : NSObject
+ (instancetype)shared;
- (UIImage *)iconForPackage:(NSString *)pkg;
- (NSData *)iconDataForPackage:(NSString *)pkg;
- (BOOL)hasIconForPackage:(NSString *)pkg;
- (void)setIconData:(NSData *)data forPackage:(NSString *)pkg;
@end

@implementation IDIconStore {
  NSMutableDictionary<NSString *, UIImage *> *_icons;
  NSURL *_dir;
}

+ (instancetype)shared {
  static IDIconStore *shared;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ shared = [self new]; });
  return shared;
}

- (instancetype)init {
  if ((self = [super init])) {
    _icons = [NSMutableDictionary dictionary];
    NSURL *docs = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory
                                                          inDomains:NSUserDomainMask] firstObject];
    _dir = [docs URLByAppendingPathComponent:@"icons" isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:_dir
                             withIntermediateDirectories:YES
                                              attributes:nil
                                                   error:NULL];
  }
  return self;
}

- (NSURL *)fileURLForPackage:(NSString *)pkg {
  NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"/\\:"];
  NSString *safe = [[pkg componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"_"];
  return [_dir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.png", safe]];
}

- (UIImage *)iconForPackage:(NSString *)pkg {
  if (pkg.length == 0) return nil;
  @synchronized (self) {
    UIImage *img = _icons[pkg];
    if (img) return img;
  }
  NSData *data = [NSData dataWithContentsOfURL:[self fileURLForPackage:pkg]];
  if (!data) return nil;
  UIImage *img = [UIImage imageWithData:data];
  if (!img) return nil;
  @synchronized (self) {
    _icons[pkg] = img;
  }
  return img;
}

- (NSData *)iconDataForPackage:(NSString *)pkg {
  if (pkg.length == 0) return nil;
  return [NSData dataWithContentsOfURL:[self fileURLForPackage:pkg]];
}

- (BOOL)hasIconForPackage:(NSString *)pkg {
  return [self iconForPackage:pkg] != nil;
}

- (void)setIconData:(NSData *)data forPackage:(NSString *)pkg {
  if (pkg.length == 0 || data.length == 0) return;
  UIImage *img = [UIImage imageWithData:data];
  if (!img) return;
  [data writeToURL:[self fileURLForPackage:pkg] atomically:YES];
  @synchronized (self) {
    _icons[pkg] = img;
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter] postNotificationName:IDNotifyStateChanged object:nil];
  });
}

@end

#pragma mark - 通知

@interface IDNotifier : NSObject <UNUserNotificationCenterDelegate>
+ (instancetype)shared;
- (void)requestAuthorizationIfNeeded;
- (void)post:(NSDictionary *)payload;
- (void)noteControlLine:(NSString *)line;
- (NSString *)diagSummary;
@end

@implementation IDNotifier {
  NSMutableOrderedSet<NSString *> *_seen;
  NSInteger _receivedCount;
  NSInteger _deliveredCount;
  NSInteger _failedCount;
  NSInteger _controlCount;
  NSString *_lastReceived;
  NSString *_lastControl;
  NSString *_lastError;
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
    dispatch_async(dispatch_get_main_queue(), ^{
      [[NSNotificationCenter defaultCenter] postNotificationName:IDNotifyStateChanged object:nil];
    });
  }];
}

- (NSString *)diagSummary {
  NSMutableString *s = [NSMutableString stringWithFormat:@"收到 %ld 条", (long)_receivedCount];
  if (_lastReceived.length) {
    NSString *last = _lastReceived.length > 40
        ? [[_lastReceived substringToIndex:40] stringByAppendingString:@"…"]
        : _lastReceived;
    [s appendFormat:@"（最近：%@）", last];
  }
  [s appendFormat:@"\n投递成功 %ld，失败 %ld", (long)_deliveredCount, (long)_failedCount];
  if (_failedCount > 0 && _lastError.length) [s appendFormat:@"（%@）", _lastError];
  // 控制行（hello/ping）说明 socket 上确实有数据在流动，用来区分「没连上」和「连上了但没通知」。
  [s appendFormat:@"\n控制行 %ld 条", (long)_controlCount];
  if (_lastControl.length) {
    NSString *last = _lastControl.length > 40
        ? [[_lastControl substringToIndex:40] stringByAppendingString:@"…"]
        : _lastControl;
    [s appendFormat:@"（最近：%@）", last];
  }
  return s;
}

- (void)noteControlLine:(NSString *)line {
  _controlCount++;
  _lastControl = [line copy];
  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter] postNotificationName:IDNotifyStateChanged object:nil];
  });
}

- (void)post:(NSDictionary *)payload {
  NSString *ident = payload[@"id"];
  if (![ident isKindOfClass:[NSString class]] || ident.length == 0) {
    ident = [NSString stringWithFormat:@"%@|%@", payload[@"pkg"] ?: @"", payload[@"time"] ?: @""];
  }
  NSString *app = payload[@"app"];
  NSString *title = payload[@"title"];
  NSString *text = payload[@"text"];

  // 只要走到这里，就说明 Android 的 JSON 已经到 iOS 了（不管最后有没有弹横幅）。
  _receivedCount++;
  _lastReceived = [NSString stringWithFormat:@"%@｜%@",
      app.length ? app : @"未知", text.length ? text : (title.length ? title : @"（空）")];

  // 补发/重连会重放同样的 payload：用「id+时间+标题+正文」去重。
  // 只按 id 去重会误杀同一通知 key 的正文更新（聊天 app 常复用 key）。
  NSString *fingerprint = [NSString stringWithFormat:@"%@|%@|%@|%@",
      ident, payload[@"time"] ?: @"", title ?: @"", text ?: @""];
  @synchronized (_seen) {
    if ([_seen containsObject:fingerprint]) {
      dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:IDNotifyStateChanged object:nil];
      });
      return;
    }
    [_seen addObject:fingerprint];
    while (_seen.count > 200) [_seen removeObjectAtIndex:0];
  }

  // 历史记录与横幅分开：即使没弹出来，iOS 上也确实收到了，记下来方便排查。
  [[IDHistoryStore shared] add:payload];

  UNMutableNotificationContent *content = [UNMutableNotificationContent new];
  // iOS 只能把 title 这一行渲染成粗体，subtitle/body 的字体由系统固定（不可控）。
  // 所以把「来源 App + 原标题（昵称/群名）」合并到粗体第一行，正文放第二行。
  NSString *appName = app.length ? app : @"通知";
  NSString *sub = (title.length && ![title isEqualToString:appName]) ? title : @"";
  content.title = sub.length ? [NSString stringWithFormat:@"%@ · %@", appName, sub] : appName;
  content.subtitle = @"";
  content.body = text.length ? text : @"";
  content.sound = [UNNotificationSound defaultSound];
  content.threadIdentifier = payload[@"pkg"] ?: @"host";
  content.userInfo = payload;

  // 图标附件：横幅/通知中心里显示来源 App 的缩略图（左侧 App 图标仍然是通知桥）。
  NSString *iconPkg = [payload[@"pkg"] isKindOfClass:[NSString class]] ? payload[@"pkg"] : nil;
  NSData *iconData = [[IDIconStore shared] iconDataForPackage:iconPkg];
  if (iconData.length) {
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"nl-attach"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    // 每次都必须用新文件：系统创建附件后会移动/消费该文件，复用同一路径后续会失败。
    NSString *path = [dir stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%@.png", [NSUUID UUID].UUIDString]];
    if ([iconData writeToFile:path atomically:YES]) {
      NSError *err = nil;
      UNNotificationAttachment *att =
          [UNNotificationAttachment attachmentWithIdentifier:@"appicon"
                                                         URL:[NSURL fileURLWithPath:path]
                                                     options:@{UNNotificationAttachmentOptionsTypeHintKey: @"public.png"}
                                                       error:&err];
      if (att) content.attachments = @[att];
      else NSLog(@"NotifyLink: attachment failed %@", err);
    }
  }

  // 每次新内容都用新的通知标识，避免同 key 的更新把旧横幅静默替换掉。
  UNNotificationRequest *request =
      [UNNotificationRequest requestWithIdentifier:[NSUUID UUID].UUIDString
                                            content:content
                                            trigger:nil];
  [[UNUserNotificationCenter currentNotificationCenter]
      addNotificationRequest:request
       withCompletionHandler:^(NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (error) {
        _failedCount++;
        _lastError = error.localizedDescription ?: @"未知错误";
        NSLog(@"NotifyLink: add failed %@", error);
      } else {
        _deliveredCount++;
      }
      [[NSNotificationCenter defaultCenter] postNotificationName:IDNotifyStateChanged object:nil];
    });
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

typedef NS_ENUM(NSInteger, IDClientState) {
  IDClientStateDisconnected = 0,  // 红
  IDClientStateConnecting,        // 黄
  IDClientStateConnected,         // 绿
};

@class IDClient;

@protocol IDClientDelegate <NSObject>
- (void)client:(IDClient *)client state:(IDClientState)state detail:(NSString *)detail;
@end

@interface IDClient : NSObject
@property (nonatomic, weak) id<IDClientDelegate> delegate;
@property (nonatomic, copy) NSString *host;
@property (nonatomic, assign) NSInteger port;
- (void)connect;
- (void)disconnect;
@end

// 用裸 BSD socket，不用 CFStream：
// iDroid 里 CFStream 的 OpenCompleted 有时根本不来，界面就永远停在「连接中」，
// 而 connect(2) 的返回值和 errno 是确定的，失败原因能直接显示出来。
@implementation IDClient {
  int _fd;
  NSMutableData *_buffer;
  dispatch_queue_t _ioQueue;
  NSLock *_writeLock;
  volatile BOOL _wanted;   // 用户希望保持连接（断开后要不要自动重连，看这个）
  volatile BOOL _open;     // 当前这条连接已经通了
  volatile BOOL _authDenied; // 本次连接被 Android 端以配对码错误拒绝
  volatile NSUInteger _gen; // 连接代数：teardown 时 +1，让旧的线程/回调失效
  NSMutableSet<NSString *> *_iconRequested; // 本次连接已经向 Android 要过图标的包名
}

- (instancetype)init {
  if ((self = [super init])) {
    _buffer = [NSMutableData data];
    _host = @"127.0.0.1";
    _port = 8765;
    _fd = -1;
    _ioQueue = dispatch_queue_create("notifylink.io", DISPATCH_QUEUE_SERIAL);
    _writeLock = [NSLock new];
    _iconRequested = [NSMutableSet set];
  }
  return self;
}

- (void)connect {
  _wanted = YES;
  [self teardown];
  NSUInteger gen = _gen;
  [_buffer setData:[NSData data]];   // 清掉上一次断线残留的半截行
  [_iconRequested removeAllObjects];
  _authDenied = NO;

  NSString *host = _host.length ? _host : @"127.0.0.1";
  NSInteger port = _port > 0 ? _port : 8765;
  [self report:IDClientStateConnecting
        detail:[NSString stringWithFormat:@"连接中… %@:%ld", host, (long)port]];

  __weak IDClient *weakSelf = self;
  dispatch_async(_ioQueue, ^{
    [weakSelf openHost:host port:port gen:gen];
  });
}

// 在后台队列里做一次非阻塞 connect（5 秒超时），成功后再起读线程。
- (void)openHost:(NSString *)host port:(NSInteger)port gen:(NSUInteger)gen {
  struct addrinfo hints;
  struct addrinfo *res = NULL;
  memset(&hints, 0, sizeof hints);
  hints.ai_family = AF_INET;
  hints.ai_socktype = SOCK_STREAM;
  char portStr[16];
  snprintf(portStr, sizeof portStr, "%ld", (long)port);

  int gai = getaddrinfo(host.UTF8String, portStr, &hints, &res);
  if (gai != 0 || res == NULL) {
    [self failWith:[NSString stringWithFormat:@"解析地址失败：%s", gai_strerror(gai)] gen:gen];
    return;
  }

  int fd = -1;
  int lastErr = 0;
  for (struct addrinfo *ai = res; ai != NULL && fd < 0; ai = ai->ai_next) {
    int s = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
    if (s < 0) { lastErr = errno; continue; }

    int flags = fcntl(s, F_GETFL, 0);
    fcntl(s, F_SETFL, flags | O_NONBLOCK);

    int r = connect(s, ai->ai_addr, ai->ai_addrlen);
    if (r == 0) {
      fcntl(s, F_SETFL, flags);
      fd = s;
      break;
    }
    if (errno == EINPROGRESS) {
      fd_set wfds;
      FD_ZERO(&wfds);
      FD_SET(s, &wfds);
      struct timeval tv;
      tv.tv_sec = 5;
      tv.tv_usec = 0;
      r = select(s + 1, NULL, &wfds, NULL, &tv);
      if (r > 0) {
        int soErr = 0;
        socklen_t len = sizeof soErr;
        getsockopt(s, SOL_SOCKET, SO_ERROR, &soErr, &len);
        if (soErr == 0) {
          fcntl(s, F_SETFL, flags);
          fd = s;
          break;
        }
        lastErr = soErr;
      } else if (r == 0) {
        lastErr = ETIMEDOUT;
      } else {
        lastErr = errno;
      }
    } else {
      lastErr = errno;
    }
    close(s);
  }
  freeaddrinfo(res);

  if (fd < 0) {
    if (lastErr == 0) lastErr = ECONNREFUSED;
    [self failWith:[NSString stringWithFormat:@"连接失败：%s（errno %d）",
                    strerror(lastErr), lastErr]
              gen:gen];
    return;
  }

  if (_gen != gen || !_wanted) {   // 等连接期间用户点了断开
    close(fd);
    return;
  }

  int one = 1;
  setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
  // 0.5 秒读超时：让读线程周期性检查是否该退出，不会卡死在对端不动上。
  struct timeval rcv;
  rcv.tv_sec = 0;
  rcv.tv_usec = 500000;
  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rcv, sizeof rcv);

  _fd = fd;
  _open = NO;
  [self report:IDClientStateConnecting detail:@"已连接，校验配对码…"];

  // 第一行必须是配对码；Android 校验通过后才回 hello，收到 hello 才算真正连上。
  NSString *token = [[NSUserDefaults standardUserDefaults] stringForKey:kTokenKey] ?: @"";
  [self sendJSONLine:@{@"auth": token}];
  [self sendJSONLine:@{@"hello": @1, @"client": @"NotifyLink/1.0"}];

  [NSThread detachNewThreadSelector:@selector(readLoop:)
                           toTarget:self
                         withObject:@(gen)];

  // 补要历史里缺图标的 App（只补缺的；已有图标不会重复传）。
  dispatch_async(dispatch_get_main_queue(), ^{
    if (self->_gen != gen || !self->_wanted) return;
    [self requestIconsForHistory];
  });
}

- (void)sendJSONLine:(NSDictionary *)obj {
  NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:NULL];
  if (!data) return;
  NSMutableData *line = [data mutableCopy];
  [line appendBytes:"\n" length:1];
  [self sendData:line];
}

/** 本地没有这个包的图标时才向 Android 要一次；本次连接要过就不再重复要。 */
- (void)requestIconIfNeeded:(NSString *)pkg {
  if (pkg.length == 0) return;
  if ([[IDIconStore shared] hasIconForPackage:pkg]) return;
  if ([_iconRequested containsObject:pkg]) return;
  [_iconRequested addObject:pkg];
  [self sendJSONLine:@{@"need_icon": pkg}];
}

- (void)requestIconsForHistory {
  for (NSDictionary *g in [[IDHistoryStore shared] groups]) {
    NSString *pkg = g[@"pkg"];
    if ([pkg isKindOfClass:[NSString class]] && pkg.length) {
      [self requestIconIfNeeded:pkg];
    }
  }
}

- (void)failWith:(NSString *)why gen:(NSUInteger)gen {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (self->_gen != gen || !self->_wanted) return;
    [self report:IDClientStateDisconnected
          detail:[NSString stringWithFormat:@"%@，3 秒后重试", why]];
    [self teardown];
    [self retry];
  });
}

- (void)sendData:(NSData *)data {
  if (data.length == 0) return;
  [_writeLock lock];
  int fd = _fd;
  const uint8_t *p = data.bytes;
  size_t left = data.length;
  BOOL ok = (fd >= 0);
  while (ok && left > 0) {
    ssize_t n = send(fd, p, left, 0);
    if (n > 0) {
      p += n;
      left -= (size_t)n;
      continue;
    }
    if (n < 0 && errno == EINTR) continue;
    ok = NO;
  }
  [_writeLock unlock];
}

// 读线程：源源不断把 socket 上的字节搬到主线程，按行解析。
- (void)readLoop:(NSNumber *)genNum {
  @autoreleasepool {
    NSUInteger gen = genNum.unsignedIntegerValue;
    NSString *reason = @"连接已关闭";
    uint8_t chunk[4096];

    while (_gen == gen && _wanted) {
      int fd = _fd;
      if (fd < 0) { reason = @"连接已关闭"; break; }

      ssize_t n = recv(fd, chunk, sizeof chunk, 0);
      if (n > 0) {
        NSData *data = [NSData dataWithBytes:chunk length:(NSUInteger)n];
        dispatch_async(dispatch_get_main_queue(), ^{
          if (self->_gen != gen) return;
          [self->_buffer appendData:data];
          [self drainLines];
        });
        continue;
      }
      if (n == 0) { reason = @"对端关闭了连接"; break; }
      if (errno == EINTR) continue;
      if (errno == EAGAIN || errno == EWOULDBLOCK) continue;   // 读超时，回到循环顶部查代数
      reason = [NSString stringWithFormat:@"%s（errno %d）", strerror(errno), errno];
      break;
    }

    if (_gen != gen || !_wanted) return;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (self->_gen != gen || !self->_wanted) return;
      NSString *why = self->_authDenied ? @"配对码不正确，请检查两端配对码" : reason;
      [self report:IDClientStateDisconnected
            detail:[NSString stringWithFormat:@"断开（%@），3 秒后重连", why]];
      [self teardown];
      [self retry];
    });
  }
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
  [_writeLock lock];
  int fd = _fd;
  _fd = -1;
  [_writeLock unlock];
  if (fd >= 0) {
    shutdown(fd, SHUT_RDWR);   // 让阻塞中的 recv 立刻返回
    close(fd);
  }
}

- (void)report:(IDClientState)state detail:(NSString *)detail {
  // 在主线程上就直接调用，保证「连接中 → 已连接」的顺序不会被异步队列打乱。
  if ([NSThread isMainThread]) {
    [self.delegate client:self state:state detail:detail];
    return;
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    [self.delegate client:self state:state detail:detail];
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

- (void)drainLines {
  const uint8_t *bytes = _buffer.bytes;
  NSUInteger length = _buffer.length, start = 0;
  for (NSUInteger i = 0; i < length; i++) {
    if (bytes[i] != '\n') continue;
    NSData *line = [_buffer subdataWithRange:NSMakeRange(start, i - start)];
    start = i + 1;
    if (line.length == 0) continue;
    NSString *raw = [[NSString alloc] initWithData:line encoding:NSUTF8StringEncoding];
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
    if (![json isKindOfClass:[NSDictionary class]]) {
      // 不是 JSON：先把原文记进诊断，方便看出是不是编码/分帧出了问题。
      [[IDNotifier shared] noteControlLine:[NSString stringWithFormat:@"非JSON：%@", raw ?: @"?"]];
      continue;
    }
    // 认证成功：Android 校验配对码通过后发来的 hello；收到它才算真正连上。
    if (json[@"hello"] && !_open) {
      _open = YES;
      [self report:IDClientStateConnected detail:@"等待 Android 通知"];
      continue;
    }
    // 配对码被 Android 拒绝：显示明确原因，等对端关闭后进入重试。
    if (json[@"auth_denied"]) {
      _authDenied = YES;
      [self report:IDClientStateDisconnected detail:@"配对码不正确，请检查两端配对码"];
      continue;
    }
    // 图标响应：{"pkg_icon":"com.foo","png":"<base64>"}，只存不弹。
    NSString *iconPkg = json[@"pkg_icon"];
    if ([iconPkg isKindOfClass:[NSString class]] && iconPkg.length) {
      NSString *b64 = json[@"png"];
      if ([b64 isKindOfClass:[NSString class]]) {
        NSData *png = [[NSData alloc] initWithBase64EncodedString:b64 options:0];
        if (png.length) [[IDIconStore shared] setIconData:png forPackage:iconPkg];
      }
      continue;
    }
    // 控制行（hello / ping）没有 pkg，不能当通知发出去，否则会弹一堆空横幅。
    NSString *pkg = json[@"pkg"];
    if (![pkg isKindOfClass:[NSString class]] || pkg.length == 0) {
      [[IDNotifier shared] noteControlLine:raw ?: @"?"];
      continue;
    }
    [self requestIconIfNeeded:pkg];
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
  UITextField *_token;
  UISwitch *_auto;
  UIButton *_connect;
  UILabel *_status;
  UILabel *_statusDetail;
  UILabel *_diag;
  UIView *_statusDot;
  IDClient *_client;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.title = @"连接";
  self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

  NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
  NSString *host = [defaults stringForKey:kHostKey] ?: @"127.0.0.1";
  NSInteger port = [defaults integerForKey:kPortKey];
  if (port <= 0) port = 8765;
  NSString *token = [defaults stringForKey:kTokenKey] ?: @"";
  BOOL autoConnect = [defaults objectForKey:kAutoKey] ? [defaults boolForKey:kAutoKey] : YES;

  UIScrollView *scroll = [UIScrollView new];
  scroll.translatesAutoresizingMaskIntoConstraints = NO;
  scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
  [self.view addSubview:scroll];

  // 点空白处收起键盘：同时挂到页面和滚动容器上（滚动容器会挡住一部分触摸）
  UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                       action:@selector(handleTap:)];
  tap.cancelsTouchesInView = NO;
  [scroll addGestureRecognizer:tap];
  UITapGestureRecognizer *viewTap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                           action:@selector(handleTap:)];
  viewTap.cancelsTouchesInView = NO;
  [self.view addGestureRecognizer:viewTap];

  UIStackView *stack = [UIStackView new];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.spacing = 10;
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [scroll addSubview:stack];

  // ---- 连接状态 ----
  [stack addArrangedSubview:[self sectionTitle:@"连接状态"]];
  _statusDot = [UIView new];
  _statusDot.translatesAutoresizingMaskIntoConstraints = NO;
  _statusDot.layer.cornerRadius = 6;
  [_statusDot.widthAnchor constraintEqualToConstant:12].active = YES;
  [_statusDot.heightAnchor constraintEqualToConstant:12].active = YES;
  _status = [UILabel new];
  _status.font = [UIFont systemFontOfSize:22 weight:UIFontWeightSemibold];
  UIStackView *statusHead = [[UIStackView alloc] initWithArrangedSubviews:@[_statusDot, _status]];
  statusHead.axis = UILayoutConstraintAxisHorizontal;
  statusHead.spacing = 8;
  statusHead.alignment = UIStackViewAlignmentCenter;
  _statusDetail = [UILabel new];
  _statusDetail.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
  _statusDetail.textColor = UIColor.secondaryLabelColor;
  _statusDetail.numberOfLines = 0;
  [stack addArrangedSubview:[self cardWithViews:@[statusHead, _statusDetail]]];

  // ---- 连接设置 ----
  [stack addArrangedSubview:[self sectionTitle:@"连接设置"]];
  _host = [self fieldWithPlaceholder:@"127.0.0.1" text:host keyboard:UIKeyboardTypeNumbersAndPunctuation];
  _port = [self fieldWithPlaceholder:@"8765" text:[NSString stringWithFormat:@"%ld", (long)port]
                            keyboard:UIKeyboardTypeNumberPad];
  [stack addArrangedSubview:[self row:@"宿主地址" trailing:_host]];
  [stack addArrangedSubview:[self row:@"端口" trailing:_port]];

  _token = [self fieldWithPlaceholder:@"4 位数字配对码" text:token keyboard:UIKeyboardTypeNumberPad];
  _token.autocorrectionType = UITextAutocorrectionTypeNo;
  _port.inputAccessoryView = [self doneToolbar];
  _token.inputAccessoryView = [self doneToolbar];
  [stack addArrangedSubview:[self row:@"配对码" trailing:_token]];

  _auto = [UISwitch new];
  _auto.on = autoConnect;
  [stack addArrangedSubview:[self row:@"打开即连接" trailing:_auto]];

  UIButtonConfiguration *conf = UIButtonConfiguration.filledButtonConfiguration;
  conf.title = @"连接";
  _connect = [UIButton buttonWithConfiguration:conf primaryAction:nil];
  [_connect addTarget:self action:@selector(toggleConnect) forControlEvents:UIControlEventTouchUpInside];
  [stack addArrangedSubview:_connect];

  // ---- 诊断信息 ----
  [stack addArrangedSubview:[self sectionTitle:@"诊断信息"]];
  _diag = [UILabel new];
  _diag.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
  _diag.textColor = UIColor.secondaryLabelColor;
  _diag.numberOfLines = 0;
  _diag.text = @"查询中…";
  [stack addArrangedSubview:[self cardWithViews:@[_diag]]];

  [stack addArrangedSubview:[self caption:@"保活：本 app 靠静音音频留在后台，耗电会比平时多一点；"
                                            "不想常驻就在多任务里划掉它。"]];

  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(onDiagEvent:)
                                               name:IDNotifyStateChanged
                                             object:nil];
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(onDiagEvent:)
                                               name:UIApplicationDidBecomeActiveNotification
                                             object:nil];

  [NSLayoutConstraint activateConstraints:@[
    [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
    [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
    [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16],
    [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
    [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:16],
    [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-16],
  ]];

  [self applyState:IDClientStateDisconnected detail:@"填好配对码后点「连接」"];
  [self refreshDiag];
  [[IDNotifier shared] requestAuthorizationIfNeeded];
  if (autoConnect && token.length == 4) [self toggleConnect];
}

- (void)toggleConnect {
  [self.view endEditing:YES];
  if (_client) {
    [_client disconnect];
    _client.delegate = nil;
    _client = nil;
    [self setConnectTitle:@"连接"];
    [self applyState:IDClientStateDisconnected detail:@"已断开"];
    [IDKeepAlive stop];
    return;
  }

  NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
  NSString *host = _host.text.length ? _host.text : @"127.0.0.1";
  NSInteger port = _port.text.length ? _port.text.integerValue : 8765;
  NSString *token = [_token.text stringByTrimmingCharactersInSet:
      [NSCharacterSet whitespaceAndNewlineCharacterSet]];
  NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
  BOOL tokenOk = token.length == 4 && [token rangeOfCharacterFromSet:nonDigits].location == NSNotFound;
  if (!tokenOk) {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"需要 4 位数字配对码"
                         message:@"先在 Android 的「通知桥」里复制最新的 4 位配对码，再填到这里。"
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好"
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
    return;
  }
  [defaults setObject:host forKey:kHostKey];
  [defaults setInteger:port forKey:kPortKey];
  [defaults setObject:token forKey:kTokenKey];
  [defaults setBool:_auto.on forKey:kAutoKey];

  [IDKeepAlive start];
  _client = [IDClient new];
  _client.host = host;
  _client.port = port;
  _client.delegate = self;
  [_client connect];
  [self setConnectTitle:@"断开"];
}

- (void)client:(IDClient *)client state:(IDClientState)state detail:(NSString *)detail {
  [self applyState:state detail:detail];
}

- (void)applyState:(IDClientState)state detail:(NSString *)detail {
  NSString *title;
  UIColor *color;
  switch (state) {
    case IDClientStateConnected:
      title = @"已连接";
      color = UIColor.systemGreenColor;
      break;
    case IDClientStateConnecting:
      title = @"连接中";
      // 浅色背景上纯黄看不清，用偏橙的黄色。
      color = [UIColor colorWithRed:0.86 green:0.55 blue:0.0 alpha:1.0];
      break;
    default:
      title = @"未连接";
      color = UIColor.systemRedColor;
      break;
  }
  _status.text = title;
  _status.textColor = color;
  _statusDot.backgroundColor = color;
  _statusDetail.text = detail.length ? detail : @"";
}

- (void)onDiagEvent:(NSNotification *)note {
  [self refreshDiag];
}

- (void)refreshDiag {
  __weak NotifyLinkController *weakSelf = self;
  [[UNUserNotificationCenter currentNotificationCenter]
      getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
    NSString *auth;
    switch (settings.authorizationStatus) {
      case UNAuthorizationStatusAuthorized:
      case UNAuthorizationStatusProvisional:
      case UNAuthorizationStatusEphemeral:
        auth = @"已允许";
        break;
      case UNAuthorizationStatusDenied:
        auth = @"已拒绝（去 设置 → 通知 → 通知桥 里打开）";
        break;
      default:
        auth = @"未申请";
        break;
    }
    NSString *authText = auth;
    dispatch_async(dispatch_get_main_queue(), ^{
      NotifyLinkController *me = weakSelf;
      if (!me) return;
      me->_diag.text = [NSString stringWithFormat:@"iOS 通知权限：%@\n后台保活音频：%@\n%@",
                        authText,
                        [IDKeepAlive isPlaying] ? @"播放中" : @"未播放",
                        [[IDNotifier shared] diagSummary]];
    });
  }];
}

- (void)dealloc {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
}

// UIButton.configuration 的 getter 返回副本，改它的字段不会生效，必须整份写回。
- (void)setConnectTitle:(NSString *)title {
  UIButtonConfiguration *conf = _connect.configuration;
  conf.title = title;
  _connect.configuration = conf;
}

- (UILabel *)sectionTitle:(NSString *)text {
  UILabel *l = [UILabel new];
  l.text = text;
  l.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
  l.textColor = UIColor.secondaryLabelColor;
  return l;
}

- (UIView *)cardWithViews:(NSArray<UIView *> *)views {
  UIView *card = [UIView new];
  card.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
  card.layer.cornerRadius = 16;
  card.layer.cornerCurve = kCACornerCurveContinuous;
  UIStackView *v = [[UIStackView alloc] initWithArrangedSubviews:views];
  v.axis = UILayoutConstraintAxisVertical;
  v.spacing = 6;
  v.translatesAutoresizingMaskIntoConstraints = NO;
  [card addSubview:v];
  [NSLayoutConstraint activateConstraints:@[
    [v.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
    [v.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
    [v.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
    [v.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16],
  ]];
  return card;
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

- (void)handleTap:(UITapGestureRecognizer *)tap {
  // 点在输入框上不收起（让用户直接切换输入框），点其它地方才收。
  UIView *hit = [self.view hitTest:[tap locationInView:self.view] withEvent:nil];
  while (hit && hit != self.view) {
    if ([hit isKindOfClass:[UITextField class]] || [hit isKindOfClass:[UITextView class]]) return;
    hit = hit.superview;
  }
  [self.view endEditing:YES];
}

- (void)dismissKeyboard {
  [self.view endEditing:YES];
}

/** 数字键盘没有回车键，给端口/配对码输入框加一个「完成」工具栏。 */
- (UIToolbar *)doneToolbar {
  UIToolbar *bar = [[UIToolbar alloc] initWithFrame:
      CGRectMake(0, 0, UIScreen.mainScreen.bounds.size.width, 44)];
  UIBarButtonItem *flex = [[UIBarButtonItem alloc]
      initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
  UIBarButtonItem *done = [[UIBarButtonItem alloc]
      initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(dismissKeyboard)];
  bar.items = @[flex, done];
  return bar;
}

@end

#pragma mark - 历史界面

@interface IDHistoryCell : UITableViewCell
@property (nonatomic, strong) UILabel *headLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *bodyLabel;
@end

@implementation IDHistoryCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
  if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _headLabel = [UILabel new];
    _headLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    _headLabel.numberOfLines = 1;
    _metaLabel = [UILabel new];
    _metaLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _metaLabel.textColor = UIColor.secondaryLabelColor;
    _bodyLabel = [UILabel new];
    _bodyLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _bodyLabel.numberOfLines = 0;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_headLabel, _metaLabel, _bodyLabel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 4;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
      [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],
      [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
      [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
      [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
    ]];
  }
  return self;
}

@end

@interface IDGroupCell : UITableViewCell
@property (nonatomic, strong) UILabel *iconLabel;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *countLabel;
@property (nonatomic, strong) UIImageView *chevron;
@end

@implementation IDGroupCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
  if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
    _iconLabel = [UILabel new];
    _iconLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
    _iconLabel.textColor = UIColor.whiteColor;
    _iconLabel.textAlignment = NSTextAlignmentCenter;
    _iconLabel.layer.cornerRadius = 9;
    _iconLabel.layer.masksToBounds = YES;
    _iconLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _iconView = [[UIImageView alloc] init];
    _iconView.contentMode = UIViewContentModeScaleAspectFill;
    _iconView.layer.cornerRadius = 9;
    _iconView.layer.masksToBounds = YES;
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;
    _nameLabel = [UILabel new];
    _nameLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    _nameLabel.numberOfLines = 1;
    _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _countLabel = [UILabel new];
    _countLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _countLabel.textColor = UIColor.secondaryLabelColor;
    _countLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _chevron = [[UIImageView alloc] init];
    _chevron.tintColor = UIColor.secondaryLabelColor;
    _chevron.contentMode = UIViewContentModeCenter;
    _chevron.translatesAutoresizingMaskIntoConstraints = NO;

    [self.contentView addSubview:_iconLabel];
    [self.contentView addSubview:_iconView];
    [self.contentView addSubview:_nameLabel];
    [self.contentView addSubview:_countLabel];
    [self.contentView addSubview:_chevron];
    [NSLayoutConstraint activateConstraints:@[
      [_iconLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
      [_iconLabel.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
      [_iconLabel.widthAnchor constraintEqualToConstant:38],
      [_iconLabel.heightAnchor constraintEqualToConstant:38],
      [_iconView.leadingAnchor constraintEqualToAnchor:_iconLabel.leadingAnchor],
      [_iconView.topAnchor constraintEqualToAnchor:_iconLabel.topAnchor],
      [_iconView.widthAnchor constraintEqualToAnchor:_iconLabel.widthAnchor],
      [_iconView.heightAnchor constraintEqualToAnchor:_iconLabel.heightAnchor],
      [_nameLabel.leadingAnchor constraintEqualToAnchor:_iconLabel.trailingAnchor constant:12],
      [_nameLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],
      [_nameLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_chevron.leadingAnchor constant:-8],
      [_countLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
      [_countLabel.topAnchor constraintEqualToAnchor:_nameLabel.bottomAnchor constant:2],
      [_countLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_chevron.leadingAnchor constant:-8],
      [_countLabel.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
      [_chevron.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
      [_chevron.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
      [_chevron.widthAnchor constraintEqualToConstant:20],
      [_chevron.heightAnchor constraintEqualToConstant:20],
    ]];
  }
  return self;
}

@end

@interface IDHistoryController : UITableViewController
@end

@implementation IDHistoryController {
  NSDateFormatter *_fmt;
  NSArray<NSDictionary *> *_groups;
  NSMutableSet<NSString *> *_expanded;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.title = @"历史消息";
  _fmt = [NSDateFormatter new];
  _fmt.dateFormat = @"MM-dd HH:mm:ss";
  _groups = @[];
  _expanded = [NSMutableSet set];
  self.tableView.rowHeight = UITableViewAutomaticDimension;
  self.tableView.estimatedRowHeight = 90;
  [self.tableView registerClass:[IDHistoryCell class] forCellReuseIdentifier:@"cell"];
  [self.tableView registerClass:[IDGroupCell class] forCellReuseIdentifier:@"group"];

  UILabel *empty = [UILabel new];
  empty.text = @"还没有历史消息\n收到通知后会出现在这里";
  empty.numberOfLines = 0;
  empty.textAlignment = NSTextAlignmentCenter;
  empty.textColor = UIColor.secondaryLabelColor;
  self.tableView.backgroundView = empty;

  self.navigationItem.rightBarButtonItem =
      [[UIBarButtonItem alloc] initWithTitle:@"清空"
                                       style:UIBarButtonItemStylePlain
                                      target:self
                                      action:@selector(confirmClear)];
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(reloadList)
                                               name:IDNotifyStateChanged
                                             object:nil];
}

- (void)dealloc {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  [self reloadList];
}

- (void)reloadList {
  _groups = [[IDHistoryStore shared] groups];
  [self.tableView reloadData];
  self.tableView.backgroundView.hidden = _groups.count > 0;
}

- (BOOL)isExpanded:(NSDictionary *)group {
  return [_expanded containsObject:group[@"key"]];
}

/** 把表格行号映射回「分组行」或「分组里的某条消息」。 */
- (void)locateRow:(NSInteger)row group:(NSDictionary **)outGroup entry:(NSDictionary **)outEntry {
  if (outGroup) *outGroup = nil;
  if (outEntry) *outEntry = nil;
  for (NSDictionary *g in _groups) {
    if (row == 0) {
      if (outGroup) *outGroup = g;
      return;
    }
    row -= 1;
    if ([self isExpanded:g]) {
      NSArray<NSDictionary *> *list = g[@"entries"];
      if (row < (NSInteger)list.count) {
        if (outGroup) *outGroup = g;
        if (outEntry) *outEntry = list[row];
        return;
      }
      row -= (NSInteger)list.count;
    }
  }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
  NSInteger n = 0;
  for (NSDictionary *g in _groups) {
    n += 1;
    if ([self isExpanded:g]) n += (NSInteger)[g[@"entries"] count];
  }
  return n;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
  NSDictionary *g = nil;
  NSDictionary *e = nil;
  [self locateRow:indexPath.row group:&g entry:&e];
  if (e) {
    IDHistoryCell *cell = [tableView dequeueReusableCellWithIdentifier:@"cell" forIndexPath:indexPath];
    NSString *app = e[@"app"] ?: @"未知";
    NSString *title = e[@"title"] ?: @"";
    NSString *text = e[@"text"] ?: @"";
    NSNumber *time = e[@"time"];
    NSDate *date = [time isKindOfClass:[NSNumber class]]
        ? [NSDate dateWithTimeIntervalSince1970:time.doubleValue / 1000.0] : nil;
    cell.headLabel.text = title.length ? title : app;
    cell.metaLabel.text = date ? [_fmt stringFromDate:date] : @"";
    cell.bodyLabel.text = text;
    return cell;
  }

  IDGroupCell *cell = [tableView dequeueReusableCellWithIdentifier:@"group" forIndexPath:indexPath];
  NSString *app = g[@"app"] ?: @"未知";
  cell.nameLabel.text = app;
  cell.countLabel.text = [NSString stringWithFormat:@"%@ 条通知", g[@"count"] ?: @0];
  cell.iconLabel.text = app.length
      ? [app substringWithRange:[app rangeOfComposedCharacterSequenceAtIndex:0]] : @"?";
  cell.iconLabel.backgroundColor = [self colorForApp:app];
  UIImage *icon = [[IDIconStore shared] iconForPackage:g[@"pkg"]];
  cell.iconView.image = icon;
  cell.iconView.hidden = (icon == nil);
  cell.iconLabel.hidden = (icon != nil);
  cell.chevron.image = [UIImage systemImageNamed:
      [self isExpanded:g] ? @"chevron.up" : @"chevron.down"];
  return cell;
}

- (UIColor *)colorForApp:(NSString *)app {
  NSUInteger h = 0;   // 自己算一个稳定的 hash，NSString.hash 每次启动可能不一样
  for (NSUInteger i = 0; i < app.length; i++) {
    h = h * 31 + [app characterAtIndex:i];
  }
  return [UIColor colorWithHue:(h % 360) / 360.0 saturation:0.55 brightness:0.72 alpha:1.0];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
  [tableView deselectRowAtIndexPath:indexPath animated:YES];
  NSDictionary *g = nil;
  NSDictionary *e = nil;
  [self locateRow:indexPath.row group:&g entry:&e];
  if (!g || e) return;    // 只有分组行可展开/收起
  NSString *key = g[@"key"];
  if ([_expanded containsObject:key]) [_expanded removeObject:key];
  else [_expanded addObject:key];
  [self.tableView reloadData];
}

- (void)confirmClear {
  UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"清空历史消息？"
                                                                 message:@"清空后无法恢复"
                                                          preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
  [alert addAction:[UIAlertAction actionWithTitle:@"清空"
                                            style:UIAlertActionStyleDestructive
                                          handler:^(UIAlertAction *action) {
    self->_expanded = [NSMutableSet set];
    [[IDHistoryStore shared] clear];
  }]];
  [self presentViewController:alert animated:YES completion:nil];
}

@end

#pragma mark - 说明界面

@interface IDHelpController : UIViewController
@end

@implementation IDHelpController

- (void)viewDidLoad {
  [super viewDidLoad];
  self.title = @"说明";
  self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

  UIScrollView *scroll = [UIScrollView new];
  scroll.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:scroll];

  UIStackView *stack = [UIStackView new];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.spacing = 12;
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [scroll addSubview:stack];

  [stack addArrangedSubview:[self title:@"使用步骤"]];
  [stack addArrangedSubview:[self cardWithViews:@[
    [self step:@"1. 在 Android 手机上安装「通知桥」APK，并开启通知使用权。"],
    [self step:@"2. 打开 Android 通知桥，点「启动桥接」，复制状态页的 8 位配对码。"],
    [self step:@"3. 在 iDroid 里打开本 App，把配对码填到「连接」页，点「连接」。"],
    [self step:@"4. 在系统设置里允许本 App 通知；Android 端允许后台运行/电池无限制，避免被系统冻结。"],
  ]]];

  [stack addArrangedSubview:[self title:@"说明"]];
  [stack addArrangedSubview:[self cardWithViews:@[
    [self step:@"只有同一台手机上的 iDroid 能用；两端在 127.0.0.1 回环内通信，不经过任何服务器。"],
    [self step:@"通知左侧的 App 图标固定是「通知桥」自己；来源 App 的图标会作为通知附件缩略图或在历史列表中显示。"],
    [self step:@"「历史」页按来源 App 分组，点开可看最近 300 条消息，右上角可清空。"],
  ]]];

  UIButtonConfiguration *conf = UIButtonConfiguration.filledButtonConfiguration;
  conf.title = @"打开系统设置（通知权限）";
  UIButton *settings = [UIButton buttonWithConfiguration:conf primaryAction:nil];
  [settings addTarget:self action:@selector(openSettings) forControlEvents:UIControlEventTouchUpInside];
  [stack addArrangedSubview:settings];

  UILabel *version = [UILabel new];
  version.text = @"NotifyLink 1.12";
  version.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
  version.textColor = UIColor.tertiaryLabelColor;
  version.textAlignment = NSTextAlignmentCenter;
  [stack addArrangedSubview:version];

  [NSLayoutConstraint activateConstraints:@[
    [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
    [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
    [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16],
    [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
    [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:16],
    [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-16],
  ]];
}

- (UILabel *)title:(NSString *)text {
  UILabel *l = [UILabel new];
  l.text = text;
  l.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
  l.textColor = UIColor.secondaryLabelColor;
  return l;
}

- (UILabel *)step:(NSString *)text {
  UILabel *l = [UILabel new];
  l.text = text;
  l.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
  l.textColor = UIColor.labelColor;
  l.numberOfLines = 0;
  return l;
}

- (UIView *)cardWithViews:(NSArray<UIView *> *)views {
  UIView *card = [UIView new];
  card.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
  card.layer.cornerRadius = 16;
  card.layer.cornerCurve = kCACornerCurveContinuous;
  UIStackView *v = [[UIStackView alloc] initWithArrangedSubviews:views];
  v.axis = UILayoutConstraintAxisVertical;
  v.spacing = 10;
  v.translatesAutoresizingMaskIntoConstraints = NO;
  [card addSubview:v];
  [NSLayoutConstraint activateConstraints:@[
    [v.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
    [v.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
    [v.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
    [v.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16],
  ]];
  return card;
}

- (void)openSettings {
  NSURL *url = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
  if (url) [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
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
  nav.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"连接"
                                                  image:[UIImage systemImageNamed:@"link"]
                                                    tag:0];
  UINavigationController *historyNav =
      [[UINavigationController alloc] initWithRootViewController:[IDHistoryController new]];
  historyNav.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"历史"
                                                        image:[UIImage systemImageNamed:@"clock.arrow.circlepath"]
                                                          tag:1];
  UITabBarController *tabs = [UITabBarController new];
  UINavigationController *helpNav =
      [[UINavigationController alloc] initWithRootViewController:[IDHelpController new]];
  helpNav.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"说明"
                                                     image:[UIImage systemImageNamed:@"info.circle"]
                                                       tag:2];
  tabs.viewControllers = @[nav, historyNav, helpNav];
  self.window.rootViewController = tabs;
  [self.window makeKeyAndVisible];
}

- (void)sceneDidDisconnect:(UIScene *)scene { self.window = nil; }

@end

int main(int argc, char **argv) {
  @autoreleasepool {
    return UIApplicationMain(argc, argv, nil, NSStringFromClass(NotifyLinkDelegate.class));
  }
}

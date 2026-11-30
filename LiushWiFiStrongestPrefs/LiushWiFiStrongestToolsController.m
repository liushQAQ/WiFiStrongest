// LiushWiFiStrongestToolsController.m —— WiFi 工具箱界面（v5.5.0）
//
// 数据来源：只读写 snapshot.json（SpringBoard 引擎写的网络快照）+ 系统 ping。
// 不加载 MobileWiFi、不拿 wlan entitlement、不碰关联——面板进程里绝对安全。

#import "LiushWiFiStrongestToolsController.h"
#import "LiushWiFiStrongestPaths.h"
#import "LiushWiFiStrongestNetDiag.h"
#import <UIKit/UIKit.h>

@interface LiushWiFiStrongestToolsController ()
@property (nonatomic, strong) UITextView *resultView;
@property (nonatomic, strong) NSString *lastHost;
@property (nonatomic, assign) BOOL testing;
@end

@implementation LiushWiFiStrongestToolsController

- (void)loadView {
    self.view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 480)];
    if (@available(iOS 13.0, *)) {
        self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    } else {
        self.view.backgroundColor = [UIColor whiteColor];
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"WiFi 工具箱";
    self.lastHost = @"8.8.8.8";

    UIToolbar *bar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 44)];
    bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UIBarButtonItem *flex = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    UIBarButtonItem *refresh = [[UIBarButtonItem alloc] initWithTitle:@"刷新" style:UIBarButtonItemStylePlain target:self action:@selector(liush_refresh)];
    UIBarButtonItem *ping = [[UIBarButtonItem alloc] initWithTitle:@"Ping" style:UIBarButtonItemStylePlain target:self action:@selector(liush_pingPrompt)];
    UIBarButtonItem *trace = [[UIBarButtonItem alloc] initWithTitle:@"路由" style:UIBarButtonItemStylePlain target:self action:@selector(liush_tracePrompt)];
    UIBarButtonItem *roam = [[UIBarButtonItem alloc] initWithTitle:@"漫游" style:UIBarButtonItemStylePlain target:self action:@selector(liush_roamPrompt)];
    UIBarButtonItem *copy = [[UIBarButtonItem alloc] initWithTitle:@"复制" style:UIBarButtonItemStylePlain target:self action:@selector(liush_copy)];
    bar.items = @[ refresh, flex, ping, flex, trace, flex, roam, flex, copy ];
    [self.view addSubview:bar];

    self.resultView = [[UITextView alloc] initWithFrame:CGRectMake(0, 48, self.view.bounds.size.width, self.view.bounds.size.height - 48)];
    self.resultView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.resultView.editable = NO;
    self.resultView.selectable = YES;
    self.resultView.font = [UIFont fontWithName:@"Menlo" size:12] ?: [UIFont systemFontOfSize:12];
    if (@available(iOS 13.0, *)) self.resultView.textColor = [UIColor labelColor];
    self.resultView.backgroundColor = [UIColor clearColor];
    [self.view addSubview:self.resultView];

    [self liush_refresh];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // PSViewController 的 view 尺寸在 push 后才定，这里不手动改 frame——靠 autoresizing。
}

// 读引擎快照并格式化成可复制文本。
- (void)liush_refresh {
    NSString *path = liush_wifistrongest_snapshotPath();
    NSData *data = path.length ? [NSData dataWithContentsOfFile:path] : nil;
    NSDictionary *snap = nil;
    if (data) snap = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];

    NSMutableString *text = [NSMutableString string];
    [text appendString:@"===== WiFi 工具箱 =====\n"];
    if (![snap isKindOfClass:[NSDictionary class]]) {
        [text appendString:@"读不到网络快照。\n请先回到主面板点「立即扫描一次」，引擎扫描后会自动写快照。\n"];
        self.resultView.text = text;
        return;
    }

    NSDictionary *current = snap[@"current"];
    [text appendString:@"\n【当前网络】\n"];
    if ([current isKindOfClass:[NSDictionary class]] && current.count) {
        NSString *ssid = current[@"ssid"] ?: @"";
        NSString *bssid = current[@"bssid"] ?: @"未知";
        NSString *band = current[@"band"] ?: @"未知";
        NSString *security = current[@"security"] ?: @"未知";
        NSInteger channel = [current[@"channel"] integerValue];
        NSInteger rssi = [current[@"rssi"] integerValue];
        NSInteger pct = [current[@"pct"] integerValue];
        [text appendFormat:@"SSID   : %@\n", ssid];
        [text appendFormat:@"BSSID  : %@\n", bssid];
        [text appendFormat:@"频段   : %@ (信道 %ld)\n", band, (long)channel];
        [text appendFormat:@"加密   : %@\n", security];
        [text appendFormat:@"信号   : %ld dBm (%ld%%)\n", (long)rssi, (long)pct];
    } else {
        [text appendString:@"未连接 WiFi / 未读到当前网络\n"];
    }

    NSArray *networks = snap[@"networks"];
    [text appendFormat:@"\n【附近网络】共 %lu 个（按信号排序）\n", (unsigned long)(networks ? networks.count : 0)];
    [text appendString:@"信号    频段     信道  BSSID             SSID\n"];
    [text appendString:@"------------------------------------------------------------\n"];
    if ([networks isKindOfClass:[NSArray class]]) {
        for (NSDictionary *net in networks) {
            if (![net isKindOfClass:[NSDictionary class]]) continue;
            NSInteger rssi = [net[@"rssi"] integerValue];
            NSString *band = net[@"band"] ?: @"-";
            NSInteger channel = [net[@"channel"] integerValue];
            NSString *bssid = net[@"bssid"] ?: @"-";
            NSString *ssid = net[@"ssid"] ?: @"";
            NSString *mark = [net[@"current"] boolValue] ? @"*" : @" ";
            [text appendFormat:@"%@%4ld  %-7@ %3ld  %-17@ %@\n",
                mark, (long)rssi, band, (long)channel, bssid, ssid];
        }
    }
    NSString *note = snap[@"note"];
    if (note.length) [text appendFormat:@"\n提示：%@\n", note];
    [text appendString:@"\n（* = 当前连接；点顶部「Ping/路由/漫游」开始诊断，结果追加在下方）\n"];
    self.resultView.text = text;
}

- (void)liush_append:(NSString *)block {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableString *text = [self.resultView.text mutableCopy] ?: [NSMutableString string];
        [text appendString:@"\n"];
        [text appendString:block];
        self.resultView.text = text;
        [self.resultView scrollRangeToVisible:NSMakeRange(self.resultView.text.length, 0)];
    });
}

// 弹输入框取目标主机。
- (void)liush_promptHost:(NSString *)title message:(NSString *)message action:(void (^)(NSString *host))handler {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = self.lastHost ?: @"8.8.8.8";
        tf.keyboardType = UIKeyboardTypeURL;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.placeholder = @"域名或 IP，如 192.168.1.1 / 8.8.8.8";
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"开始" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        NSString *host = alert.textFields.firstObject.text;
        host = [host stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (host.length == 0) host = @"8.8.8.8";
        if (self) { self.lastHost = host; handler(host); }
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)liush_pingPrompt {
    if (self.testing) { [self liush_busy]; return; }
    __weak typeof(self) weakSelf = self;
    [self liush_promptHost:@"Ping 测试" message:@"默认 5 个包，统计丢包率与延迟（含抖动）。" action:^(NSString *host) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self.testing = YES;
        [self liush_append:[NSString stringWithFormat:@"----- Ping %@（5 包）开始 -----\n", host]];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *r = [LiushWiFiStrongestNetDiag liush_wifistrongest_pingHost:host count:5 timeout:2];
            NSString *block = [NSString stringWithFormat:
                @"结果：发 %@ 收 %@ 丢包 %@%%\n延迟 最小 %@ / 平均 %@ / 最大 %@ ms，抖动 %@ ms\n%@\n----------------------------",
                r[@"sent"], r[@"received"], r[@"loss"], r[@"min"], r[@"avg"], r[@"max"], r[@"jitter"],
                [r[@"ok"] boolValue] ? @"链路正常" : @"目标不可达或系统 ping 不可用"];
            [self liush_append:block];
            if (self) self.testing = NO;
        });
    }];
}

- (void)liush_tracePrompt {
    if (self.testing) { [self liush_busy]; return; }
    __weak typeof(self) weakSelf = self;
    [self liush_promptHost:@"路由追踪" message:@"用 ping TTL 逐跳探测，最多 20 跳（不依赖系统 traceroute）。" action:^(NSString *host) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self.testing = YES;
        [self liush_append:[NSString stringWithFormat:@"----- 路由追踪 %@ 开始 -----\n", host]];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *r = [LiushWiFiStrongestNetDiag liush_wifistrongest_traceHost:host maxHops:20 timeout:1];
            NSMutableString *block = [NSMutableString string];
            NSArray *hops = r[@"hops"] ?: @[];
            for (NSDictionary *hop in hops) {
                [block appendFormat:@"%2@  %-16@  %@ ms\n",
                    hop[@"ttl"], hop[@"ip"], hop[@"rtt"]];
            }
            [block appendFormat:@"%@\n----------------------------", [r[@"reached"] boolValue] ? @"已到达目标" : @"未到达（可能被防火墙拦截）"];
            [self liush_append:block];
            if (self) self.testing = NO;
        });
    }];
}

- (void)liush_roamPrompt {
    if (self.testing) { [self liush_busy]; return; }
    __weak typeof(self) weakSelf = self;
    [self liush_promptHost:@"漫游 / 链路质量测试" message:@"默认 20 秒，每秒 ping 一包并采样当前 RSSI，统计丢包、延迟抖动与信号波动。" action:^(NSString *host) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self.testing = YES;
        [self liush_append:[NSString stringWithFormat:@"----- 漫游测试 %@（20 秒）开始 -----\n", host]];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSInteger (^rssiBlock)(void) = ^NSInteger {
                NSData *d = [NSData dataWithContentsOfFile:liush_wifistrongest_snapshotPath()];
                NSDictionary *s = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
                NSDictionary *cur = s[@"current"];
                return [cur isKindOfClass:[NSDictionary class]] ? [cur[@"rssi"] integerValue] : 0;
            };
            NSDictionary *r = [LiushWiFiStrongestNetDiag liush_wifistrongest_roamTestHost:host
                duration:20 interval:1 rssiBlock:rssiBlock
                progress:^(NSInteger done, NSInteger total) {
                    // 进度不刷 textview（避免频繁重排），只在标题显示。
                    dispatch_async(dispatch_get_main_queue(), ^{
                        __strong typeof(weakSelf) s = weakSelf;
                        if (s) s.title = [NSString stringWithFormat:@"漫游 %ld/%ld", (long)done, (long)total];
                    });
                }
                cancel:^BOOL { return NO; }];
            NSString *block = [NSString stringWithFormat:
                @"结果：发 %@ 收 %@ 丢包 %@%%\n延迟 平均 %@ / 最大 %@ ms，抖动 %@ ms\n信号 最小 %@ / 最大 %@ / 平均 %@ dBm\n历时 %.1f 秒\n----------------------------",
                r[@"sent"], r[@"received"], r[@"loss"], r[@"avg"], r[@"max"], r[@"jitter"],
                r[@"rssiMin"], r[@"rssiMax"], r[@"rssiAvg"], [r[@"duration"] doubleValue]];
            [self liush_append:block];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (s) s.title = @"WiFi 工具箱";
                if (s) s.testing = NO;
            });
        });
    }];
}

- (void)liush_busy {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"正在测试"
        message:@"上一项诊断还在跑，等它结束再来。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)liush_copy {
    [UIPasteboard generalPasteboard].string = self.resultView.text ?: @"";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"已复制"
        message:@"网络信息和诊断结果已复制到剪贴板。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

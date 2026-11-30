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

    // v5.6.1 修复：工具栏原先加在 view 的 y=0，被设置导航栈的半透明导航栏盖住，
    // 导致「工具/刷新/复制」三个按钮完全看不见、8 项菜单无从打开。
    // 改挂到 navigationItem（导航栏本身），100% 可见可点；按用户习惯「工具」放最右。
    UIBarButtonItem *copy = [[UIBarButtonItem alloc] initWithTitle:@"复制" style:UIBarButtonItemStylePlain target:self action:@selector(liush_copy)];
    UIBarButtonItem *refresh = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(liush_refresh)];
    UIBarButtonItem *tools = [[UIBarButtonItem alloc] initWithTitle:@"工具" style:UIBarButtonItemStyleDone target:self action:@selector(liush_toolMenu)];
    self.navigationItem.rightBarButtonItems = @[ tools, refresh, copy ];

    // 工具栏移到导航栏后，文本框铺满整个内容区（从 y=0 起）。
    self.resultView = [[UITextView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, self.view.bounds.size.height)];
    self.resultView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.resultView.editable = NO;
    self.resultView.selectable = YES;
    self.resultView.font = [UIFont fontWithName:@"Menlo" size:12] ?: [UIFont systemFontOfSize:12];
    if (@available(iOS 13.0, *)) self.resultView.textColor = [UIColor labelColor];
    self.resultView.backgroundColor = [UIColor clearColor];
    self.resultView.contentInset = UIEdgeInsetsMake(8, 8, 8, 8);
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
    [text appendString:@"\n（* = 当前连接；点右上角「工具」打开 8 项调试菜单，结果追加在下方）\n"];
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
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            @try {
                NSDictionary *r = [LiushWiFiStrongestNetDiag liush_wifistrongest_pingHost:host count:5 timeout:2];
                NSString *block = [NSString stringWithFormat:
                    @"结果：发 %@ 收 %@ 丢包 %@%%\n延迟 最小 %@ / 平均 %@ / 最大 %@ ms，抖动 %@ ms\n%@\n----------------------------",
                    r[@"sent"], r[@"received"], r[@"loss"], r[@"min"], r[@"avg"], r[@"max"], r[@"jitter"],
                    [r[@"ok"] boolValue] ? @"链路正常" : @"目标不可达或系统 ping 不可用"];
                [self liush_append:block];
            } @catch (NSException *e) {
                [self liush_append:[NSString stringWithFormat:@"Ping 异常：%@\n----------------------------", e.reason]];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (s) s.testing = NO;
            });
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
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            @try {
                NSDictionary *r = [LiushWiFiStrongestNetDiag liush_wifistrongest_traceHost:host maxHops:20 timeout:1];
                NSMutableString *block = [NSMutableString string];
                NSArray *hops = r[@"hops"] ?: @[];
                for (NSDictionary *hop in hops) {
                    [block appendFormat:@"%2@  %-16@  %@ ms\n",
                        hop[@"ttl"], hop[@"ip"], hop[@"rtt"]];
                }
                [block appendFormat:@"%@\n----------------------------", [r[@"reached"] boolValue] ? @"已到达目标" : @"未到达（可能被防火墙拦截）"];
                [self liush_append:block];
            } @catch (NSException *e) {
                [self liush_append:[NSString stringWithFormat:@"路由追踪异常：%@\n----------------------------", e.reason]];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (s) s.testing = NO;
            });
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
            @try {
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
            } @catch (NSException *e) {
                [self liush_append:[NSString stringWithFormat:@"漫游测试异常：%@\\n----------------------------", e.reason]];
            }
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

#pragma mark - v5.6.0 完整工具菜单

- (void)liush_toolMenu {
    if (self.testing) { [self liush_busy]; return; }
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"网络调试工具"
        message:@"全部只读 / 系统命令，绝不触发切换，不会安全模式。"
        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    NSArray *items = @[
        @{ @"t":@"Ping 测试（丢包/延迟/抖动）", @"a":NSStringFromSelector(@selector(liush_pingPrompt)) },
        @{ @"t":@"路由追踪（逐跳）", @"a":NSStringFromSelector(@selector(liush_tracePrompt)) },
        @{ @"t":@"漫游/链路质量（信号曲线）", @"a":NSStringFromSelector(@selector(liush_roamPrompt)) },
        @{ @"t":@"本机网络信息（IP/网关/DNS/BSSID）", @"a":NSStringFromSelector(@selector(liush_localInfo)) },
        @{ @"t":@"局域网设备扫描（在线设备/MAC）", @"a":NSStringFromSelector(@selector(liush_scanLAN)) },
        @{ @"t":@"IP 空闲检测（占用/空闲地址）", @"a":NSStringFromSelector(@selector(liush_ipIdle)) },
        @{ @"t":@"端口探测（服务是否开放）", @"a":NSStringFromSelector(@selector(liush_portProbe)) },
        @{ @"t":@"DNS 解析（域名→IP）", @"a":NSStringFromSelector(@selector(liush_dnsResolve)) },
    ];
    for (NSDictionary *item in items) {
        NSString *selName = [item[@"a"] copy];
        [sheet addAction:[UIAlertAction actionWithTitle:item[@"t"] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            SEL sel = NSSelectorFromString(selName);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            [self performSelector:sel];
#pragma clang diagnostic pop
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width - 30, 30, 1, 1);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)liush_localInfo {
    // v5.6.2：本机信息内部要 spawn route/arp（秒级），绝不允许在主线程同步跑——
    // 这正是「工具箱一使用就闪退」的头号嫌疑。统一后台执行 + 异常兑底。
    __weak typeof(self) weakSelf = self;
    [self liush_append:@"----- 本机网络信息 -----\n"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSString *block;
        @try {
            NSDictionary *r = [LiushWiFiStrongestNetDiag liush_wifistrongest_localInfo];
            block = [r[@"raw"] stringByAppendingString:@"\n----------------------------"];
        } @catch (NSException *e) {
            block = [NSString stringWithFormat:@"本机信息读取异常：%@\n----------------------------", e.reason];
        }
        [self liush_append:block ?: @"读取失败\n----------------------------"];
    });
}

// 网段扫描/空闲检测共用的进度提示：标题显示进度，跑完恢复。
- (void)liush_runSweep:(NSString *)title task:(NSDictionary * (^)(void (^)(NSInteger, NSInteger), BOOL (^)(void)))task {
    self.testing = YES;
    [self liush_append:[NSString stringWithFormat:@"----- %@（扫描 /24 网段，约 20~40 秒）-----\n", title]];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSString *raw = nil;
        @try {
            NSDictionary *r = task(^(NSInteger done, NSInteger total) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) s = weakSelf;
                    if (s) s.title = [NSString stringWithFormat:@"%@ %ld/%ld", title, (long)done, (long)total];
                });
            }, ^BOOL { return NO; });
            raw = [r[@"raw"] isKindOfClass:[NSString class]] ? r[@"raw"] : nil;
        } @catch (NSException *e) {
            raw = [NSString stringWithFormat:@"扫描异常：%@", e.reason];
        }
        [self liush_append:[NSString stringWithFormat:@"%@\n----------------------------", raw ?: @"扫描失败"]];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s) { s.title = @"WiFi 工具箱"; s.testing = NO; }
        });
    });
}

- (void)liush_scanLAN {
    [self liush_runSweep:@"局域网设备扫描" task:^NSDictionary *(void (^p)(NSInteger, NSInteger), BOOL (^c)(void)) {
        return [LiushWiFiStrongestNetDiag liush_wifistrongest_scanLANWithProgress:p cancel:c];
    }];
}

- (void)liush_ipIdle {
    [self liush_runSweep:@"IP 空闲检测" task:^NSDictionary *(void (^p)(NSInteger, NSInteger), BOOL (^c)(void)) {
        return [LiushWiFiStrongestNetDiag liush_wifistrongest_ipIdleWithProgress:p cancel:c];
    }];
}

- (void)liush_portProbe {
    __weak typeof(self) weakSelf = self;
    [self liush_promptHost:@"端口探测" message:@"探测目标主机常用端口是否开放（网关填 192.168.x.1）。" action:^(NSString *host) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self.testing = YES;
        [self liush_append:[NSString stringWithFormat:@"----- 端口探测 %@ 开始 -----\n", host]];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            @try {
                NSDictionary *r = [LiushWiFiStrongestNetDiag liush_wifistrongest_probeHost:host ports:nil];
                [self liush_append:[NSString stringWithFormat:@"%@\n----------------------------", r[@"raw"] ?: @"探测失败"]];
            } @catch (NSException *e) {
                [self liush_append:[NSString stringWithFormat:@"端口探测异常：%@\n----------------------------", e.reason]];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (s) s.testing = NO;
            });
        });
    }];
}

- (void)liush_dnsResolve {
    __weak typeof(self) weakSelf = self;
    [self liush_promptHost:@"DNS 解析" message:@"域名 → IP，用系统 getaddrinfo。" action:^(NSString *host) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self.testing = YES;
        [self liush_append:[NSString stringWithFormat:@"----- DNS 解析 %@ -----\n", host]];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            @try {
                NSDictionary *r = [LiushWiFiStrongestNetDiag liush_wifistrongest_resolveHost:host];
                [self liush_append:[NSString stringWithFormat:@"%@\n----------------------------", r[@"raw"] ?: @"解析失败"]];
            } @catch (NSException *e) {
                [self liush_append:[NSString stringWithFormat:@"DNS 解析异常：%@\n----------------------------", e.reason]];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (s) s.testing = NO;
            });
        });
    }];
}

@end

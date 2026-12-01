// LiushWiFiWiFiPage.xm —— iOS 系统 WiFi 页每行网络名下方叠加详情（v5.6.3 重写）
//
// 对齐 GoodWiFi 基础数据展示：BSSID / 2.4G-5G / 信道 / WPA2-WPA3 / dBm。
//
// ============ v5.6.3 为什么之前一直「零注入」（实证定位）============
// 解剖 GoodWiFi 1.7.1（strings 实证）发现它 hook 的类名是：
//     APNetworksController / APKnownNetworksController / APTableCell
// 并且先 dlopen 了 /System/Library/PreferenceBundles/AirPortSettings.bundle/AirPortSettings。
// —— iOS 15/16 的设置「无线局域网」页真实实现就在 AirPortSettings.bundle 里，类名是 AP*，
//    而 WF*（WFAirportViewController/WFNetworkListCell）是 iOS 17+ WiFiKit 的新实现。
// 本机是 iOS 16.3 → 真实类是 AP*。v5.6.0~5.6.2 全程 hook 的是 WF* 和基类 PSListController，
// 打的全是空气，自然一行都挂不上。
//
// v5.6.3 修法：
//   1. %ctor 里先 dlopen AirPortSettings.bundle，让 AP* 类在设置进程里注册；
//   2. 精确 hook APNetworksController 的 tableView:cellForRowAtIndexPath: / willDisplayCell；
//   3. hook APTableCell 的 layoutSubviews 兜底（cell 自绘时刷）；
//   4. 保留 WF* 与 PSListController 兜底，兼容 iOS 17+；
//   5. decorateCell 改为每次从当前文本重算 base（不再用关联对象缓存），兼容 cell 复用。
//
// ============ 安全红线（v5.3.0 血泪教训，绝不违反）============
// 1. 只读 snapshot.json（SpringBoard 引擎写好），零 dlopen MobileWiFi、
//    零 ScanAsync、零 Associate、零「进页面强制重扫」。
// 2. 不改 tableView dataSource/numberOfRows 结构，只在已有 cell 的 label
//    文本尾部追加后缀；无匹配什么都不做。
// 3. 一切 @try/@catch 包裹，Preferences 里出错最多这行不显示，绝不闪退设置。

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <substrate.h>
#import <dlfcn.h>
#import <string.h>
#import <stdlib.h>
#import "LiushWiFiStrongestPaths.h"
#import "LiushWiFiStrongestLog.h"

#pragma mark - 快照读取（2 秒缓存，只读文件，零私有 API）

static NSDictionary *liush_wifistrongest_pageSnapshot(void) {
    static NSDictionary *cached;
    static NSDate *cachedAt;
    NSDate *now = [NSDate date];
    if (!cachedAt || -[cachedAt timeIntervalSinceDate:now] < -2.0) {
        NSString *path = liush_wifistrongest_snapshotPath();
        NSData *data = path.length ? [NSData dataWithContentsOfFile:path] : nil;
        id decoded = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        cached = [decoded isKindOfClass:[NSDictionary class]] ? decoded : @{};
        cachedAt = now;
    }
    return cached;
}

// ssid -> "  -55dBm·5G/信道44·WPA2/WPA3·aa:bb:cc:dd:ee:ff" 映射。
static NSDictionary<NSString *, NSString *> *liush_wifistrongest_suffixMap(void) {
    NSDictionary *snap = liush_wifistrongest_pageSnapshot();
    NSArray *networks = snap[@"networks"];
    NSDictionary *current = snap[@"current"];

    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
    if ([networks isKindOfClass:[NSArray class]]) {
        for (id item in networks) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSString *ssid = item[@"ssid"];
            if (![ssid isKindOfClass:[NSString class]] || ssid.length == 0) continue;
            NSMutableArray *parts = [NSMutableArray array];
            NSInteger rssi = [item[@"rssi"] integerValue];
            if (rssi < 0 && rssi > -100) [parts addObject:[NSString stringWithFormat:@"-%lddBm", (long)(-rssi)]];
            NSString *band = item[@"band"];
            NSInteger channel = [item[@"channel"] integerValue];
            NSString *shortBand = [band isEqualToString:@"5GHz"] ? @"5G" :
                                  ([band isEqualToString:@"2.4GHz"] ? @"2.4G" :
                                   ([band isEqualToString:@"5/6GHz"] ? @"5G" : band));
            if (shortBand.length && ![shortBand isEqualToString:@"未知"]) {
                if (channel > 0) [parts addObject:[NSString stringWithFormat:@"%@/信道%ld", shortBand, (long)channel]];
                else [parts addObject:shortBand];
            }
            NSString *security = item[@"security"];
            if ([security isKindOfClass:[NSString class]] && security.length &&
                ![security isEqualToString:@"未知"]) [parts addObject:security];
            NSString *bssid = item[@"bssid"];
            if ([bssid isKindOfClass:[NSString class]] && bssid.length > 3 &&
                ![bssid isEqualToString:@"未知"]) [parts addObject:bssid];
            if (parts.count == 0) continue;
            NSString *suffix = [parts componentsJoinedByString:@"·"];
            BOOL isCurrent = [item[@"current"] boolValue] ||
                ([current isKindOfClass:[NSDictionary class]] && [ssid isEqualToString:current[@"ssid"]]);
            if (!map[ssid]) map[ssid] = isCurrent ? [@"● " stringByAppendingString:suffix] : suffix;
        }
    }
    // networks 为空时（没扫到附近网），至少把当前连接网的信息显示出来。
    if ([current isKindOfClass:[NSDictionary class]]) {
        NSString *ssid = current[@"ssid"];
        if ([ssid isKindOfClass:[NSString class]] && ssid.length && !map[ssid]) {
            NSMutableArray *parts = [NSMutableArray array];
            NSInteger rssi = [current[@"rssi"] integerValue];
            if (rssi < 0 && rssi > -100) [parts addObject:[NSString stringWithFormat:@"-%lddBm", (long)(-rssi)]];
            NSString *band = current[@"band"];
            NSInteger channel = [current[@"channel"] integerValue];
            NSString *shortBand = [band isEqualToString:@"5GHz"] ? @"5G" :
                                  ([band isEqualToString:@"2.4GHz"] ? @"2.4G" :
                                   ([band isEqualToString:@"5/6GHz"] ? @"5G" : band));
            if (shortBand.length && ![shortBand isEqualToString:@"未知"]) {
                if (channel > 0) [parts addObject:[NSString stringWithFormat:@"%@/信道%ld", shortBand, (long)channel]];
                else [parts addObject:shortBand];
            }
            NSString *security = current[@"security"];
            if ([security isKindOfClass:[NSString class]] && security.length &&
                ![security isEqualToString:@"未知"]) [parts addObject:security];
            NSString *bssid = current[@"bssid"];
            if ([bssid isKindOfClass:[NSString class]] && bssid.length > 3 &&
                ![bssid isEqualToString:@"未知"]) [parts addObject:bssid];
            if (parts.count) map[ssid] = [@"● " stringByAppendingString:[parts componentsJoinedByString:@"·"]];
        }
    }
    return map;
}

#pragma mark - 标签递归查找 + 装饰

static void liush_wifistrongest_collectLabels(UIView *view, NSMutableArray<UILabel *> *out) {
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:[UILabel class]]) [out addObject:(UILabel *)sub];
        liush_wifistrongest_collectLabels(sub, out);
    }
}

static BOOL liush_wifistrongest_stripKnownSuffix(NSString *text, NSString **outBase) {
    NSArray *marks = @[ @"  -", @"● ", @" -" ];
    for (NSString *mark in marks) {
        NSRange r = [text rangeOfString:mark];
        if (r.location > 0) { *outBase = [text substringToIndex:r.location]; return YES; }
        if (r.location == 0 && [mark isEqualToString:@"● "]) {
            NSRange rest = [text rangeOfString:@"  -" options:0 range:NSMakeRange(2, text.length > 2 ? text.length - 2 : 0)];
            *outBase = rest.location != NSNotFound ? [text substringToIndex:rest.location] : text;
            return YES;
        }
    }
    *outBase = text;
    return NO;
}

// v5.6.3：不再用关联对象缓存 base。cell 复用时 label.text 会被 APTableCell 重置成新 SSID，
// 缓存会让旧 base 错配。改为「每次从当前文本重算 base」，strip 幂等，复用也永远正确。
static void liush_wifistrongest_decorateCell(UITableViewCell *cell) {
    NSDictionary<NSString *, NSString *> *map = liush_wifistrongest_suffixMap();
    if (map.count == 0) return;
    NSMutableArray<UILabel *> *labels = [NSMutableArray array];
    liush_wifistrongest_collectLabels(cell, labels);
    for (UILabel *label in labels) {
        NSString *text = label.text;
        if (![text isKindOfClass:[NSString class]] || text.length == 0) continue;

        NSString *base = nil;
        // 1) 精确命中（最常见：label 就是纯 SSID）
        if (map[text]) {
            base = text;
        } else {
            // 2) 剥掉已知后缀再命中
            NSString *stripped = nil;
            liush_wifistrongest_stripKnownSuffix(text, &stripped);
            if (map[stripped]) base = stripped;
            // 3) 前缀容错（GoodWiFi 等已加过别的后缀时）
            if (!base) {
                for (NSString *ssid in map) {
                    if (ssid.length < 2) continue;
                    if ([stripped hasPrefix:ssid]) { base = ssid; break; }
                    if ([text hasPrefix:ssid]) { base = ssid; break; }
                }
            }
        }
        if (!base) continue;
        NSString *suffix = map[base];
        if (!suffix) continue;
        NSString *decorated = [NSString stringWithFormat:@"%@  %@", base, suffix];
        if (![decorated isEqualToString:text]) label.text = decorated;
        break;  // 一个 cell 只装饰第一枚命中标签
    }
}

#pragma mark - 挂钩（每类每方法独立 orig，存关联对象，避免多类共享指针错乱）

static const char liush_wifistrongestOrigKey = 0;

static void liush_wifistrongest_setOrig(Class cls, SEL sel, IMP orig) {
    NSMutableDictionary *box = objc_getAssociatedObject(cls, &liush_wifistrongestOrigKey);
    if (!box) {
        box = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(cls, &liush_wifistrongestOrigKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    box[NSStringFromSelector(sel)] = [NSValue valueWithPointer:(void *)orig];
}

static IMP liush_wifistrongest_getOrig(id self, SEL sel) {
    Class cls = object_getClass(self);
    while (cls) {
        NSMutableDictionary *box = objc_getAssociatedObject(cls, &liush_wifistrongestOrigKey);
        NSValue *v = box[NSStringFromSelector(sel)];
        if (v) return (IMP)[v pointerValue];
        cls = class_getSuperclass(cls);
    }
    return NULL;
}

static void liush_wifistrongest_hookWillDisplay(id self, SEL _cmd, UITableView *tv,
                                                UITableViewCell *cell, NSIndexPath *ip) {
    IMP orig = liush_wifistrongest_getOrig(self, _cmd);
    if (orig) ((void (*)(id, SEL, UITableView *, UITableViewCell *, NSIndexPath *))orig)(self, _cmd, tv, cell, ip);
    @try { liush_wifistrongest_decorateCell(cell); } @catch (__unused NSException *e) {}
}

static UITableViewCell *liush_wifistrongest_hookCellForRow(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip) {
    IMP orig = liush_wifistrongest_getOrig(self, _cmd);
    UITableViewCell *cell = orig ? ((UITableViewCell *(*)(id, SEL, UITableView *, NSIndexPath *))orig)(self, _cmd, tv, ip) : nil;
    @try { if (cell) liush_wifistrongest_decorateCell(cell); } @catch (__unused NSException *e) {}
    return cell;
}

static void liush_wifistrongest_hookLayout(id self, SEL _cmd) {
    IMP orig = liush_wifistrongest_getOrig(self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    @try { if ([self isKindOfClass:[UITableViewCell class]]) liush_wifistrongest_decorateCell((UITableViewCell *)self); }
    @catch (__unused NSException *e) {}
}

#pragma mark - 挂载

static BOOL liush_wifistrongest_hookClass(Class cls, NSMutableArray<NSString *> *hooked) {
    if (!cls) return NO;  // 懒加载框架类可能尚未加载，NULL 类绝不喂 runtime API
    BOOL did = NO;
    SEL sels[] = {
        @selector(tableView:willDisplayCell:forRowAtIndexPath:),
        @selector(tableView:cellForRowAtIndexPath:),
        @selector(layoutSubviews),
    };
    IMP hooks[] = {
        (IMP)liush_wifistrongest_hookWillDisplay,
        (IMP)liush_wifistrongest_hookCellForRow,
        (IMP)liush_wifistrongest_hookLayout,
    };
    for (int i = 0; i < 3; i++) {
        Method m = class_getInstanceMethod(cls, sels[i]);
        if (!m) continue;
        IMP cur = method_getImplementation(m);
        if (cur == hooks[i]) continue;  // 已挂过
        IMP orig = NULL;
        MSHookMessageEx(cls, sels[i], hooks[i], &orig);
        liush_wifistrongest_setOrig(cls, sels[i], orig);
        did = YES;
    }
    if (did) [hooked addObject:NSStringFromClass(cls)];
    return did;
}

// v5.6.3 核心：主动 dlopen WiFi 相关框架，让 WF*/AP* 类在设置进程注册后再挂。
// 实证依据（本机 iOS 16.3 崩溃日志 loaded images）：
//   Preferences 进程加载了 WiFiKitUI.framework(1128) 与 WiFiKit.framework(1132)，
//   而 AirPortSettings.bundle 一次都没加载 → 本机 WiFi 页真实实现是 WiFiKitUI 的 WF* 类。
//   v5.6.1/5.6.2 在 %ctor 里 objc_getClass("WFAirportViewController") 拿到 NULL（WiFiKit
//   尚未 dlopen），靠 PSListController 重试又因 WFAirportViewController 未必是它子类而失败，
//   所以「零注入」。GoodWiFi 的做法正是先 dlopen 再 hook——这里照做，三路径全试。
static void liush_wifistrongest_loadWiFiBundles(void) {
    static BOOL loaded = NO;
    if (loaded) return;
    const char *paths[] = {
        "/System/Library/PrivateFrameworks/WiFiKitUI.framework/WiFiKitUI",
        "/System/Library/PrivateFrameworks/WiFiKit.framework/WiFiKit",
        "/System/Library/PreferenceBundles/AirPortSettings.bundle/AirPortSettings",
        NULL
    };
    BOOL any = NO;
    for (int i = 0; paths[i]; i++) {
        @try {
            void *h = dlopen(paths[i], RTLD_LAZY);
            if (h) any = YES;
            [LiushWiFiStrongestLog liush_wifistrongest_log:
                @"WiFi页注入(v5.6.3)：dlopen %s → %s", paths[i], h ? "成功" : "跳过"];
        } @catch (__unused NSException *e) {}
    }
    loaded = any;
}

// 容错枚举：不硬编码类名，扫描运行时所有类，挑出 WiFi 页相关的 Controller / Cell 全挂。
// 解决 iOS 小版本改名（AP* / WF* / WiFi* 都可能）导致「猜错类名」的历史问题。
static void liush_wifistrongest_enumerateHooks(NSMutableArray<NSString *> *hooked) {
    unsigned int count = 0;
    Class *classes = objc_copyClassList(&count);
    if (!classes) return;
    for (unsigned int i = 0; i < count; i++) {
        Class cls = classes[i];
        const char *name = class_getName(cls);
        if (!name) continue;
        BOOL relevant = NO;
        if (strstr(name, "Airport") || strstr(name, "AirPort") ||
            strstr(name, "NetworkListCell") || strstr(name, "NetworksController") ||
            strstr(name, "WFNetwork") || strstr(name, "WFAirport")) {
            relevant = YES;
        }
        if (!relevant) continue;
        BOOL isVC = [cls isSubclassOfClass:[UIViewController class]];
        BOOL isCell = [cls isSubclassOfClass:[UITableViewCell class]];
        if (!isVC && !isCell) continue;
        NSString *clsName = [NSString stringWithUTF8String:name];
        if ([hooked containsObject:clsName]) continue;
        // 只挂有明确方法的类，避免给无关类白挂。
        if (!class_getInstanceMethod(cls, @selector(tableView:cellForRowAtIndexPath:)) &&
            !class_getInstanceMethod(cls, @selector(tableView:willDisplayCell:forRowAtIndexPath:)) &&
            !class_getInstanceMethod(cls, @selector(layoutSubviews))) continue;
        liush_wifistrongest_hookClass(cls, hooked);
    }
    free(classes);
}

// 全局：是否已成功挂到至少一个「WiFi 页专属类」（WF*/AP*，不含 PSListController 兜底）。
// 一旦为 YES，retryHooks 不再全量扫类，避免每次打开设置页卡顿。
static BOOL liush_wifistrongest_wifiHooked = NO;

static void liush_wifistrongest_retryHooks(void) {
    if (liush_wifistrongest_wifiHooked) return;
    @try {
        liush_wifistrongest_loadWiFiBundles();
        NSMutableArray<NSString *> *hooked = [NSMutableArray array];
        // 精确类名优先（GoodWiFi 实证 + iOS 16/17 常见名）
        NSArray *names = @[
            @"WFAirportViewController", @"WFNetworkListCell",
            @"WFKnownNetworksViewController", @"WFKnownNetworkDetailsViewController",
            @"APNetworksController", @"APKnownNetworksController", @"APTableCell",
            @"WiFiSettingsController", @"WiFiDetailsViewController",
        ];
        for (NSString *name in names) liush_wifistrongest_hookClass(objc_getClass(name.UTF8String), hooked);
        // 容错枚举兜底（覆盖未知改名）
        liush_wifistrongest_enumerateHooks(hooked);
        if (hooked.count) {
            liush_wifistrongest_wifiHooked = YES;
            [LiushWiFiStrongestLog liush_wifistrongest_log:
                @"WiFi页注入(v5.6.3)：挂载成功 %lu个 %@", (unsigned long)hooked.count,
                [hooked componentsJoinedByString:@","]];
        }
    } @catch (__unused NSException *e) {}
}

static IMP liush_wifistrongest_origPSViewDidLoad = NULL;
static IMP liush_wifistrongest_origPSCellForRow = NULL;
static IMP liush_wifistrongest_origPSWillDisplay = NULL;
static const char liush_wifistrongestPSWiFiPageKey = 0;

static void liush_wifistrongest_psViewDidLoad(id self, SEL _cmd) {
    if (liush_wifistrongest_origPSViewDidLoad)
        ((void (*)(id, SEL))liush_wifistrongest_origPSViewDidLoad)(self, _cmd);
    // 每次打开设置页都补挂一次（内部幂等：已挂的方法直接跳过）。
    liush_wifistrongest_retryHooks();
    @try {
        NSString *name = NSStringFromClass([self class]);
        BOOL isWiFiPage = [name containsString:@"WiFi"] || [name containsString:@"wifi"] ||
                          [name containsString:@"AirPort"] || [name containsString:@"Airport"] ||
                          [name containsString:@"APNetwork"];
        if (isWiFiPage) objc_setAssociatedObject(self, &liush_wifistrongestPSWiFiPageKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } @catch (__unused NSException *e) {}
}

static UITableViewCell *liush_wifistrongest_psCellForRow(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip) {
    UITableViewCell *cell = liush_wifistrongest_origPSCellForRow
        ? ((UITableViewCell *(*)(id, SEL, UITableView *, NSIndexPath *))liush_wifistrongest_origPSCellForRow)(self, _cmd, tv, ip)
        : nil;
    @try {
        if (cell && objc_getAssociatedObject(self, &liush_wifistrongestPSWiFiPageKey))
            liush_wifistrongest_decorateCell(cell);
    } @catch (__unused NSException *e) {}
    return cell;
}

static void liush_wifistrongest_psWillDisplay(id self, SEL _cmd, UITableView *tv,
                                              UITableViewCell *cell, NSIndexPath *ip) {
    if (liush_wifistrongest_origPSWillDisplay)
        ((void (*)(id, SEL, UITableView *, UITableViewCell *, NSIndexPath *))liush_wifistrongest_origPSWillDisplay)(self, _cmd, tv, cell, ip);
    @try {
        if (cell && objc_getAssociatedObject(self, &liush_wifistrongestPSWiFiPageKey))
            liush_wifistrongest_decorateCell(cell);
    } @catch (__unused NSException *e) {}
}

%ctor {
    @autoreleasepool {
        // 本文件只服务于设置 App（Preferences 进程）。SpringBoard 里绝不 dlopen 设置 bundle、
        // 绝不挂设置页类——那是引擎（Main.xm）的地盘。进程名不符直接退出，零副作用。
        NSString *procName = [[NSProcessInfo processInfo] processName] ?: @"";
        if (![procName isEqualToString:@"Preferences"]) return;

        NSMutableArray<NSString *> *hooked = [NSMutableArray array];

        // 0) 主动 dlopen WiFiKitUI / WiFiKit / AirPortSettings，确保 WF*/AP* 类此刻已注册。
        //    这是 v5.6.3 的关键——%ctor 阶段这些框架默认还没被设置 App 拉起来，
        //    objc_getClass 全 NULL，v5.6.1/5.6.2 因此一个 hook 都没挂上。
        liush_wifistrongest_loadWiFiBundles();

        // 1) 精确类名（GoodWiFi 实证 + iOS 16/17 常见名）
        NSArray *exactNames = @[ @"WFAirportViewController", @"WFNetworkListCell",
                                 @"WFKnownNetworksViewController", @"WFKnownNetworkDetailsViewController",
                                 @"APNetworksController", @"APKnownNetworksController", @"APTableCell",
                                 @"WiFiSettingsController", @"WiFiDetailsViewController" ];
        for (NSString *name in exactNames) {
            Class cls = objc_getClass(name.UTF8String);
            if (cls) liush_wifistrongest_hookClass(cls, hooked);
        }

        // 2) 容错枚举兜底：覆盖未知改名（AP*/WF*/WiFi* 都可能，扫运行时全类）
        liush_wifistrongest_enumerateHooks(hooked);
        // 挂到 WiFi 专属类就置全局标志，后续 psViewDidLoad 不再全量扫类（防卡顿）。
        if (hooked.count > 0) liush_wifistrongest_wifiHooked = YES;

        // 3) 基类兜底：PSListController（设置 App 所有列表页基类）。
        //    子类若 override 会绕过，所以仅作「没 override 的页面」兜底，不指望它当主力。
        Class psClass = objc_getClass("PSListController");
        if (psClass) {
            SEL psSels[] = {
                @selector(viewDidLoad),
                @selector(tableView:cellForRowAtIndexPath:),
                @selector(tableView:willDisplayCell:forRowAtIndexPath:),
            };
            IMP psHooks[] = {
                (IMP)liush_wifistrongest_psViewDidLoad,
                (IMP)liush_wifistrongest_psCellForRow,
                (IMP)liush_wifistrongest_psWillDisplay,
            };
            IMP *psOrigs[] = {
                &liush_wifistrongest_origPSViewDidLoad,
                &liush_wifistrongest_origPSCellForRow,
                &liush_wifistrongest_origPSWillDisplay,
            };
            for (int i = 0; i < 3; i++) {
                if (class_getInstanceMethod(psClass, psSels[i])) {
                    MSHookMessageEx(psClass, psSels[i], psHooks[i], psOrigs[i]);
                }
            }
            [hooked addObject:@"PSListController"];
        }

        // 4) 诊断日志：写进插件运行日志，面板「复制日志」即可读到，实证挂没挂上。
        NSString *snapPath = liush_wifistrongest_snapshotPath();
        NSData *snapData = snapPath.length ? [NSData dataWithContentsOfFile:snapPath] : nil;
        NSDictionary *snap = nil;
        if (snapData.length) snap = [NSJSONSerialization JSONObjectWithData:snapData options:0 error:NULL];
        NSUInteger netCount = [snap[@"networks"] isKindOfClass:[NSArray class]] ? [snap[@"networks"] count] : 0;
        [LiushWiFiStrongestLog liush_wifistrongest_log:
            @"WiFi页注入(v5.6.3)：进程=%@ | 挂载类=%lu个 %@ | 快照网络=%lu | 快照文件=%@",
            procName, (unsigned long)hooked.count,
            hooked.count ? [hooked componentsJoinedByString:@","] : @"无(页面未打开或类名不匹配)",
            (unsigned long)netCount, snapData.length ? @"有" : @"缺失"];
    }
}

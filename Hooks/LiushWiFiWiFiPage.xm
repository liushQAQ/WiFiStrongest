// LiushWiFiWiFiPage.xm —— iOS 系统 WiFi 页每行网络名下方叠加详情（v5.6.1 修复）
//
// 对齐 GoodWiFi 基础数据展示：BSSID / 2.4G-5G / 信道 / WPA2-WPA3 / dBm。
//
// ============ v5.6.0 为什么没生效（v5.6.1 修复）============
// 1. 类名过滤写成 "WiFi"（W-i-F-i），真机实际是 "WF" 开头
//    （WFAirportViewController / WFNetworkListCell）——第二个字符就对不上，
//    objc_copyClassList 全部被 continue 跳过，一个 hook 都没挂。
// 2. 只钩 willDisplayCell，GoodWiFi 1.7.1 实证用的是 cellForRowAtIndexPath:
//    和 layoutSubviews；本机 iOS 16 上 willDisplayCell 未必走。
// 3. %ctor 硬卡进程名 == "Preferences"，一旦进程名不符整个 return。
// v5.6.1：精确类名优先 + WF 前缀容错枚举；三个方法全钩；不硬卡进程名
// （靠 WF 类天然区分进程，SpringBoard 里没有这些类）；挂载结果写运行日志。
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
    // v5.6.1：networks 为空时（没扫到附近网），至少把当前连接网的信息显示出来——
    // snapshot.current 由引擎心跳每 5 秒写一次，永远有值，保证页面「有信息」。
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

static void liush_wifistrongest_decorateCell(UITableViewCell *cell) {
    NSDictionary<NSString *, NSString *> *map = liush_wifistrongest_suffixMap();
    if (map.count == 0) return;
    NSMutableArray<UILabel *> *labels = [NSMutableArray array];
    liush_wifistrongest_collectLabels(cell, labels);
    for (UILabel *label in labels) {
        NSString *text = label.text;
        if (![text isKindOfClass:[NSString class]] || text.length == 0) continue;
        NSString *base = objc_getAssociatedObject(label, @selector(liushBase));
        if (!base) {
            NSString *stripped = nil;
            liush_wifistrongest_stripKnownSuffix(text, &stripped);
            base = stripped;
            // 清理后若是某个 ssid 的子串/超串，统一用 ssid 本身作 key，容忍 GoodWiFi 等插件已加的后缀。
            NSString *matched = nil;
            for (NSString *ssid in map) {
                if ([base isEqualToString:ssid]) { matched = ssid; break; }
                if ([base hasPrefix:ssid] && ssid.length > (matched.length ? matched.length : 0)) matched = ssid;
                if ([ssid hasPrefix:base] && base.length > 2 && ssid.length > (matched.length ? matched.length : 0)) matched = ssid;
            }
            if (matched) base = matched;
            objc_setAssociatedObject(label, @selector(liushBase), base, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSString *suffix = map[base];
        if (!suffix) continue;
        NSString *decorated = [NSString stringWithFormat:@"%@  %@", base, suffix];
        if (![decorated isEqualToString:text]) label.text = decorated;
        break;  // 一个 cell 只装饰第一枚命中标签
    }
}

#pragma mark - 挂钩（每类每方法独立 orig，存关联对象，避免多类共享指针错乱）

// 关键：MSHookMessageEx 的 original 出参若用全局共享指针，后挂的类会覆盖前一个，
// 导致前类的 orig 调到后类实现 → UI 错乱/崩溃。改为按「类对象+selector」存独立 orig。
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

#pragma mark - 挂载（精确类名优先 + WF 前缀容错；不硬卡进程名）

static BOOL liush_wifistrongest_hookClass(Class cls, NSMutableArray<NSString *> *hooked) {
    if (!cls) return NO;  // v5.6.2：懒加载框架类可能尚未加载，NULL 类绝不喂 runtime API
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

// v5.6.2 关键修复：懒加载时序。WFAirportViewController 等 WF 类在 AirPortUI
// 框架里，Preferences 进程刚启动（本文件 %ctor 执行时）框架还没 dlopen，
// objc_getClass 全部返回 NULL——v5.6.1 因此一个 hook 都没挂上，「WiFi 页无显示」。
// 修法：钩住 PSListController（iOS 16 WiFi 页就是它的子类，且设置面板启动即加载），
// 每次打开任何设置页（含 WiFi 页）都重试挂载；此时框架必然已加载。
static IMP liush_wifistrongest_origPSViewDidLoad = NULL;
static IMP liush_wifistrongest_origPSCellForRow = NULL;
static IMP liush_wifistrongest_origPSWillDisplay = NULL;
static const char liush_wifistrongestPSWiFiPageKey = 0;

static void liush_wifistrongest_retryHooks(void) {
    @try {
        NSMutableArray<NSString *> *hooked = [NSMutableArray array];
        NSArray *names = @[ @"WFAirportViewController", @"WFNetworkListCell",
                            @"WFKnownNetworksViewController", @"WFKnownNetworkDetailsViewController",
                            @"WiFiSettingsController", @"WiFiDetailsViewController",
                            @"WiFiSettingsViewController" ];
        for (NSString *name in names) liush_wifistrongest_hookClass(objc_getClass(name.UTF8String), hooked);
        if (hooked.count) {
            [LiushWiFiStrongestLog liush_wifistrongest_log:
                @"WiFi页注入(v5.6.2)：延迟挂载成功 %lu个 %@", (unsigned long)hooked.count,
                [hooked componentsJoinedByString:@","]];
        }
    } @catch (__unused NSException *e) {}
}

static void liush_wifistrongest_psViewDidLoad(id self, SEL _cmd) {
    if (liush_wifistrongest_origPSViewDidLoad)
        ((void (*)(id, SEL))liush_wifistrongest_origPSViewDidLoad)(self, _cmd);
    // 每次打开设置页都补挂一次（内部幂等：已挂的方法直接跳过）。
    liush_wifistrongest_retryHooks();
    // iOS 16 WiFi 页 = PSListController 子类直接驱动 tableView：类名含 WiFi/AirPort
    // 的页面走本文件顶部的 decorateCell 装饰（其余设置页零处理零开销）。
    @try {
        NSString *name = NSStringFromClass([self class]);
        BOOL isWiFiPage = [name containsString:@"WiFi"] || [name containsString:@"wifi"] ||
                          [name containsString:@"AirPort"] || [name containsString:@"Airport"];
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
        NSMutableArray<NSString *> *hooked = [NSMutableArray array];

        // 0) v5.6.2 核心：钩 PSListController（设置 App 的所有列表页基类，启动即加载）。
        //    iOS 16 WiFi 页就是它的子类——这才是当前系统真正驱动的路径；
        //    WF 类懒加载，等页面打开时由 psViewDidLoad 重试挂载。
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

        // 1) 精确类名（GoodWiFi 1.7.1 / iOS 16 实证存在；懒加载则由 psViewDidLoad 重试）
        NSArray *exactNames = @[ @"WFAirportViewController", @"WFNetworkListCell",
                                 @"WFKnownNetworksViewController", @"WFKnownNetworkDetailsViewController",
                                 @"WiFiSettingsController", @"WiFiDetailsViewController" ];
        for (NSString *name in exactNames) {
            Class cls = objc_getClass(name.UTF8String);
            if (cls) liush_wifistrongest_hookClass(cls, hooked);
        }

        // 2) 容错枚举：WF/WiFi 前缀且含 Controller/Cell 的 UIKit 类（适配 iOS 17/18 改名）
        unsigned int count = 0;
        Class *classes = objc_copyClassList(&count);
        for (unsigned int i = 0; i < count; i++) {
            Class cls = classes[i];
            const char *name = class_getName(cls);
            BOOL wfPrefix = (name[0] == 'W' && (name[1] == 'F' || (name[1] == 'i' && name[2] == 'F' && name[3] == 'i')));
            if (!wfPrefix) continue;
            NSString *clsName = [NSString stringWithUTF8String:name];
            if (!([clsName containsString:@"Controller"] || [clsName containsString:@"Cell"])) continue;
            if (!([cls isSubclassOfClass:[UIViewController class]] || [cls isSubclassOfClass:[UITableViewCell class]])) continue;
            if ([hooked containsObject:clsName]) continue;
            // 没有可挂方法就跳过，避免给无关 WF*Cell 白挂钩。
            if (!class_getInstanceMethod(cls, @selector(tableView:cellForRowAtIndexPath:)) &&
                !class_getInstanceMethod(cls, @selector(tableView:willDisplayCell:forRowAtIndexPath:)) &&
                !class_getInstanceMethod(cls, @selector(layoutSubviews))) continue;
            liush_wifistrongest_hookClass(cls, hooked);
        }
        free(classes);

        // 3) 诊断日志：写进插件运行日志，面板「复制日志」即可读到，实证挂没挂上。
        NSString *process = [[NSProcessInfo processInfo] processName] ?: @"?";
        NSString *snapPath = liush_wifistrongest_snapshotPath();
        NSData *snapData = snapPath.length ? [NSData dataWithContentsOfFile:snapPath] : nil;
        NSDictionary *snap = nil;
        if (snapData.length) snap = [NSJSONSerialization JSONObjectWithData:snapData options:0 error:NULL];
        NSUInteger netCount = [snap[@"networks"] isKindOfClass:[NSArray class]] ? [snap[@"networks"] count] : 0;
        [LiushWiFiStrongestLog liush_wifistrongest_log:
            @"WiFi页注入(v5.6.2)：进程=%@ | 挂载类=%lu个 %@ | 快照网络=%lu | 快照文件=%@",
            process, (unsigned long)hooked.count,
            hooked.count ? [hooked componentsJoinedByString:@","] : @"无(页面未打开或类名不匹配)",
            (unsigned long)netCount, snapData.length ? @"有" : @"缺失"];
    }
}

// LiushWiFiWiFiPage.xm —— 在 iOS 系统 WiFi 页每行网络名下方叠加详情（v5.6.0）
//
// 对齐 GoodWiFi 的基础数据展示：BSSID / 2.4G-5G 频段 / 信道 / WPA2-WPA3 加密 / dBm。
// 老总明确要求：纳入插件后不能丢 GoodWiFi 这个基础能力，且要加上新增的诊断。
//
// ============ 安全红线（v5.3.0 血泪教训，绝不违反）============
// 1. 只在 com.apple.Preferences 进程挂载；SpringBoard 进程一行都不碰。
// 2. 只读 snapshot.json（SpringBoard 引擎写好的），零 dlopen MobileWiFi、零
//    ScanAsync、零 Associate、零「进页面强制重扫」——v5.3.0 就是详情页扫描按钮
//    触发 MobileWiFi 扫描导致安全模式，本文件绝不做任何触发扫描的动作。
// 3. 不改 tableView dataSource / numberOfRows / cellForRow 结构，只在已有 cell
//    的 label 文本尾部追加后缀；无匹配什么都不做。
// 4. 一切 @try/@catch 包裹，Preferences 里出错最多这一行不显示，绝不闪退设置。
//
// 挂载方式沿用 v5.2.4 已验证的运行时发现：枚举 WiFi*Controller + MSHookMessageEx
// 钩 willDisplayCell，不硬编码类名（iOS 16/17/18 类名不一致时也能挂上）。

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <substrate.h>
#import "LiushWiFiStrongestPaths.h"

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

// ssid -> "  -55dBm·5G/信道44·WPA2/WPA3·aa:bb:cc:dd:ee:ff" 的映射。
static NSDictionary<NSString *, NSString *> *liush_wifistrongest_suffixMap(void) {
    NSDictionary *snap = liush_wifistrongest_pageSnapshot();
    NSArray *networks = snap[@"networks"];
    NSDictionary *current = snap[@"current"];
    if (![networks isKindOfClass:[NSArray class]]) return @{};

    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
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
                              ([band isEqualToString:@"2.4GHz"] ? @"2.4G" : band);
        if (shortBand.length) {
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
        NSString *suffix = [@"  " stringByAppendingString:[parts componentsJoinedByString:@"·"]];
        // 当前连接的网络额外加「当前」标记；同名取信号最强（networks 已按信号排序，首次即最强）。
        BOOL isCurrent = [item[@"current"] boolValue] ||
            ([current isKindOfClass:[NSDictionary class]] && [ssid isEqualToString:current[@"ssid"]]);
        if (isCurrent) suffix = [@"● " stringByAppendingString:suffix];
        if (!map[ssid]) map[ssid] = suffix;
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

static void liush_wifistrongest_decorateCell(UITableViewCell *cell) {
    NSDictionary<NSString *, NSString *> *map = liush_wifistrongest_suffixMap();
    if (map.count == 0) return;
    NSMutableArray<UILabel *> *labels = [NSMutableArray array];
    liush_wifistrongest_collectLabels(cell, labels);
    for (UILabel *label in labels) {
        NSString *text = label.text;
        if (![text isKindOfClass:[NSString class]] || text.length == 0) continue;
        // 原始标题记在关联对象里，防 cell 复用时重复追加。
        NSString *base = objc_getAssociatedObject(label, @selector(liushBase));
        if (!base) {
            // 去掉可能的旧后缀（从 "  -" 或 "● " 截断）
            NSRange dash = [text rangeOfString:@"  -"];
            NSRange dot = [text rangeOfString:@"● "];
            if (dash.location != NSNotFound) base = [text substringToIndex:dash.location];
            else if (dot.location == 0) {
                NSRange rest = [text rangeOfString:@"  -" options:0 range:NSMakeRange(2, text.length-2)];
                base = rest.location != NSNotFound ? [text substringToIndex:rest.location] : text;
            } else base = text;
            objc_setAssociatedObject(label, @selector(liushBase), base, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSString *suffix = map[base];
        if (!suffix) continue;
        NSString *decorated = [[base stringByAppendingString:@"  "] stringByAppendingString:suffix];
        if (![decorated isEqualToString:text]) label.text = decorated;
        break;  // 一个 cell 只装饰第一枚命中的标签
    }
}

#pragma mark - 运行时挂钩（只读装饰，绝不触发扫描）

static void (*orig_willDisplay)(id, SEL, UITableView *, UITableViewCell *, NSIndexPath *);
static void liush_wifistrongest_hookWillDisplay(id self, SEL _cmd, UITableView *tableView,
                                                UITableViewCell *cell, NSIndexPath *indexPath) {
    orig_willDisplay(self, _cmd, tableView, cell, indexPath);
    @try {
        liush_wifistrongest_decorateCell(cell);
    } @catch (__unused NSException *e) {
        // 系统 WiFi 页任何私有 UI 变化都不允许波及设置本身。
    }
}

%ctor {
    @autoreleasepool {
        NSString *process = [[NSProcessInfo processInfo] processName];
        if (![process isEqualToString:@"Preferences"]) return;

        // 枚举全部 WiFi*Controller 的 UIViewController 子类，能处理表格行的全挂。
        unsigned int count = 0;
        Class *classes = objc_copyClassList(&count);
        SEL displaySel = @selector(tableView:willDisplayCell:forRowAtIndexPath:);
        for (unsigned int i = 0; i < count; i++) {
            Class cls = classes[i];
            const char *name = class_getName(cls);
            if (name[0] != 'W' || name[1] != 'i' || name[2] != 'F' || name[3] != 'i') continue;
            NSString *clsName = [NSString stringWithUTF8String:name];
            if (![clsName containsString:@"Controller"]) continue;
            if (![cls isSubclassOfClass:[UIViewController class]]) continue;
            Method display = class_getInstanceMethod(cls, displaySel);
            if (!display) continue;
            // 只钩一次：检查 IMP 是否已是我们的，避免重复挂载。
            IMP current = method_getImplementation(display);
            if (current == (IMP)liush_wifistrongest_hookWillDisplay) continue;
            MSHookMessageEx(cls, displaySel, (IMP)liush_wifistrongest_hookWillDisplay,
                            (IMP *)&orig_willDisplay);
        }
        free(classes);
    }
}

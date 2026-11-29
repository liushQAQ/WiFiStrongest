// LiushWiFiHelper —— WiFi 择优切换 v5.4.0 的进程外执行工具。
//
// 背景（交接卡「核心问题」）：SpringBoard 进程内直接调 MobileWiFi 的关联，
// 过渡期一翻动就 respring，三次实证、进程内加固十几版无效——这是 iOS 16 上
// 这条路的本病。v5.4.0 按老总拍板把「执行连接」移出 SpringBoard：
// 决策（何时切/切到哪）留在引擎，执行（扫描+关联）由本独立 root 进程完成。
//
// 架构参照 wifiutil（qpiu/wifiutil，MIT，十年生产验证）：
//   独立进程 + com.apple.wifi.manager-access entitlement + 直接链接 MobileWiFi。
//
// 用法：
//   liushwifihelper join <ssid>
// 行为：扫描 → 按 SSID 找网络（找不到退回已存网络列表，自带凭据）→ 关联
//       → 把业务结果写入结果文件 → 以退出码 0（成功）/ 非 0（失败）退出。
// 超时全部内置（扫描 15s / 关联 30s），父进程（引擎）另有 35s waitpid 兜底。

#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <string.h>
#ifdef THEOS_PACKAGE_SCHEME_ROOTHIDE
#import <roothide.h>
#endif

// ---- MobileWiFi 私有符号直接声明（链接 theos SDK 的 MobileWiFi.tbd）----
// 签名以本机实证为准，不照抄 wifiutil 老头文件：
//   * WiFiDeviceClientScanAsync      —— 4 参 C 函数指针形式（SpringBoard 内 tweak
//     以 dlsym 同形式扫描常年正常，与 wifiutil 一致）。
//   * WiFiDeviceClientAssociateAsync —— iOS 16 实证是三参 block 形式（tweak 以
//     dlsym 同形式三次切换成功）；wifiutil 头文件里的 5 参 C 回调是 iOS 7 时代
//     签名，已变，禁止照抄。
typedef void *__liush_manager_ref;
typedef void *__liush_device_ref;
typedef void *__liush_network_ref;

extern __liush_manager_ref WiFiManagerClientCreate(CFAllocatorRef allocator, uint32_t flags);
extern __liush_device_ref WiFiManagerClientGetDevice(__liush_manager_ref manager);
extern CFArrayRef WiFiManagerClientCopyDevices(__liush_manager_ref manager);
extern void WiFiManagerClientScheduleWithRunLoop(__liush_manager_ref manager,
                                                 CFRunLoopRef runLoop, CFStringRef mode);
extern CFArrayRef WiFiManagerClientCopyNetworks(__liush_manager_ref manager);
extern int WiFiDeviceClientScanAsync(__liush_device_ref device, CFDictionaryRef options,
                                     void (*callback)(__liush_device_ref, CFArrayRef,
                                                      CFErrorRef, void *),
                                     void *token);
extern void WiFiDeviceClientAssociateAsync(__liush_device_ref device,
                                           __liush_network_ref network,
                                           void (^callback)(int result));
extern CFStringRef WiFiNetworkGetSSID(__liush_network_ref network);
extern int WiFiNetworkGetRSSI(__liush_network_ref network);

// ---- 结果文件 ----
// 与 SpringBoard 侧约定：/var/mobile 是真实用户目录，rootless/roothide 都不加安装前缀。
// roothide 映射与 Paths.h（tweak 侧）保持同一套 #ifdef，两端永远写同一个文件。
static NSString *liush_helper_resultPath(void) {
    NSString *path = @"/var/mobile/Library/Caches/com.liush.wifistrongest/helper_result.plist";
#ifdef THEOS_PACKAGE_SCHEME_ROOTHIDE
    return jbroot(path);
#else
    return path;
#endif
}

// 业务结果码（写进结果文件，供引擎与日志判读）：
//   0  = 关联成功
//   10 = WiFiManagerClientCreate 返回 NULL（缺 manager-access entitlement）
//   11 = 拿不到 WiFi 设备
//   12 = 扫描回调超时未到达
//   13 = 扫描结果与已存网络都找不到目标 SSID
//   14 = 关联回调超时未到达
//   20 = 用法错误；21 = SSID 为空；其他 = 系统关联回传的错误码原样透传
static void liush_helper_writeResult(int code, NSString *ssid, NSString *detail) {
    @autoreleasepool {
        NSString *path = liush_helper_resultPath();
        [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                                  withIntermediateDirectories:YES attributes:nil error:NULL];
        NSDictionary *result = @{
            @"code": @(code),
            @"ssid": ssid ?: @"",
            @"detail": detail ?: @"",
            @"timestamp": @([[NSDate date] timeIntervalSince1970]),
        };
        [result writeToFile:path atomically:YES];
    }
}

// ---- 扫描回调状态（回调经调度的 runloop 在主线程投递，与轮询同线程，无锁）----
static int g_scanDone = 0;
static NSArray *g_scanLive = nil;  // 回调结果的引用拷贝（借用+拷贝，绝不碰回调数组生命周期）

static void liush_helper_scanCallback(__liush_device_ref device, CFArrayRef results,
                                      CFErrorRef error, void *token) {
    // 铁律（交接卡 5.3.3 血案）：私有 CF 回调一律借用+拷贝，禁止 CFBridgingRelease。
    NSMutableArray *live = [NSMutableArray array];
    if (results) {
        NSArray *bridged = (__bridge NSArray *)results;
        if ([bridged isKindOfClass:[NSArray class]]) [live addObjectsFromArray:bridged];
    }
    g_scanLive = live;
    g_scanDone = 1;
}

// 在扫描结果数组里按 SSID 找网络；命中则 CFRetain 出来独享（关联期间系统持续持有指针，
// 对象绝不能在关联完成前被释放——v5.3.9 保活结论：无效于崩溃但对生命周期正确）。
static __liush_network_ref liush_helper_findNetwork(NSArray *list, CFStringRef want, NSInteger *outRSSI) {
    for (id item in list) {
        __liush_network_ref network = (__bridge __liush_network_ref)item;
        CFStringRef name = WiFiNetworkGetSSID(network);
        if (!name || CFGetTypeID(name) != CFStringGetTypeID()) continue;
        if (CFStringCompare(name, want, 0) != 0) continue;
        CFRetain(network);
        if (outRSSI) *outRSSI = WiFiNetworkGetRSSI(network);
        return network;
    }
    return NULL;
}

// runloop 轮询：0.5s 一拍，回调只置标志（不碰 runloop——回调若不在调度线程执行，
// 在回调里 Stop 会停错对象）。截止时间到了就放弃，绝不无限等待。
static void liush_helper_waitFlag(int *flag, NSTimeInterval timeoutSeconds) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeoutSeconds];
    while (!*flag && [deadline timeIntervalSinceNow] > 0) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.5, false);
    }
}

// v5.4.1 修复（真机 .ips 实证 liushwifihelper-2026-11-29-195214）：
// iOS 16 的 WiFiManagerClient 是 XPC 异步客户端，Create 之后内部设备字典要等
// wifid 回包（经调度的 runloop 投递）才填好。CLI 主线程不转 runloop 就调
// GetDevice = 读半初始化悬挂字典 = SIGBUS（栈：objc_msgSend(hash) ←
// objectForKey: ← WiFiManagerClientGetDevice ← main，启动后 113ms）。
// SpringBoard 内引擎没这问题是因为主 runloop 常跑；CLI 必须自己先转几圈。
static void liush_helper_warmRunLoop(NSTimeInterval seconds) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([deadline timeIntervalSinceNow] > 0) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.25, false);
    }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 3 || strcmp(argv[1], "join") != 0) {
            liush_helper_writeResult(20, nil, @"用法: liushwifihelper join <ssid>");
            return 2;
        }
        NSString *ssid = [NSString stringWithUTF8String:argv[2]];
        if (ssid.length == 0) {
            liush_helper_writeResult(21, nil, @"SSID 为空");
            return 2;
        }

        __liush_manager_ref manager = WiFiManagerClientCreate(kCFAllocatorDefault, 0);
        if (!manager) {
            // 返回 NULL = 缺 com.apple.wifi.manager-access（entitlement 没嵌入或无效）
            liush_helper_writeResult(10, ssid, @"WiFiManagerClientCreate 返回 NULL：缺 manager-access entitlement");
            return 1;
        }
        // 回调走 runloop 投递，必须先把 manager 挂上主 runloop（与 tweak 侧同配方）。
        WiFiManagerClientScheduleWithRunLoop(manager, CFRunLoopGetMain(), kCFRunLoopCommonModes);
        // 先转 runloop 等 XPC 握手完成，再碰设备 API（v5.4.1 真机 SIGBUS 修复）。
        liush_helper_warmRunLoop(2.5);

        __liush_device_ref device = WiFiManagerClientGetDevice(manager);
        if (!device) {
            CFArrayRef devices = WiFiManagerClientCopyDevices(manager);
            if (devices && CFArrayGetCount(devices) > 0) {
                device = (__liush_device_ref)CFArrayGetValueAtIndex(devices, 0);
                CFRetain(device);
            }
            if (devices) CFRelease(devices);
        }
        if (!device) {
            // 还没就绪就再等一拍（绝不无休止重试 GetDevice——未就绪时它内部会崩）。
            liush_helper_warmRunLoop(2.0);
            device = WiFiManagerClientGetDevice(manager);
        }
        if (!device) {
            liush_helper_writeResult(11, ssid, @"拿不到 WiFi 设备");
            return 1;
        }

        // ---- 第一阶段：扫描（15s 截止）----
        g_scanDone = 0;
        g_scanLive = nil;
        WiFiDeviceClientScanAsync(device, (__bridge CFDictionaryRef)@{}, liush_helper_scanCallback, NULL);
        liush_helper_waitFlag(&g_scanDone, 15.0);
        if (!g_scanDone) {
            liush_helper_writeResult(12, ssid, @"扫描回调 15s 未到达");
            return 1;
        }

        // ---- 第二阶段：定位目标网络（现场扫描优先 → 已存网络兜底）----
        CFStringRef want = CFStringCreateWithCString(kCFAllocatorDefault, argv[2], kCFStringEncodingUTF8);
        NSInteger targetRSSI = 0;
        NSString *source = @"";
        __liush_network_ref target = liush_helper_findNetwork(g_scanLive, want, &targetRSSI);
        if (target) {
            source = @"现场扫描";
        } else {
            // 兜底：已存网络列表自带凭据（不在现场结果里也允许尝试关联）。
            CFArrayRef known = WiFiManagerClientCopyNetworks(manager);
            if (known) {
                NSMutableArray *knownList = [NSMutableArray array];
                for (CFIndex i = 0; i < CFArrayGetCount(known); i++) {
                    [knownList addObject:(__bridge id)CFArrayGetValueAtIndex(known, i)];
                }
                CFRelease(known);  // Copy 规则归我们释放；元素已被 knownList 持有
                target = liush_helper_findNetwork(knownList, want, &targetRSSI);
                if (target) source = @"已存网络";
            }
        }
        CFRelease(want);
        if (!target) {
            liush_helper_writeResult(13, ssid, @"扫描与已存网络都找不到该 SSID");
            return 1;
        }

        // ---- 第三阶段：关联（30s 截止；三参 block 形式 = 本机实证签名）----
        // __block 必须：block 捕获局部变量默认按值拷贝，不加 __block 回调的写入
        // 主循环永远看不见（等到 30s 超时，白切一次）。
        __block int assocCode = -1;
        __block int assocDone = 0;
        WiFiDeviceClientAssociateAsync(device, target, ^(int result) {
            assocCode = result;
            assocDone = 1;
        });
        liush_helper_waitFlag(&assocDone, 30.0);
        CFRelease(target);
        if (!assocDone) {
            liush_helper_writeResult(14, ssid, @"关联回调 30s 未到达");
            return 1;
        }

        liush_helper_writeResult(assocCode, ssid,
            [NSString stringWithFormat:@"%@ rssi=%ld", source, (long)targetRSSI]);
        return assocCode == 0 ? 0 : 1;
    }
}

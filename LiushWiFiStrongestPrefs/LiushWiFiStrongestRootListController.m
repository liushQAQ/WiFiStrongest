#import "LiushWiFiStrongestRootListController.h"
#import "LiushWiFiStrongestPreferences.h"
#import "LiushWiFiStrongestConfig.h"
#import "LiushWiFiStrongestLog.h"
#import "LiushWiFiStrongestWhitelistController.h"
#import "LiushWiFiStrongestToolsController.h"
#import "LiushWiFiStrongestCrashCollector.h"
#import <Preferences/PSSpecifier.h>
#import <UIKit/UIKit.h>


@interface LiushWiFiStrongestRootListController ()
@property (nonatomic, strong) PSSpecifier *whitelistSpecifier;
@end

@implementation LiushWiFiStrongestRootListController

- (NSMutableArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *items = [[self loadSpecifiersFromPlistName:@"LiushWiFiStrongestRoot"
                                                           target:self] mutableCopy];
        // 白名单那行换成可点进去的管理页，右侧显示已加数量。
        for (NSUInteger index = 0; index < items.count; index++) {
            PSSpecifier *specifier = items[index];
            if (![[specifier propertyForKey:@"key"] isEqualToString:@"whitelist"]) continue;
            PSSpecifier *link = [PSSpecifier preferenceSpecifierNamed:@"白名单 SSID（可加多个）"
                                                              target:self
                                                                 set:nil
                                                                 get:@selector(liush_wifistrongest_whitelistSummary:)
                                                              detail:[LiushWiFiStrongestWhitelistController class]
                                                                cell:PSLinkCell
                                                                edit:nil];
            [link setProperty:@"whitelist" forKey:@"key"];
            [link setProperty:[specifier propertyForKey:@"footerText"] forKey:@"footerText"];
            items[index] = link;
            self.whitelistSpecifier = link;
            break;
        }
        // v5.5.0：WiFi 工具箱（BSSID/频段/信号查看 + ping/路由/漫游测试）
        [items addObject:[PSSpecifier preferenceSpecifierNamed:@"WiFi 工具箱" target:self
                     set:nil get:nil detail:nil cell:PSGroupCell edit:nil]];
        PSSpecifier *tools = [PSSpecifier preferenceSpecifierNamed:@"查看 WiFi 信息 / 网络诊断"
                                                            target:self
                                                               set:nil
                                                               get:nil
                                                            detail:[LiushWiFiStrongestToolsController class]
                                                              cell:PSLinkCell
                                                              edit:nil];
        [tools setProperty:@"查看当前网络的 BSSID、信道、2.4G/5G 频段、加密与信号，附近网络列表，以及 ping / 路由追踪 / 漫游测试。只读快照 + 系统 ping，不碰关联。"
                forKey:@"footerText"];
        [items addObject:tools];
        [items addObject:[PSSpecifier preferenceSpecifierNamed:@"诊断" target:self
                     set:nil get:nil detail:nil cell:PSGroupCell edit:nil]];
        [self liush_wifistrongest_addButton:@"运行自检（写日志）" action:@selector(liush_wifistrongest_selfCheck:) to:items];
        [self liush_wifistrongest_addButton:@"立即扫描一次" action:@selector(liush_wifistrongest_forceScanOnce:) to:items];
        [self liush_wifistrongest_addButton:@"查看运行日志" action:@selector(liush_wifistrongest_showLog:) to:items];
        [self liush_wifistrongest_addButton:@"复制日志（发 AI 排障）" action:@selector(liush_wifistrongest_copyLog:) to:items];
        [self liush_wifistrongest_addButton:@"复制崩溃日志（查安全模式）" action:@selector(liush_wifistrongest_copyCrashReport:) to:items];
        [self liush_wifistrongest_addButton:@"分享崩溃文件（发 AI）" action:@selector(liush_wifistrongest_shareCrashFile:) to:items];
        [self liush_wifistrongest_addButton:@"清空日志" action:@selector(liush_wifistrongest_clearLog:) to:items];
        [items addObject:[PSSpecifier preferenceSpecifierNamed:@"关于" target:self
                     set:nil get:nil detail:nil cell:PSGroupCell edit:nil]];
        [self liush_wifistrongest_addButton:@"项目主页（GitHub）" action:@selector(liush_wifistrongest_openProjectPage:) to:items];
        _specifiers = items;
    }
    return _specifiers;
}

- (void)liush_wifistrongest_addButton:(NSString *)title action:(SEL)action to:(NSMutableArray *)items {
    PSSpecifier *item = [PSSpecifier preferenceSpecifierNamed:title target:self
                          set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
    item.buttonAction = action;
    [items addObject:item];
}

// 白名单那行右侧的摘要：留空或数量太多时不逐个列名字，避免撑破一行。
- (id)liush_wifistrongest_whitelistSummary:(PSSpecifier *)specifier {
    NSString *raw = liush_wifistrongest_readPreferences()[@"whitelist"];
    NSMutableArray<NSString *> *list = [NSMutableArray array];
    if ([raw isKindOfClass:[NSString class]]) {
        for (NSString *part in [raw componentsSeparatedByCharactersInSet:
                [NSCharacterSet characterSetWithCharactersInString:@",，;；\n"]]) {
            NSString *trimmed = [part stringByTrimmingCharactersInSet:
                                 [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (trimmed.length > 0) [list addObject:trimmed];
        }
    }
    if (list.count == 0) return @"未设置";
    if (list.count == 1) return list.firstObject;
    return [NSString stringWithFormat:@"%lu 个", (unsigned long)list.count];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // 从白名单管理页返回后刷新右侧数量。
    if (self.whitelistSpecifier && [self respondsToSelector:@selector(reloadSpecifier:)]) {
        [self reloadSpecifier:self.whitelistSpecifier];
    }
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (key.length == 0) return nil;
    return liush_wifistrongest_readPreferences()[key] ?: [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (key.length == 0) return;
    NSError *error = nil;
    if (!liush_wifistrongest_writePreference(key, value, &error)) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"设置未保存"
            message:error.localizedDescription ?: @"请检查配置文件路径和写入权限。"
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        [self reloadSpecifiers];
    }
}

- (void)liush_wifistrongest_selfCheck:(id)sender {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)LiushWiFiStrongestSelfCheckNotification, NULL, NULL, true);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"已写入自检"
        message:@"自检结果已写进日志，点「复制日志」发我即可。"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)liush_wifistrongest_forceScanOnce:(id)sender {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)LiushWiFiStrongestForceScanNotification, NULL, NULL, true);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"已发出扫描请求"
        message:@"SpringBoard 收到后评估一次；未连接 WiFi 时插件会跳过扫描（此状态下扫描会触发安全模式），结果写入运行日志。"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)liush_wifistrongest_showLog:(id)sender {
    NSString *tail = [LiushWiFiStrongestLog liush_wifistrongest_tailWithLines:60];
    if (tail.length == 0) {
        tail = @"暂无日志。请确认插件已启用，然后点「立即扫描一次」。";
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"运行日志"
        message:tail preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)liush_wifistrongest_copyLog:(id)sender {
    NSString *tail = [LiushWiFiStrongestLog liush_wifistrongest_tailWithLines:120];
    if (tail.length == 0) {
        tail = @"暂无日志。请确认插件已启用，然后点「立即扫描一次」。";
    }
    [UIPasteboard generalPasteboard].string = tail;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"已复制到剪贴板"
        message:@"日志已复制，可直接粘贴发送给 AI 排障。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)liush_wifistrongest_copyCrashReport:(id)sender {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // 先本进程直接读；读不到（沙盒受限）就发通知让 SpringBoard 抓一份写盘，再等它写完。
        NSString *text = LiushWiFiStrongestCollectCrashReports();
        if (text.length == 0) {
            NSString *outPath = liush_wifistrongest_crashReportOutputPath();
            [[NSFileManager defaultManager] removeItemAtPath:outPath error:NULL];
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                (__bridge CFStringRef)LiushWiFiStrongestCrashReportNotification, NULL, NULL, true);
            for (int i = 0; i < 16 && text.length == 0; i++) {
                [NSThread sleepForTimeInterval:0.25];
                text = [NSString stringWithContentsOfFile:outPath
                                                 encoding:NSUTF8StringEncoding error:NULL];
            }
        }
        if (text.length == 0) {
            text = @"没抓到崩溃日志：近 7 天没有 .ips 文件，或两个进程都被沙盒拦住。\n"
                   @"兜底：Filza 打开 /var/mobile/Library/Logs/CrashReporter 手动拷 SpringBoard-*.ips。";
        }
        NSString *finalText = text;
        dispatch_async(dispatch_get_main_queue(), ^{
            [UIPasteboard generalPasteboard].string = finalText;
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"已复制崩溃日志"
                message:[NSString stringWithFormat:@"全量摘要 + SpringBoard/WiFi 优先全文已复制（%lu 字符），直接粘贴发给 AI。安全模式排障就靠它。",
                    (unsigned long)finalText.length]
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:alert animated:YES completion:nil];
        });
    });
}

- (void)liush_wifistrongest_shareCrashFile:(id)sender {
    // roothide 会隐藏 Filza 的 URL scheme，直开目录走不通；改在面板内弹清单 + 系统分享。
    NSArray<NSDictionary *> *files = LiushWiFiStrongestCrashFileList();
    if (files.count == 0) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"没有崩溃文件"
            message:@"崩溃目录里没有 .ips，或沙盒拦住了读取。" preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    UIAlertController *pick = [UIAlertController alertControllerWithTitle:@"选一份崩溃日志分享"
        message:@"优先选 SpringBoard / WiFiFWTrap 开头的；分享到微信/隔空投送都行，发 AI 读取即可。"
        preferredStyle:UIAlertControllerStyleActionSheet];
    NSUInteger shown = 0;
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSDictionary *f in files) {
        if (shown >= 10) break;
        NSString *name = f[@"name"];
        unsigned long long kb = [[fm attributesOfItemAtPath:f[@"path"] error:NULL][NSFileSize] unsignedLongLongValue] / 1024;
        NSString *title = [NSString stringWithFormat:@"%@（%llu KB）", name, kb];
        __block NSString *path = f[@"path"];
        [pick addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
            UIActivityViewController *vc = [[UIActivityViewController alloc]
                initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
            vc.popoverPresentationController.sourceView = self.view;
            [self presentViewController:vc animated:YES completion:nil];
        }]];
        shown++;
    }
    [pick addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"共 %lu 份，只列最近 10 份", (unsigned long)files.count]
        style:UIAlertActionStyleCancel handler:nil]];
    pick.popoverPresentationController.sourceView = self.view;
    [self presentViewController:pick animated:YES completion:nil];
}

- (void)liush_wifistrongest_clearLog:(id)sender {
    [LiushWiFiStrongestLog liush_wifistrongest_clear];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"日志已清空"
        message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)liush_wifistrongest_openURL:(NSURL *)url fallback:(NSURL *)fallback {
    if (!url) return;
    [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:^(BOOL success) {
        if (success) return;
        if (fallback) {
            [self liush_wifistrongest_openURL:fallback fallback:nil];
        } else {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"无法打开链接"
                message:@"请确认已安装对应应用。" preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:alert animated:YES completion:nil];
        }
    }];
}

- (void)liush_wifistrongest_openProjectPage:(id)sender {
    [self liush_wifistrongest_openURL:[NSURL URLWithString:@"https://github.com/liushQAQ/WiFiStrongest"] fallback:nil];
}


@end

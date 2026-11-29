#pragma once

#import <Foundation/Foundation.h>

// 崩溃日志采集器：进程内直接读 /var/mobile/Library/Logs/CrashReporter。
// SpringBoard 与 Preferences 两个进程都会链接本文件；沙盒读不到时由对方兜底
// （面板发通知让 SpringBoard 抓，写盘到 crashReportOutputPath 后面板再读）。

static inline NSString *liush_wifistrongest_crashReportOutputPath(void) {
    return @"/var/mobile/Library/Caches/com.liush.wifistrongest/crash_report.txt";
}

// 返回汇总文本（近 7 天最多 10 份摘要 + 最新一份全文）；目录读不到/无文件返回空串。
NSString *LiushWiFiStrongestCollectCrashReports(void);

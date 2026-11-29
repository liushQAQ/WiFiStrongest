#import "LiushWiFiStrongestCrashCollector.h"

// 从一份 .ips 文本里提取摘要行（时间/进程/类型/原因/终止/Culprit）。
// .ips 格式：第一行是 JSON 头，之后是 JSON 正文；老格式是纯文本，读不到就返回提示。
static NSString *liush_wifistrongest_crashSummary(NSString *raw) {
    if (raw.length == 0) return @"（文件读取失败）";
    NSRange firstLineRange = [raw rangeOfString:@"\n"];
    NSString *headerLine = (firstLineRange.location == NSNotFound)
        ? raw : [raw substringToIndex:firstLineRange.location];
    NSMutableString *out = [NSMutableString string];

    // 第一行 JSON 头（含 timestamp）。
    NSData *headerData = [headerLine dataUsingEncoding:NSUTF8StringEncoding];
    id header = headerData ? [NSJSONSerialization JSONObjectWithData:headerData options:0 error:NULL] : nil;
    if ([header isKindOfClass:[NSDictionary class]] && header[@"timestamp"]) {
        [out appendFormat:@"头部时间戳: %@\n", header[@"timestamp"]];
    }

    // JSON 正文。
    if (firstLineRange.location != NSNotFound && firstLineRange.location < raw.length - 1) {
        NSString *body = [raw substringFromIndex:NSMaxRange(firstLineRange)];
        id obj = [NSJSONSerialization JSONObjectWithData:[body dataUsingEncoding:NSUTF8StringEncoding]
                                                 options:0 error:NULL];
        if ([obj isKindOfClass:[NSDictionary class]]) {
            if (obj[@"captureTime"]) [out appendFormat:@"时间: %@\n", obj[@"captureTime"]];
            if (obj[@"procName"]) [out appendFormat:@"进程: %@\n", obj[@"procName"]];
            NSDictionary *exc = obj[@"exception"];
            if ([exc isKindOfClass:[NSDictionary class]]) {
                if (exc[@"type"]) [out appendFormat:@"类型: %@\n", exc[@"type"]];
                id reason = exc[@"reason"];
                if ([reason isKindOfClass:[NSArray class]]) {
                    reason = [reason componentsJoinedByString:@" | "];
                }
                if ([reason isKindOfClass:[NSString class]]) {
                    [out appendFormat:@"原因: %@\n", reason];
                }
            }
            NSDictionary *term = obj[@"termination"];
            if ([term isKindOfClass:[NSDictionary class]]) {
                [out appendFormat:@"终止: %@ code %@\n", term[@"indicator"] ?: @"", term[@"code"] ?: @""];
            }
            if (obj[@"culprit"]) [out appendFormat:@"Culprit: %@\n", obj[@"culprit"]];
        }
    }

    // 兜底：正文文本里直接找 Culprit 行（部分工具格式化后才写这个字段）。
    if ([out rangeOfString:@"Culprit"].location == NSNotFound) {
        NSRange r = [raw rangeOfString:@"Culprit:[ ]*[^\\n\\r]+"
                               options:NSRegularExpressionSearch];
        if (r.location != NSNotFound) {
            NSString *line = [raw substringWithRange:r];
            line = [line stringByReplacingOccurrencesOfString:@"Culprit:" withString:@"Culprit:"];
            [out appendFormat:@"%@\n", line];
        }
    }
    if (out.length == 0) return @"（非 JSON 格式或无异常字段，详见最新一份全文）";
    return out;
}

NSString *LiushWiFiStrongestCollectCrashReports(void) {
    @autoreleasepool {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSArray *dirs = @[@"/var/mobile/Library/Logs/CrashReporter",
                          @"/var/mobile/Library/Logs/CrashReporter/Retired"];
        NSMutableArray<NSDictionary *> *files = [NSMutableArray array];
        for (NSString *dir in dirs) {
            NSArray *names = [fm contentsOfDirectoryAtPath:dir error:NULL];
            if (!names) continue;
            for (NSString *name in names) {
                if (![name.pathExtension.lowercaseString isEqualToString:@"ips"]) continue;
                NSString *full = [dir stringByAppendingPathComponent:name];
                NSDictionary *attrs = [fm attributesOfItemAtPath:full error:NULL];
                NSDate *mtime = attrs[NSFileModificationDate] ?: [NSDate distantPast];
                [files addObject:@{@"path": full, @"name": name, @"mtime": mtime}];
            }
        }
        if (files.count == 0) return @"";
        // 按修改时间倒序，只留近 7 天最多 10 份。
        [files sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [b[@"mtime"] compare:a[@"mtime"]];
        }];
        NSDate *weekAgo = [NSDate dateWithTimeIntervalSinceNow:-7 * 24 * 3600];
        NSMutableArray<NSDictionary *> *recent = [NSMutableArray array];
        for (NSDictionary *f in files) {
            if ([f[@"mtime"] compare:weekAgo] == NSOrderedAscending) break;
            [recent addObject:f];
            if (recent.count >= 10) break;
        }
        if (recent.count == 0) return @"";

        NSMutableString *out = [NSMutableString string];
        [out appendFormat:@"找到 %lu 份 .ips（全部）/ 近 7 天 %lu 份，路径：/var/mobile/Library/Logs/CrashReporter\n\n",
            (unsigned long)files.count, (unsigned long)recent.count];
        for (NSUInteger i = 0; i < recent.count; i++) {
            NSDictionary *f = recent[i];
            NSString *raw = [NSString stringWithContentsOfFile:f[@"path"]
                                                      encoding:NSUTF8StringEncoding error:NULL];
            [out appendFormat:@"―――― [%lu] %@ ――――\n%@\n",
                (unsigned long)(i + 1), f[@"name"], liush_wifistrongest_crashSummary(raw)];
        }
        // 最新一份带全文（截 80KB，够定位又不撑爆剪贴板）。
        NSString *newest = [NSString stringWithContentsOfFile:recent.firstObject[@"path"]
                                                     encoding:NSUTF8StringEncoding error:NULL];
        if (newest.length > 80000) newest = [newest substringToIndex:80000];
        [out appendFormat:@"\n===== 最新一份全文：%@ =====\n%@",
            recent.firstObject[@"name"], newest ?: @"（读取失败）"];
        return out;
    }
}

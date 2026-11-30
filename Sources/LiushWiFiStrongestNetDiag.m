// LiushWiFiStrongestNetDiag.m —— WiFi 工具箱网络诊断核心（v5.5.0）
//
// 设计红线：只在设置面板（Preferences）进程运行，只调系统 /sbin/ping。
// 不加载 MobileWiFi、不碰 wlan entitlement、不碰 SpringBoard 关联路径。
// 即使诊断失败也只是工具没结果，绝不会把系统拖进安全模式。

#import "LiushWiFiStrongestNetDiag.h"
#import <spawn.h>
#import <sys/wait.h>
#import <sys/types.h>
#import <unistd.h>
#import <fcntl.h>
#import <errno.h>
#import <signal.h>
#import <stdlib.h>
#import <string.h>
#import <math.h>

extern char **environ;

@implementation LiushWiFiStrongestNetDiag

// 找系统 ping 的绝对路径（iOS = /sbin/ping，越狱后通常 setuid root 可直接跑）。
+ (NSString *)liush_wifistrongest_pingPath {
    static NSString *cached = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *candidates[] = { "/sbin/ping", "/usr/bin/ping", "/bin/ping", NULL };
        for (int i = 0; candidates[i]; i++) {
            if (access(candidates[i], X_OK) == 0) {
                cached = [NSString stringWithUTF8String:candidates[i]];
                break;
            }
        }
    });
    return cached;
}

+ (BOOL)liush_wifistrongest_pingAvailable {
    return [self liush_wifistrongest_pingPath].length > 0;
}

// 通用：posix_spawn 系统命令，合并 stdout+stderr 读回，带硬超时 kill 兜底。
// 返回原始输出；status 为退出码（127=找不到命令，137=超时被kill）。
+ (NSString *)liush_wifistrongest_runArgs:(NSArray<NSString *> *)args
                               hardTimeout:(NSTimeInterval)hardTimeout
                                    status:(int *)outStatus {
    NSString *bin = [self liush_wifistrongest_pingPath];
    if (bin.length == 0) {
        if (outStatus) *outStatus = 127;
        return nil;
    }

    int pipefd[2];
    if (pipe(pipefd) != 0) {
        if (outStatus) *outStatus = 126;
        return nil;
    }

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, pipefd[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&actions, pipefd[1], STDERR_FILENO);
    posix_spawn_file_actions_addclose(&actions, pipefd[0]);

    NSMutableArray<NSString *> *argList = [NSMutableArray arrayWithObject:bin];
    [argList addObjectsFromArray:args];
    char **argv = (char **)calloc(argList.count + 1, sizeof(char *));
    for (NSUInteger i = 0; i < argList.count; i++) {
        argv[i] = strdup(argList[i].UTF8String);
    }
    argv[argList.count] = NULL;

    pid_t pid = -1;
    int spawnErr = posix_spawn(&pid, bin.UTF8String, &actions, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    for (NSUInteger i = 0; i < argList.count; i++) free(argv[i]);
    free(argv);
    close(pipefd[1]);
    if (spawnErr != 0) {
        close(pipefd[0]);
        if (outStatus) *outStatus = 126;
        return nil;
    }

    // 读端设非阻塞，边轮询边读，避免 ping 输出填满 pipe 卡死。
    int flags = fcntl(pipefd[0], F_GETFL, 0);
    fcntl(pipefd[0], F_SETFL, flags | O_NONBLOCK);

    NSMutableData *buffer = [NSMutableData data];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:hardTimeout];
    int status = -1;
    BOOL finished = NO;
    while ([deadline timeIntervalSinceNow] > 0) {
        char chunk[4096];
        ssize_t n;
        while ((n = read(pipefd[0], chunk, sizeof(chunk))) > 0) {
            [buffer appendBytes:chunk length:n];
        }
        pid_t r = waitpid(pid, &status, WNOHANG);
        if (r == pid) {
            finished = YES;
            while ((n = read(pipefd[0], chunk, sizeof(chunk))) > 0) {
                [buffer appendBytes:chunk length:n];
            }
            break;
        }
        if (r < 0 && errno == ECHILD) { finished = YES; break; }
        [NSThread sleepForTimeInterval:0.05];
    }
    if (!finished) {
        kill(pid, SIGKILL);
        waitpid(pid, &status, 0);
        status = 137;
    }
    close(pipefd[0]);

    if (outStatus) *outStatus = WIFEXITED(status) ? WEXITSTATUS(status) : status;
    return [[NSString alloc] initWithData:buffer encoding:NSUTF8StringEncoding]
        ?: [[NSString alloc] initWithData:buffer encoding:NSASCIIStringEncoding] ?: @"";
}

// 从 ping 原始输出里解析统计。iOS/macOS ping 通用格式：
//   "5 packets transmitted, 5 packets received, 0.0% packet loss"
//   "round-trip min/avg/max/stddev = 12.3/13.4/15.6/1.2 ms"
// 逐包 "time=12.3 ms" 用于兜底 jitter。
+ (NSDictionary *)liush_wifistrongest_parsePing:(NSString *)raw host:(NSString *)host {
    NSInteger sent = 0, received = 0;
    double loss = 0, minRTT = 0, avgRTT = 0, maxRTT = 0, jitter = 0;

    NSRegularExpression *statRe = [NSRegularExpression regularExpressionWithPattern:
        @"(\\d+)\\s+packets transmitted,\\s*(\\d+)\\s*(?:packets\\s*)?received[^\\n]*"
        options:NSRegularExpressionCaseInsensitive error:NULL];
    NSTextCheckingResult *statMatch = [statRe firstMatchInString:raw options:0 range:NSMakeRange(0, raw.length)];
    if (statMatch.numberOfRanges >= 3) {
        sent = [[raw substringWithRange:[statMatch rangeAtIndex:1]] integerValue];
        received = [[raw substringWithRange:[statMatch rangeAtIndex:2]] integerValue];
    }
    NSRegularExpression *lossRe = [NSRegularExpression regularExpressionWithPattern:
        @"([0-9.]+)%\\s*packet loss" options:NSRegularExpressionCaseInsensitive error:NULL];
    NSTextCheckingResult *lossMatch = [lossRe firstMatchInString:raw options:0 range:NSMakeRange(0, raw.length)];
    if (lossMatch.numberOfRanges >= 2) {
        loss = [[raw substringWithRange:[lossMatch rangeAtIndex:1]] doubleValue];
    } else if (sent > 0) {
        loss = (double)(sent - received) / (double)sent * 100.0;
    }

    NSRegularExpression *rttRe = [NSRegularExpression regularExpressionWithPattern:
        @"(?:round-trip|min/avg/max)\\s*=?\\s*([0-9.]+)/([0-9.]+)/([0-9.]+)(?:/([0-9.]+))?\\s*ms"
        options:NSRegularExpressionCaseInsensitive error:NULL];
    NSTextCheckingResult *rttMatch = [rttRe firstMatchInString:raw options:0 range:NSMakeRange(0, raw.length)];
    if (rttMatch.numberOfRanges >= 4) {
        minRTT = [[raw substringWithRange:[rttMatch rangeAtIndex:1]] doubleValue];
        avgRTT = [[raw substringWithRange:[rttMatch rangeAtIndex:2]] doubleValue];
        maxRTT = [[raw substringWithRange:[rttMatch rangeAtIndex:3]] doubleValue];
        if (rttMatch.numberOfRanges >= 5 && [rttMatch rangeAtIndex:4].location != NSNotFound) {
            jitter = [[raw substringWithRange:[rttMatch rangeAtIndex:4]] doubleValue];
        }
    } else {
        // 兜底：从每个 time=X ms 累加求平均与抖动。
        NSRegularExpression *timeRe = [NSRegularExpression regularExpressionWithPattern:
            @"time[= ]+([0-9.]+)\\s*ms" options:NSRegularExpressionCaseInsensitive error:NULL];
        NSArray *matches = [timeRe matchesInString:raw options:0 range:NSMakeRange(0, raw.length)];
        NSMutableArray *rtts = [NSMutableArray array];
        for (NSTextCheckingResult *m in matches) {
            if (m.numberOfRanges >= 2) [rtts addObject:@([[raw substringWithRange:[m rangeAtIndex:1]] doubleValue])];
        }
        if (rtts.count) {
            minRTT = maxRTT = [rtts[0] doubleValue];
            double sum = 0;
            for (NSNumber *n in rtts) {
                double v = n.doubleValue;
                sum += v; minRTT = MIN(minRTT, v); maxRTT = MAX(maxRTT, v);
            }
            avgRTT = sum / rtts.count;
            for (NSNumber *n in rtts) jitter += fabs(n.doubleValue - avgRTT);
            jitter /= rtts.count;
        }
    }

    return @{
        @"host": host ?: @"",
        @"sent": @(sent),
        @"received": @(received),
        @"loss": @(loss),
        @"min": @(minRTT),
        @"avg": @(avgRTT),
        @"max": @(maxRTT),
        @"jitter": @(jitter),
        @"ok": @(received > 0),
        @"raw": raw ?: @"",
    };
}

+ (NSDictionary *)liush_wifistrongest_pingHost:(NSString *)host
                                         count:(NSInteger)count
                                       timeout:(NSTimeInterval)timeout {
    if (host.length == 0) host = @"8.8.8.8";
    if (count <= 0) count = 4;
    if (timeout <= 0) timeout = 2;
    NSInteger timeoutMs = (NSInteger)(timeout * 1000);
    double interval = 0.4;
    // iOS ping: -c 包数, -i 间隔, -W 单包超时(ms), -n 不做DNS反查(更快)
    NSArray *args = @[
        @"-c", [NSString stringWithFormat:@"%ld", (long)count],
        @"-i", [NSString stringWithFormat:@"%.2f", interval],
        @"-W", [NSString stringWithFormat:@"%ld", (long)timeoutMs],
        @"-n", host,
    ];
    NSTimeInterval hard = count * interval + timeout + 3.0;
    int status = 0;
    NSString *raw = [self liush_wifistrongest_runArgs:args hardTimeout:hard status:&status];
    NSMutableDictionary *result = [[self liush_wifistrongest_parsePing:raw host:host] mutableCopy];
    result[@"exitStatus"] = @(status);
    if (status == 127) result[@"raw"] = @"系统 ping 不可用（找不到 /sbin/ping）";
    return result;
}

+ (NSDictionary *)liush_wifistrongest_traceHost:(NSString *)host
                                        maxHops:(NSInteger)maxHops
                                        timeout:(NSTimeInterval)timeout {
    if (host.length == 0) host = @"8.8.8.8";
    if (maxHops <= 0) maxHops = 20;
    if (maxHops > 30) maxHops = 30;
    if (timeout <= 0) timeout = 1;
    NSInteger timeoutMs = (NSInteger)(timeout * 1000);

    NSMutableArray *hops = [NSMutableArray array];
    BOOL reached = NO;

    for (NSInteger ttl = 1; ttl <= maxHops; ttl++) {
        NSArray *args = @[
            @"-c", @"1",
            @"-t", [NSString stringWithFormat:@"%ld", (long)ttl],
            @"-W", [NSString stringWithFormat:@"%ld", (long)timeoutMs],
            @"-n", host,
        ];
        NSString *raw = [self liush_wifistrongest_runArgs:args hardTimeout:(timeout + 3.0) status:NULL] ?: @"";

        // 判断到达目标：出现 "bytes from ... time=X ms"（中间跳是 TTL exceeded，无 time=）。
        NSRange timeRange = [raw rangeOfString:@"time=" options:NSCaseInsensitiveSearch];
        NSRange exceededRange = [raw rangeOfString:@"time exceeded" options:NSCaseInsensitiveSearch];
        if (exceededRange.location == NSNotFound) {
            exceededRange = [raw rangeOfString:@"Time to live exceeded" options:NSCaseInsensitiveSearch];
        }

        NSString *ip = @"";
        double rtt = 0;
        NSRegularExpression *ipRe = [NSRegularExpression regularExpressionWithPattern:
            @"(?:bytes from|From|from)\\s+([0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+)"
            options:NSRegularExpressionCaseInsensitive error:NULL];
        NSTextCheckingResult *ipMatch = [ipRe firstMatchInString:raw options:0 range:NSMakeRange(0, raw.length)];
        if (ipMatch.numberOfRanges >= 2) ip = [raw substringWithRange:[ipMatch rangeAtIndex:1]];
        NSRegularExpression *rttRe = [NSRegularExpression regularExpressionWithPattern:
            @"time[= ]+([0-9.]+)\\s*ms" options:NSRegularExpressionCaseInsensitive error:NULL];
        NSTextCheckingResult *rttMatch = [rttRe firstMatchInString:raw options:0 range:NSMakeRange(0, raw.length)];
        if (rttMatch.numberOfRanges >= 2) rtt = [[raw substringWithRange:[rttMatch rangeAtIndex:1]] doubleValue];

        if (ip.length == 0) ip = @"*";
        [hops addObject:@{ @"ttl": @(ttl), @"ip": ip, @"rtt": @(rtt) }];

        if (timeRange.location != NSNotFound && exceededRange.location == NSNotFound) {
            reached = YES;
            break;
        }
        if ([raw rangeOfString:@"100.0% packet loss"].location != NSNotFound &&
            ip.length == 0) {
            // 连续无响应也继续到 maxHops，保持逐跳完整。
        }
    }

    return @{
        @"host": host,
        @"hops": hops,
        @"reached": @(reached),
        @"raw": [NSString stringWithFormat:@"%lu 跳，%@", (unsigned long)hops.count, reached ? @"已到达" : @"未到达"],
    };
}

+ (NSDictionary *)liush_wifistrongest_roamTestHost:(NSString *)host
                                          duration:(NSTimeInterval)duration
                                          interval:(NSTimeInterval)interval
                                           rssiBlock:(NSInteger (^)(void))rssiBlock
                                           progress:(void (^)(NSInteger, NSInteger))progress
                                            cancel:(BOOL (^)(void))cancel {
    if (host.length == 0) host = @"8.8.8.8";
    if (duration <= 0) duration = 20;
    if (interval <= 0) interval = 1;
    if (duration > 300) duration = 300;

    NSInteger total = (NSInteger)ceil(duration / interval);
    NSMutableArray *samples = [NSMutableArray array];
    NSDate *start = [NSDate date];

    for (NSInteger i = 0; i < total; i++) {
        if (cancel && cancel()) break;
        NSTimeInterval t = [[NSDate date] timeIntervalSinceDate:start];
        NSDictionary *one = [self liush_wifistrongest_pingHost:host count:1 timeout:interval];
        NSInteger rssi = rssiBlock ? rssiBlock() : 0;
        [samples addObject:@{
            @"t": @(t),
            @"rtt": one[@"avg"] ?: @(0),
            @"ok": one[@"ok"] ?: @NO,
            @"rssi": @(rssi),
        }];
        if (progress) progress(i + 1, total);
        if (i < total - 1) [NSThread sleepForTimeInterval:interval];
    }

    // 汇总
    NSInteger sent = samples.count, received = 0;
    double sumRTT = 0, maxRTT = 0, jitterSum = 0, prevRTT = -1, jitterCount = 0;
    NSInteger rssiMin = 0, rssiMax = -200, rssiSum = 0, rssiCount = 0;
    for (NSDictionary *s in samples) {
        BOOL ok = [s[@"ok"] boolValue];
        double rtt = [s[@"rtt"] doubleValue];
        if (ok) {
            received++;
            sumRTT += rtt;
            maxRTT = MAX(maxRTT, rtt);
            if (prevRTT >= 0) { jitterSum += fabs(rtt - prevRTT); jitterCount++; }
            prevRTT = rtt;
        }
        NSInteger rssi = [s[@"rssi"] integerValue];
        if (rssi != 0 && rssi != -200) {
            rssiMin = (rssiCount == 0) ? rssi : MIN(rssiMin, rssi);
            rssiMax = MAX(rssiMax, rssi);
            rssiSum += rssi; rssiCount++;
        }
    }
    double avgRTT = received > 0 ? sumRTT / received : 0;
    double jitter = jitterCount > 0 ? jitterSum / jitterCount : 0;
    double loss = sent > 0 ? (double)(sent - received) / (double)sent * 100.0 : 0;

    return @{
        @"host": host,
        @"samples": samples,
        @"sent": @(sent),
        @"received": @(received),
        @"loss": @(loss),
        @"avg": @(avgRTT),
        @"max": @(maxRTT),
        @"jitter": @(jitter),
        @"rssiMin": @(rssiCount ? rssiMin : 0),
        @"rssiMax": @(rssiCount ? rssiMax : 0),
        @"rssiAvg": @(rssiCount ? (rssiSum / rssiCount) : 0),
        @"duration": @([[NSDate date] timeIntervalSinceDate:start]),
    };
}

@end

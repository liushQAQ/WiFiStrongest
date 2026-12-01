// LiushWiFiStrongestNetDiag.m —— WiFi 工具箱网络诊断核心（v5.5.0）
//
// 设计红线：只在设置面板（Preferences）进程运行，只调系统 /sbin/ping。
// 不加载 MobileWiFi、不碰 wlan entitlement、不碰 SpringBoard 关联路径。
// 即使诊断失败也只是工具没结果，绝不会把系统拖进安全模式。

#import "LiushWiFiStrongestNetDiag.h"
#import "LiushWiFiStrongestPaths.h"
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
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <ifaddrs.h>
#import <netdb.h>
#import <poll.h>
#import <stdio.h>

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

// 找任意系统可执行文件的绝对路径（多候选）。
+ (NSString *)liush_wifistrongest_binaryAt:(const char *const *)candidates {
    for (int i = 0; candidates[i]; i++) {
        if (access(candidates[i], X_OK) == 0) {
            return [NSString stringWithUTF8String:candidates[i]];
        }
    }
    return nil;
}

// 通用：posix_spawn 指定二进制，合并 stdout+stderr 读回，带硬超时 kill 兜底。
+ (NSString *)liush_wifistrongest_runBinary:(NSString *)bin
                                       args:(NSArray<NSString *> *)args
                                hardTimeout:(NSTimeInterval)hardTimeout
                                     status:(int *)outStatus {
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

// ping 专用包装：固定用 pingPath。
+ (NSString *)liush_wifistrongest_runArgs:(NSArray<NSString *> *)args
                               hardTimeout:(NSTimeInterval)hardTimeout
                                    status:(int *)outStatus {
    return [self liush_wifistrongest_runBinary:[self liush_wifistrongest_pingPath]
                                          args:args hardTimeout:hardTimeout status:outStatus];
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

#pragma mark - v5.6.0 完整网络调试工具集

// 读 /etc/resolv.conf 里的 nameserver 列表。
+ (NSArray<NSString *> *)liush_wifistrongest_dnsServers {
    NSMutableArray *dns = [NSMutableArray array];
    NSString *resolv = [NSString stringWithContentsOfFile:@"/etc/resolv.conf"
                                                encoding:NSUTF8StringEncoding error:NULL];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:
        @"^\\s*nameserver\\s+([0-9a-fA-F:.]+)" options:NSRegularExpressionCaseInsensitive error:NULL];
    for (NSString *line in [resolv componentsSeparatedByString:@"\n"]) {
        NSTextCheckingResult *m = [re firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
        if (m.numberOfRanges >= 2) {
            NSString *ip = [line substringWithRange:[m rangeAtIndex:1]];
            if (ip.length) [dns addObject:ip];
        }
    }
    return dns;
}

// 读默认网关：优先 /proc/net/route，其次 route -n 命令，最后推网段 .1。
+ (NSString *)liush_wifistrongest_gatewayWithIP:(NSString *)ip mask:(NSString *)mask {
    // 1) /proc/net/route（Linux 内核风格，越狱 iOS 有时可见）
    NSString *routeTable = [NSString stringWithContentsOfFile:@"/proc/net/route"
                                                    encoding:NSASCIIStringEncoding error:NULL];
    if (routeTable.length) {
        for (NSString *line in [routeTable componentsSeparatedByString:@"\n"]) {
            NSArray *cols = [line componentsSeparatedByString:@"\t"];
            if (cols.count >= 3 && [cols[1] isEqualToString:@"00000000"]) {
                // 网关是十六进制小端，如 0100A8C0 = 192.168.0.1
                const char *hex = [cols[2] UTF8String];
                if (hex && strlen(hex) == 8) {
                    unsigned int be = 0;
                    sscanf(hex, "%x", &be);
                    struct in_addr addr; addr.s_addr = be;  // 已是网络字节序值
                    char buf[INET_ADDRSTRLEN];
                    if (inet_ntop(AF_INET, &addr, buf, sizeof(buf))) return @(buf);
                }
            }
        }
    }
    // 2) route -n get default / route -n
    NSString *routeBin = [self liush_wifistrongest_binaryAt:(const char *const[]){"/sbin/route", "/usr/sbin/route", NULL}];
    if (routeBin.length) {
        NSString *out = [self liush_wifistrongest_runBinary:routeBin args:@[@"-n", @"get", @"default"]
                                                hardTimeout:3.0 status:NULL] ?: @"";
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:
            @"gateway:\\s*([0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+)" options:0 error:NULL];
        NSTextCheckingResult *m = [re firstMatchInString:out options:0 range:NSMakeRange(0, out.length)];
        if (m.numberOfRanges >= 2) return [out substringWithRange:[m rangeAtIndex:1]];
    }
    // 3) 兜底：IP & mask 推出网络地址 +1
    if (ip.length && mask.length) {
        struct in_addr ipa, ma;
        inet_pton(AF_INET, ip.UTF8String, &ipa);
        inet_pton(AF_INET, mask.UTF8String, &ma);
        uint32_t net = ipa.s_addr & ma.s_addr;
        struct in_addr gw; gw.s_addr = htonl(ntohl(net) + 1);
        char buf[INET_ADDRSTRLEN];
        if (inet_ntop(AF_INET, &gw, buf, sizeof(buf))) return @(buf);
    }
    return @"";
}

+ (NSDictionary *)liush_wifistrongest_localInfo {
    NSString *ip = @"", *mask = @"";
    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) == 0) {
        for (struct ifaddrs *ifa = ifap; ifa; ifa = ifa->ifa_next) {
            if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_INET) continue;
            NSString *name = @(ifa->ifa_name);
            // 只要 enX / pdp_ip（蜂窝），跳过 lo0
            if (![name hasPrefix:@"en"] && ![name hasPrefix:@"pdp_ip"]) continue;
            char buf[INET_ADDRSTRLEN];
            struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_addr;
            inet_ntop(AF_INET, &sin->sin_addr, buf, sizeof(buf));
            NSString *candidate = @(buf);
            if ([candidate isEqualToString:@"127.0.0.1"]) continue;
            ip = candidate;
            if (ifa->ifa_netmask) {
                struct sockaddr_in *nm = (struct sockaddr_in *)ifa->ifa_netmask;
                inet_ntop(AF_INET, &nm->sin_addr, buf, sizeof(buf));
                mask = @(buf);
            }
            if ([name isEqualToString:@"en0"]) break;  // WiFi 优先
        }
        freeifaddrs(ifap);
    }
    NSString *gateway = [self liush_wifistrongest_gatewayWithIP:ip mask:mask];
    NSArray *dns = [self liush_wifistrongest_dnsServers];

    // 从 snapshot 补 WiFi 侧字段（纯读文件）
    NSString *ssid = @"", *bssid = @"", *band = @"", *rssi = @"", *channel = @"";
    NSData *d = [NSData dataWithContentsOfFile:liush_wifistrongest_snapshotPath()];
    NSDictionary *snap = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
    NSDictionary *cur = snap[@"current"];
    if ([cur isKindOfClass:[NSDictionary class]]) {
        ssid = cur[@"ssid"] ?: @"";
        bssid = cur[@"bssid"] ?: @"";
        band = cur[@"band"] ?: @"";
        rssi = [cur[@"rssi"] stringValue] ?: @"";
        channel = [cur[@"channel"] stringValue] ?: @"";
    }

    NSMutableString *raw = [NSMutableString string];
    [raw appendFormat:@"本机 IP   : %@\n", ip.length ? ip : @"未取到"];
    [raw appendFormat:@"子网掩码  : %@\n", mask.length ? mask : @"未取到"];
    [raw appendFormat:@"默认网关  : %@\n", gateway.length ? gateway : @"未取到"];
    [raw appendFormat:@"DNS       : %@\n", dns.count ? [dns componentsJoinedByString:@", "] : @"未取到"];
    [raw appendFormat:@"WiFi SSID : %@\n", ssid.length ? ssid : @"未连接/未知"];
    [raw appendFormat:@"BSSID     : %@\n", bssid.length ? bssid : @"未知"];
    [raw appendFormat:@"频段/信道 : %@ / %@\n", band.length ? band : @"未知", channel.length ? channel : @"-"];
    [raw appendFormat:@"信号      : %@ dBm\n", rssi.length ? rssi : @"未知"];
    return @{
        @"ip": ip, @"gateway": gateway, @"netmask": mask, @"dns": dns,
        @"bssid": bssid, @"ssid": ssid, @"channel": channel, @"band": band, @"rssi": rssi,
        @"raw": raw,
    };
}

// 从 IP+掩码推 /24 网段前缀（本工具只扫 /24，覆盖绝大多数家用/办公 WiFi）。
+ (NSString *)liush_wifistrongest_subnet24FromIP:(NSString *)ip mask:(NSString *)mask {
    if (ip.length == 0) return @"";
    NSArray *parts = [ip componentsSeparatedByString:@"."];
    if (parts.count != 4) return @"";
    return [NSString stringWithFormat:@"%@.%@.%@", parts[0], parts[1], parts[2]];
}

// 扫单个 IP 是否存活 + 拿 MAC（ping + arp 缓存）。
+ (NSDictionary *)liush_wifistrongest_probeLanIP:(NSString *)ip {
    // v5.6.3 血泪修复：本方法在并发扫描线程（liush.wifistrongest.lanscan）里被 254 个 block
    // 同时调用。只要内部任何一步抛 NSException（正则、substring、posix_spawn），异常会在
    // GCD 工作线程上逃逸 → __objc_terminate → Preferences 直接崩（实测 KERN_INVALID_ADDRESS 0xc1）。
    // 整函数包 @try，出错就返回一个「离线」安全字典，绝不让异常外泄。
    @try {
        BOOL alive = NO;
        NSDictionary *ping = [self liush_wifistrongest_pingHost:ip count:1 timeout:0.6];
        alive = [ping[@"ok"] boolValue];
        NSString *mac = @"";
        NSString *arpBin = [self liush_wifistrongest_binaryAt:(const char *const[]){"/usr/sbin/arp", "/sbin/arp", NULL}];
        if (arpBin.length) {
            NSString *out = [self liush_wifistrongest_runBinary:arpBin args:@[ip] hardTimeout:2.0 status:NULL] ?: @"";
            NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:
                @"([0-9a-fA-F]{2}(?::[0-9a-fA-F]{2}){5})" options:0 error:NULL];
            NSTextCheckingResult *m = [re firstMatchInString:out options:0 range:NSMakeRange(0, out.length)];
            if (m.numberOfRanges >= 2) mac = [out substringWithRange:[m rangeAtIndex:1]];
        }
        // 厂商 OUI 只列常见前几位，够用即可
        NSString *vendor = @"";
        if (mac.length >= 8) {
            NSString *oui = [[mac substringToIndex:8] uppercaseString];
            NSDictionary *known = @{
                @"00:1A:2B":@"TP-LINK", @"14:CF:92":@"TP-LINK", @"50:3A:A0":@"HUAWEI",
                @"00:1D:7E":@"Cisco", @"00:26:BB":@"Apple", @"3C:22:FB":@"Apple",
                @"B8:27:EB":@"RaspberryPi", @"DC:9F:DB":@"Ubiquiti", @"00:0C:29":@"VMware",
            };
            vendor = known[oui] ?: @"";
        }
        return @{ @"ip": ip ?: @"-", @"mac": mac.length ? mac : @"-", @"vendor": vendor, @"alive": @(alive) };
    } @catch (__unused NSException *e) {
        return @{ @"ip": ip ?: @"-", @"mac": @"-", @"vendor": @"", @"alive": @NO };
    }
}

// 并发扫网段 1..254，限制并发数，避免开太多 ping 进程。
+ (NSArray<NSDictionary *> *)liush_wifistrongest_sweepSubnet:(NSString *)prefix
                                                    progress:(void (^)(NSInteger done, NSInteger total))progress
                                                      cancel:(BOOL (^)(void))cancel {
    NSMutableArray<NSDictionary *> *results = [NSMutableArray arrayWithCapacity:254];
    if (prefix.length == 0) return results;
    NSInteger total = 254;
    dispatch_queue_t worker = dispatch_queue_create("liush.wifistrongest.lanscan", DISPATCH_QUEUE_CONCURRENT);
    dispatch_group_t group = dispatch_group_create();
    dispatch_semaphore_t conc = dispatch_semaphore_create(12);  // 最多 12 并发 ping
    __block NSInteger done = 0;
    for (NSInteger i = 1; i <= total; i++) {
        if (cancel && cancel()) break;
        dispatch_semaphore_wait(conc, DISPATCH_TIME_FOREVER);
        dispatch_group_async(group, worker, ^{
            // v5.6.3 崩溃修复（实测 .ips：线程 liush.wifistrongest.lanscan，
            // EXC_BAD_ACCESS 0xc1）：GCD 工作线程上任何未捕获 NSException 都会
            // 直接 __objc_terminate 打死 Preferences。旧版此处无 @try，一崩即闪退。
            // 现在：整个 block 包 @try/@catch，且 signal 放 @finally 保证一定释放，
            // 否则一旦异常逃逸信号量永不回收，group 永远等不到 → 工具卡死。
            @try {
                NSString *ip = [NSString stringWithFormat:@"%@.%ld", prefix, (long)i];
                NSDictionary *r = [self liush_wifistrongest_probeLanIP:ip];
                if (r) {
                    @synchronized(results) { [results addObject:r]; }
                }
            } @catch (__unused NSException *e) {
                // 单点探测失败就跳过，绝不上抛
            } @finally {
                @synchronized(results) {
                    done++;
                    if (progress) {
                        @try { progress(done, total); } @catch (__unused NSException *e) {}
                    }
                }
                dispatch_semaphore_signal(conc);
            }
        });
    }
    // 加超时兜底：即使某 block 异常导致计数异常，也不会无限等待（最多 90 秒）。
    dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(90 * NSEC_PER_SEC)));
    [results sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSArray *pa = [a[@"ip"] componentsSeparatedByString:@"."];
        NSArray *pb = [b[@"ip"] componentsSeparatedByString:@"."];
        return [pa.lastObject compare:pb.lastObject options:NSNumericSearch];
    }];
    return results;
}

+ (NSDictionary *)liush_wifistrongest_scanLANWithProgress:(void (^)(NSInteger, NSInteger))progress
                                                   cancel:(BOOL (^)(void))cancel {
    NSDictionary *local = [self liush_wifistrongest_localInfo];
    NSString *prefix = [self liush_wifistrongest_subnet24FromIP:local[@"ip"] mask:local[@"netmask"]];
    NSArray *all = [self liush_wifistrongest_sweepSubnet:prefix progress:progress cancel:cancel];
    NSMutableArray *alive = [NSMutableArray array];
    for (NSDictionary *r in all) if ([r[@"alive"] boolValue]) [alive addObject:r];
    NSMutableString *raw = [NSMutableString string];
    [raw appendFormat:@"网段 %@.0/24 扫描完成\n", prefix];
    [raw appendFormat:@"在线设备 %lu 台 / 探测 %lu 个地址\n\n", (unsigned long)alive.count, (unsigned long)all.count];
    [raw appendString:@"IP                MAC               厂商/设备\n"];
    [raw appendString:@"------------------------------------------------\n"];
    for (NSDictionary *r in alive) {
        [raw appendFormat:@"%-17@ %-18@ %@\n", r[@"ip"], r[@"mac"], r[@"vendor"]];
    }
    return @{ @"subnet": prefix, @"devices": alive, @"all": all, @"raw": raw };
}

+ (NSDictionary *)liush_wifistrongest_ipIdleWithProgress:(void (^)(NSInteger, NSInteger))progress
                                                  cancel:(BOOL (^)(void))cancel {
    NSDictionary *local = [self liush_wifistrongest_localInfo];
    NSString *prefix = [self liush_wifistrongest_subnet24FromIP:local[@"ip"] mask:local[@"netmask"]];
    NSArray *all = [self liush_wifistrongest_sweepSubnet:prefix progress:progress cancel:cancel];
    NSMutableArray *used = [NSMutableArray array], *free = [NSMutableArray array];
    for (NSDictionary *r in all) {
        NSString *last = [r[@"ip"] componentsSeparatedByString:@"."].lastObject;
        if ([r[@"alive"] boolValue]) [used addObject:last]; else [free addObject:last];
    }
    NSMutableString *raw = [NSMutableString string];
    [raw appendFormat:@"网段 %@.0/24 IP 占用检测\n", prefix];
    [raw appendFormat:@"已占用 %lu 个 / 空闲 %lu 个\n\n", (unsigned long)used.count, (unsigned long)free.count];
    [raw appendFormat:@"已占用(.x)：%@\n\n", [used componentsJoinedByString:@", "]];
    [raw appendFormat:@"空闲可用(.x)：%@\n", [free componentsJoinedByString:@", "]];
    return @{ @"subnet": prefix, @"used": used, @"free": free, @"raw": raw };
}

+ (NSDictionary *)liush_wifistrongest_probeHost:(NSString *)host ports:(NSArray<NSNumber *> *)ports {
    if (host.length == 0) host = @"192.168.1.1";
    if (ports.count == 0) ports = @[@20, @21, @22, @23, @53, @80, @443, @8080];
    NSDictionary *names = @{ @20:@"FTP-DATA", @21:@"FTP", @22:@"SSH", @23:@"Telnet", @53:@"DNS",
                             @80:@"HTTP", @110:@"POP3", @143:@"IMAP", @443:@"HTTPS",
                             @3306:@"MySQL", @3389:@"RDP", @8080:@"HTTP-Alt" };
    const char *hostCS = host.UTF8String;
    struct hostent *he = gethostbyname(hostCS);  // 先尝试解析，失败也试纯 IP
    struct in_addr addr;
    if (he && he->h_addr_list[0]) {
        memcpy(&addr, he->h_addr_list[0], sizeof(addr));
    } else if (inet_pton(AF_INET, hostCS, &addr) != 1) {
        return @{ @"host": host, @"results": @[], @"raw": [NSString stringWithFormat:@"无法解析主机 %@", host] };
    }

    NSMutableArray *results = [NSMutableArray array];
    NSMutableString *raw = [NSMutableString string];
    [raw appendFormat:@"端口探测 %@\n\n", host];
    for (NSNumber *pn in ports) {
        int port = pn.intValue;
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        BOOL open = NO;
        if (fd >= 0) {
            struct sockaddr_in sa; memset(&sa, 0, sizeof(sa));
            sa.sin_family = AF_INET; sa.sin_port = htons(port); sa.sin_addr = addr;
            int flags = fcntl(fd, F_GETFL, 0);
            fcntl(fd, F_SETFL, flags | O_NONBLOCK);
            int rc = connect(fd, (struct sockaddr *)&sa, sizeof(sa));
            if (rc == 0) {
                open = YES;
            } else if (errno == EINPROGRESS) {
                struct pollfd pfd = { .fd = fd, .events = POLLOUT };
                int pr = poll(&pfd, 1, 1500);  // 1.5s 超时
                if (pr > 0) {
                    int soerr = 0; socklen_t len = sizeof(soerr);
                    getsockopt(fd, SOL_SOCKET, SO_ERROR, &soerr, &len);
                    open = (soerr == 0);
                }
            }
            close(fd);
        }
        NSString *name = names[@(port)] ?: @"-";
        [results addObject:@{ @"port": @(port), @"open": @(open), @"name": name }];
        [raw appendFormat:@"  %-5d %-10@ %@\n", port, name, open ? @"开放 OPEN" : @"关闭/过滤"];
    }
    return @{ @"host": host, @"results": results, @"raw": raw };
}

+ (NSDictionary *)liush_wifistrongest_resolveHost:(NSString *)host {
    if (host.length == 0) host = @"apple.com";
    NSMutableArray *addresses = [NSMutableArray array];
    struct addrinfo hints, *res = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC; hints.ai_socktype = SOCK_STREAM;
    int rc = getaddrinfo(host.UTF8String, NULL, &hints, &res);
    if (rc == 0 && res) {
        for (struct addrinfo *ai = res; ai; ai = ai->ai_next) {
            char buf[INET6_ADDRSTRLEN];
            void *ptr = NULL;
            if (ai->ai_family == AF_INET) ptr = &((struct sockaddr_in *)ai->ai_addr)->sin_addr;
            else if (ai->ai_family == AF_INET6) ptr = &((struct sockaddr_in6 *)ai->ai_addr)->sin6_addr;
            if (ptr && inet_ntop(ai->ai_family, ptr, buf, sizeof(buf))) {
                NSString *s = @(buf);
                if (![addresses containsObject:s]) [addresses addObject:s];
            }
        }
        freeaddrinfo(res);
    }
    NSString *raw = addresses.count
        ? [NSString stringWithFormat:@"解析 %@\n%@\n", host, [addresses componentsJoinedByString:@"\n"]]
        : [NSString stringWithFormat:@"解析 %@ 失败：%s\n", host, gai_strerror(rc)];
    return @{ @"host": host, @"addresses": addresses, @"ok": @(addresses.count > 0), @"raw": raw };
}

@end

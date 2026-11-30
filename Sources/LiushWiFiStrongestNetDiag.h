#pragma once

#import <Foundation/Foundation.h>

// WiFi 工具箱的网络诊断核心（v5.5.0）。
// 全部在设置面板（Preferences）进程执行：只调系统 /sbin/ping，不碰 MobileWiFi、
// 不碰 wlan entitlement、不碰 SpringBoard 关联路径——绝无安全模式风险。
//
// 每个方法都是同步的，内部自带超时；调用方必须放后台队列，勿阻塞主线程。
@interface LiushWiFiStrongestNetDiag : NSObject

// 系统 ping 是否可用（/sbin/ping 存在且可执行）。
+ (BOOL)liush_wifistrongest_pingAvailable;

// 单次 ping：count 个包、每包超时 timeout 秒。
// 返回 @{@"host",@"sent",@"received",@"loss"(0-100),@"min"(ms),@"avg"(ms),
//        @"max"(ms),@"jitter"(ms),@"ok"(BOOL),@"raw"(原始输出)}。
+ (NSDictionary *)liush_wifistrongest_pingHost:(NSString *)host
                                         count:(NSInteger)count
                                       timeout:(NSTimeInterval)timeout;

// traceroute：用 ping 的 TTL 递增模拟（iOS 无 /usr/bin/traceroute，
// 且 raw socket 需 root+entitlement，故走 ping -t 最稳）。
// 返回 @{@"host",@"hops":[@{@"ttl",@"ip",@"rtt"(ms),@"name"}],@"reached"(BOOL),@"raw"}。
+ (NSDictionary *)liush_wifistrongest_traceHost:(NSString *)host
                                        maxHops:(NSInteger)maxHops
                                        timeout:(NSTimeInterval)timeout;

// 漫游/链路质量测试：duration 秒内每 interval 秒 ping 一包，同时采样 RSSI
// （RSSI 由调用方传入采样块，从 snapshot 读当前信号）。
// 返回 @{@"host",@"samples":[@{@"t",@"rtt",@"ok",@"rssi"}],@"sent",@"received",
//        @"loss",@"avg"(ms),@"max"(ms),@"jitter"(ms),@"rssiMin",@"rssiMax",@"rssiAvg"}。
// progress 块每采一回调一次（主线程由调用方保证），取消块返回 YES 时提前结束。
+ (NSDictionary *)liush_wifistrongest_roamTestHost:(NSString *)host
                                          duration:(NSTimeInterval)duration
                                          interval:(NSTimeInterval)interval
                                           rssiBlock:(NSInteger (^)(void))rssiBlock
                                           progress:(void (^)(NSInteger done, NSInteger total))progress
                                            cancel:(BOOL (^)(void))cancel;

@end

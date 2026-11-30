#pragma once

#import <Preferences/PSViewController.h>

// WiFi 工具箱（v5.5.0）：当前网络信息（BSSID/信道/2.4G-5G/加密/信号）+
// 附近网络列表 + ping / traceroute / 漫游测试。只读引擎快照 + 调系统 ping，
// 不碰 MobileWiFi/SpringBoard 关联，绝不触发安全模式。
@interface LiushWiFiStrongestToolsController : PSViewController
@end

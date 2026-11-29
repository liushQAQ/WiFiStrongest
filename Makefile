DEBUG = 0
FINALPACKAGE = 1

ARCHS = arm64 arm64e

# Share the SDK and deployment targets with the PreferenceBundle.
include LiushWiFiStrongestBuild.mk
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LiushWiFiStrongest
LiushWiFiStrongest_FILES = $(wildcard Hooks/*.xm Sources/*.m)
LiushWiFiStrongest_CFLAGS = -fobjc-arc -I./Headers -I./Sources
LiushWiFiStrongest_FRAMEWORKS = UIKit Foundation CoreFoundation
LiushWiFiStrongest_LIBRARIES = substrate

include $(THEOS_MAKE_PATH)/tweak.mk

# v5.4.0：进程外执行工具。决策留引擎（SpringBoard 内），执行（扫描+关联）移到
# 独立 root 进程——直接链接 MobileWiFi，持 com.apple.wifi.manager-access
# （见 liushwifihelper.entitlements，theos 按 <目标名>.entitlements 自动签名）。
# 小写目标名 = 安装后的二进制名，引擎按 /usr/bin/liushwifihelper 拉起。
TOOL_NAME = liushwifihelper
liushwifihelper_FILES = Helper/main.m
liushwifihelper_CFLAGS = -fobjc-arc
liushwifihelper_FRAMEWORKS = Foundation CoreFoundation
liushwifihelper_PRIVATE_FRAMEWORKS = MobileWiFi

include $(THEOS_MAKE_PATH)/tool.mk

SUBPROJECTS += LiushWiFiStrongestPrefs
include $(THEOS_MAKE_PATH)/aggregate.mk

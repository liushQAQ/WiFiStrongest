DEBUG = 0
FINALPACKAGE = 1

ARCHS = arm64 arm64e

# Share the SDK and deployment targets with the PreferenceBundle.
include LiushWiFiStrongestBuild.mk
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LiushWiFiStrongest
# v5.5.0：NetDiag 只在设置面板 bundle 编译（工具箱用），不进 SpringBoard dylib——
# 引擎侧保持零改动、零新增依赖，绝不触碰关联路径。
LiushWiFiStrongest_FILES = $(wildcard Hooks/*.xm) $(filter-out Sources/LiushWiFiStrongestNetDiag.m,$(wildcard Sources/*.m))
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
# v5.4.2：helper 只编 arm64 —— arm64e slice 在 MIG 关联回调里踩 PAC 鉴权失败
# （.ips 230030：dispatch_association_result PAC failure）；arm64 进程无 PAC，
# wifiutil 同配方十年可用。tweak 本体保持 arm64+arm64e（SpringBoard arm64e 必需）。
liushwifihelper_ARCHS = arm64

include $(THEOS_MAKE_PATH)/tool.mk

# v5.4.0：entitlements 显式签名。两个实证事实（roothide/theos fork，2026-11-29 排查）：
#  1) 多架构（arm64+arm64e）走 per-arch 链接分支，该分支没有签名步骤，master 只 lipo
#     合并——fat 二进制永远无签名（instance/rules.mk _THEOS_TEMPLATE_DEFAULT_LINKING_RULE）；
#  2) 本 fork 的 makefiles 全仓没有任何 .entitlements 自动发现处理。
# 所以必须在 stage 后显式 ldid 把 manager-access 签进 helper，否则
# WiFiManagerClientCreate 返回 NULL（helper 结果码 10），扫描/关联全废。
after-stage::
	$(ECHO_NOTHING)ldid -Sliushwifihelper.entitlements "$(THEOS_STAGING_DIR)/usr/bin/liushwifihelper"$(ECHO_END)

SUBPROJECTS += LiushWiFiStrongestPrefs
include $(THEOS_MAKE_PATH)/aggregate.mk

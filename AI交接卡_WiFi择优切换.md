# AI 交接卡 · WiFi 择优切换插件（com.liush.wifistrongest）

> 交接时间：2026-11-29 19:00 · 交接人：WorkBuddy · 状态更新：2026-11-30 09:00 **v5.4.2-52 已装机健康**（08:26 首次真触发全链正确零崩溃）→ **v5.4.3-55 同名兜底档已定版并发布**（老总拍板；引擎判定+helper 指定 BSSID 关联+面板；run#54 链接失败→dlsym 根修→run#55 绿，双 asset 就绪待装机；详见「需求定版第 6 条 + 实施记录 14」）；运维侧 mcpcli 节点发现根治（Tailscale 1.104.6 `os`→`OS` 字段变更）
> 接手者读完本文即可开工，禁止脱离本文瞎改。

---

## 一、项目目标（老总需求，语义已定版不得再改）

Dopamine/ElleKit rootless 越狱插件，替代闭源 StrongerFi，**跨 SSID 自动切换到信号最强的已存 WiFi**（不是苹果原生的同 SSID 漫游）。

**定版判定链（老总多轮纠正后锁死）：**

1. **触发**：当前连接的网按频段阈值跌破才扫——2.4G 一针即扫，5G 需连续 2 针确认（防抖）
2. **候选池**：所有已保存密码的网络（无密码的也算），信号高于切换目标阈值 + 不在失败冷却；**白名单不是准入门槛**
3. **排序**：信号分 + 5G 加分（prefer5GMaxDiff=15 的一半 7.5）+ 白名单加分（默认 20，权重高于 5G 偏好），最高分立刻连
4. **频段判定只看信道号**（1~14=2.4G，15~196=5G，>196=5/6G），绝不看 SSID 命名（命名可能是假的）
5. **未连接 WiFi 绝不扫描**（含手动扫描）——此状态扫描实证崩 SpringBoard
6. **同名兜底（v5.4.3 新增，老总 2026-11-30 拍板「可以。加」）**：四台有线桥接路由器同名组网，同名 AP 间默认仍归 iOS 原生漫游；只有当 ①跨 SSID 无候选 ②当前信号跌破深水线（默认 -78，低于触发阈值）③持续满观察期（默认 30s 墙钟，受 60s 空扫退避顺延）④同名里存在优 ≥8dB 的 BSSID（当前 AP 天然被 8dB 门槛排除）——四条件齐备才由 helper **指定 BSSID 关联**（`join <ssid> <bssid>`）；动手即进兜底冷却 600s（成败都算，防多 AP 间蹦），iOS 自己漫游好转永远不打扰。扫描结果字典 v5.4.3 起带 `bssid` 键（空串=符号缺失，兜底自动跳过）。

**当前面板默认参数**：最短扫描间隔 10s（用户改过 5s）/ 2.4G 触发 -75 / 5G 触发 -72 / 目标阈值 -70 / 最小差值 3 / 失败冷却 300s / 同名兜底 开（深水线 -78 / 观察 30s / 最小改善 8dB）/ 锁屏不扫描 开 / 详细日志 开。

---

## 二、工程信息

| 项 | 值 |
|---|---|
| 本地工程 | `E:/desktop/所有skill/tweaks/LiushWiFiStrongest` |
| GitHub 仓库 | `liushQAQ/WiFiStrongest`（推送 main 自动触发 CI） |
| CI | GitHub Actions macos-15，roothide/theos + iPhoneOS16.5.sdk，build.sh rootless |
| 构建产物 | Release tag `v<版本>-<run_number>`，deb 名 `com.liush.wifistrongest_<ver>_iphoneos-arm64.deb` |
| 版本号规则 | `control` 与 `Sources/LiushWiFiStrongestVersion.h` 两处同步改；CI 自动加 run_number 后缀；**历史构建全保留，严禁覆盖** |
| 签名/署名 | 必须 liush |
| 注入目标 | 仅 SpringBoard（LiushWiFiStrongest.plist） |

**关键文件**：
- `Sources/LiushWiFiStrongestEngine.m` — 决策引擎（节拍 5s NSTimer 在主线程，判定跑在自建串行队列）
- `Sources/LiushWiFiStrongestMobileWiFi.m` — MobileWiFi 私有框架封装（全部 dlopen/dlsym，不参与链接）
- `Sources/LiushWiFiStrongestCrashCollector.m` — 崩溃日志采集（Prefs 和 tweak 两个目标都要链接它，见 Prefs/Makefile）
- `LiushWiFiStrongestPrefs/` — 设置面板（**无 wlan entitlement，面板内绝不能自己扫描**，v5.3.0 已砍光 GoodWiFi 功能）

---

## 三、核心问题（未解决，一切工作的焦点）

**切换执行必崩 SpringBoard（安全模式）。** 三次实证，时间线完全一致：

| 时间 | 日志证据 | 崩点 |
|---|---|---|
| 11-29 15:32 | 15:32:04 下发切换(-88→-70) → 15:32:15 引擎重启 | 关联下发后 ~10s |
| 11-29 17:12 | 17:12:20 下发切换(-79→-41) → 17:12:29 引擎重启 | 关联下发后 ~9s，且该时段心跳日志消失（主线程也没了） |
| 11-29 18:48 | 18:48:40 收到手动扫描请求 → 18:49:58 重启，期间零日志 | 手动扫描请求后立即崩 |

**关键事实**：
1. 切换本身每次都**成功**（崩后重启自检显示已连上目标网）——判定/排序/关联全通，崩在关联过渡期
2. respring 型崩溃**不生成 SpringBoard .ips**（采集器只有旧 WiFiFWTrap 固件陷阱报告），拿不到崩溃栈，证据路线走不通
3. 已排除：对象生命周期（v5.3.9 CFRetain 保活+全路径加锁没用）、切换后的扫描打扰（v5.3.10 关联后 45s 全面静默没用）、SBWiFiManager 原生路径（joinNetwork iOS10 已被苹果删掉）
4. 11-27 06:31 的 WiFiFWTrap 是博通固件 watchdog 陷阱（bug_type 209），与插件代码无关，不要混入诊断

**定性**：在 SpringBoard 进程内直接调 MobileWiFi 的关联/扫描，过渡期一翻动就崩——这是 iOS 16 上这条路的本病，继续进程内加固已修了十几版无效，禁止再走。

---

## 四、定版的解决方案（v5.4.0，架构改造，未动工）

**老总已拍板：决策逻辑留在插件，"执行连接"移出 SpringBoard 进程。**

社区实证依据：开源工具 **wifiutil**（qpiu/wifiutil，MIT，十年生产验证；阿里云/掘金多篇机刷农场文章背书）就是这个架构——独立 root 进程持 `com.apple.wifi.manager-access` entitlement，直接链接 MobileWiFi 私有框架做扫描/关联，从不碰 SpringBoard。

### 实施规格

1. **新增 Theos TOOL 目标** `LiushWiFiHelper`：
   - 源码 `Helper/main.m`（约 200 行，参考 wifiutil 的 src/UtilNetworksManager 写法）
   - `LiushWiFiHelper_PRIVATE_FRAMEWORKS = MobileWiFi`（工具直接链接，不用 dlsym）
   - entitlements：`com.apple.wifi.manager-access`（wifiutil 的 entitlements.xml 可抄，加 keychain-access-groups）
   - 命令行接口建议：
     - `liushwifihelper join <ssid>`：WiFiManagerClientCreate → 扫描（WiFiDeviceClientScanAsync）→ 按 SSID 找 WiFiNetworkRef（找不到则用 WiFiManagerClientCopyNetworks 已知网络兜底，自带已存凭据）→ WiFiDeviceClientAssociateAsync 等回调（超时 30s）→ 结果写文件 → 退出码 0/非0
     - 结果文件路径：`/var/mobile/Library/Caches/com.liush.wifistrongest/helper_result.plist`（helper 与 SpringBoard 都可写，注意 rootless 下 /var/mobile 不加前缀）
     - 输出：`code=<0成功>` + 关联到的 ssid
2. **Engine.m 切换腿改造**：
   - `liush_wifistrongest_associateToSSID:` 调用处改为：posix_spawn 拉起 `/var/jb/usr/bin/liushwifihelper join <ssid>`（rootless 路径前缀用 rootless.h 的宏解析；SpringBoard 里禁用 NSTask，必须 posix_spawn）
   - 在引擎后台队列 waitpid 等退出（超时 35s），读结果文件定成败
   - v5.3.10 的 45s 关联静默期**保留**（过渡期连"读当前网络"也别做，这是独立于崩不崩的铁律）
3. **Makefile**：加 `TOOL_NAME = LiushWiFiHelper` + `tool.mk`，layout 放到 `/var/jb/usr/bin/`（rootless 由 THEOS_PACKAGE_SCHEME 自动处理，layout 路径写 `usr/bin/liushwifihelper`）
4. **CI**：build.yml 不用大改（aggregate 会编 TOOL），验证一遍产物 deb 里含 /var/jb/usr/bin/liushwifihelper
5. **版本** 5.4.0（control + Version.h 两处）

### 验收标准（老总检验口径）

- 弱信号触发切换 → **不再安全模式**
- 运行日志出现「切换成功：xxx」
- 连续多次切换稳定（至少 3 次）

### 诊断价值

若改为进程外关联**仍然** respring，则实锤崩因不在插件代码（博通固件/其他 tweak），届时停止修改插件，转向排查共存插件。

### 实施记录（2026-11-29 v5.4.0-48/49，接手 AI 落地）

1. **新增 TOOL 目标 `liushwifihelper`**（小写目标名=二进制名）：`Helper/main.m`（扫描 15s/关联 30s 内置截止，runloop 用 `CFRunLoopRunInMode` 0.5s 轮询，回调只置标志不 Stop——防回调不在调度线程时停错 runloop；关联 block 捕获必须 `__block`）；entitlements 按 wifiutil 抄（manager-access + keychain-access-groups）。
2. **engine 切换腿**：`liush_wifistrongest_executeSwitchViaHelper:`——清旧结果 → posix_spawn（stdout/stderr 落 /dev/null）→ waitpid 轮询 35s 兜底（超时 SIGKILL）→ 读 `helper_result.plist` 定成败（code=0 且 ssid 匹配）。业务结果码：10=缺 entitlement / 12=扫描超时 / 13=找不到 SSID / 14=关联超时，其余=系统关联错误码透传。
3. **三处实证关键发现**（都已核对源码/二进制）：
   - 🔴 iOS 16 的 `WiFiDeviceClientAssociateAsync` 实证签名 = **三参 block 形式** `(device, network, ^(int))`（tweak dlsym 三次切换成功）；wifiutil 老头文件的五参 C 回调是 iOS 7 签名，**禁抄**。
   - 🔴 Theos SDK 的 `MobileWiFi.tbd` **没有** `WiFiDeviceClientCopyAvailableNetworks`——直链代码引用它=CI 链接失败；已知网络兜底只能走 `WiFiManagerClientCopyNetworks`（tbd 在列）。
   - 🔴 roothide/theos fork：**多架构（arm64+arm64e）链接分支没有签名步骤**（`instance/rules.mk` 仅单架构分支有 codesign，master 只 lipo），且**全仓没有 `.entitlements` 自动发现机制**——run#48 产物实测零签名。必须在 Makefile `after-stage::` 显式 `ldid -Sliushwifihelper.entitlements`（run#49 实测嵌入成功）。
4. **CI 验证**：run#49（46257217820）绿；deb 实测含 `var/jb/usr/bin/liushwifihelper`（fat 二进制）+ entitlements 嵌入 + 直链符号引用；产物已存 `releases/`。
5. MobileWiFi.m 旧进程内关联方法保留未删（追加不覆盖铁律），调用点已全部改走 helper。
6. **🔴 真机真相：老总手机是 roothide 不是 rootless**（get_device_info 实证：packageScheme=roothide，jbroot-9E15B1AA082656E8，iPhone15,3 iOS 16.3 20D47）。在装 v5.3.10-47 的 dpkg 记录 = `Architecture: iphoneos-arm64e` + `Pre-Depends: rootless-compat (>= 0.9)`——**装机约定 = rootless deb 转换后强装**：control 改架构 + 补 rootless-compat 预依赖，payload 路径不变（`/var/jb` 软链到 `/`，`./var/jb/*` 落到真实根路径；引擎解析的 `/var/jb/usr/bin/liushwifihelper` 与 dpkg 安装的 `/usr/bin/liushwifihelper` 恰好闭环）。rootless-compat 装法保住了用户偏好（白名单 2 个完好）。
7. **v5.4.0 helper 真机首测崩**（.ips：liushwifihelper-2026-11-29-195214）：SIGBUS @ GetDevice 内 `objc_msgSend(hash) ← objectForKey:` ，启动后 113ms——iOS 16 WiFiManagerClient 是 XPC 异步客户端，Create 后设备字典等 wifid 回包才填好。v5.4.1（run#51）加 runloop 预热 2.5s。
8. **v5.4.1 三连测仍崩同栈**（20:03/20:04/20:05 三份 .ips）→ runloop 时序**不是**根因。头号嫌疑 = **uid**：iOS-MCP 的 run_command 以 mobile(uid 501) 拉起（MCP 主进程本身无 root，特权操作走独立 mcp-root helper），而引擎 posix_spawn 是 root；SpringBoard 内引擎同调用序一直正常。**决定性实验 = 让引擎真实发起切换（root spawn）**：用 iOS-MCP UI 自动化在设置里连一个已存弱信号网（CGH -88）→ 引擎 2.4G 一针触发 → 扫描发现 liush 强候选 → 切换 → helper 以 root 运行。手机自动锁屏会拦 UI 自动化（锁守卫），需解锁窗口。
9. **诊断红利**：helper 崩溃会生成标准 .ips（SpringBoard respring 时代拿不到栈）——进程外架构顺带解决了「崩溃无证据」问题。三轮 mobile-uid 崩溃期间 **SpringBoard 全程存活**（引擎心跳正常、前台正常），架构目标已实锤达成一半。
10. **iOS-MCP 运维配方**（真机 8090，Tailscale 100.100.102.113）：`POST /upload_file` 带 X-Filename 头（**urllib 请求头会触发服务端解析器 400，必须 curl --data-binary**）→ 返回 /var/mobile/Library/Caches/ios-mcp-uploads/... 路径 → `install_app`（deb 走 dpkg，装完自动 respring）。锁屏拦截 run_command/upload/download/UI 类，放行 read_file/get_screen_info/wake_and_home/get_syslog/get_crash_logs/notifyutil 观察类。协议：纯 JSON + Mcp-Session-Id 头 + MCP-Protocol-Version: 2025-11-25。手机 Tailscale 链路会闪断（WinError 10060），脚本必须带重试+重握手。
11. **探针包 root 实测（22:53 与 23:00，root postinst 直跑）**：
    - `.ips 225317`（root，uid=0 实锤）：**SIGBUS 同栈同地址 0xdac11d50，存活 2.63s（=warmRunLoop 2.5s 跑完即崩）→ uid 501 嫌疑被推翻**，mobile/root 全崩，warmRunLoop 固定预热=竞态赌运气。
    - `.ips 230030`（root）：**崩点漂移**——存活 6.8s，GetDevice/扫描/定位目标/AssociateAsync **全部走通**，崩在 `dispatch_association_result` 的 **PAC (pointer authentication failure)**（arm64e MIG 回调）。SIGSEGV≠SIGBUS，证明 XPC 握手有时能完成：GetDevice 是竞态、arm64e PAC 是第二道坎。
    - **entitlement 排除**（ldid -e 全量输出 manager-access 在）、**trustcache 排除**（jbctl trustcache info grep 命中，roothide dpkg 自动提交正常；注意 jbctl 必须 root，MCP run_command 是 mobile 跑不了）。
12. **v5.4.2 修复定稿（已编译落地，run#52）**：① Helper/main.m 弃 GetDevice（wifiutil 十年配方=只用 CopyDevices，Copy 语义未就绪返回 NULL 可安全重试），改 0.5s 一拍轮询 CopyDevices 15s 截止；② Makefile helper 单独 `liushwifihelper_ARCHS = arm64`（弃 arm64e slice 避 PAC，tweak 本体保持 fat）。CI run#52（46285174792）构建成功；产物验收 PASS（`verify_v542.py`：helper=[arm64] 单架构 PAC 免疫、tweak=[arm64+arm64e] fat）。Release v5.4.2-52 双 asset：rootless 原版 + roothide 直装版；另出 **v4 探针包**（probe_v4_arm64e.deb，payload=新 helper 装独立路径 `/usr/bin/liushwifihelper_v542`，postinst root 直跑 join，不覆盖在装 helper、不 respring）。
    - 2026-11-30 00:44 双包已上传手机缓存 `/var/mobile/Library/Caches/ios-mcp-uploads/`（只传不装，零干扰）：`probe_v4_arm64e.deb` + `com.liush.wifistrongest_5.4.2-52_iphoneos-arm64e-roothide.deb`。装探针=先验新 helper（root 上下文，与引擎 spawn 同构）；装直装版=正式升级（respring 一次）。装哪个、何时装由老总定。
    - 踩坑留档：build.yml 的 `on:push` 会对 main 自动构建发版——**手动 workflow_dispatch 必双跑重复 Release**（本次 dispatch run 已当场取消、保留 push run）。以后发版一律 push 自动触发，禁止手动 dispatch。
13. **本机编译缺口（踩坑留档）**：clang64 的 ld64.lld 为 mingw 构建**无 tapi 支持**（正常 v4 tbd 报 unsupported file type）；SDK 缺 MobileWiFi.framework/tbd（CI 的 SDK 有）；无 WSL 发行版；TheosWin-master 只是脚本。**结论：本机只能语法编译，链接必须走 CI**——修复源码就绪后需老总明令触发 CI 打包。
14. **2026-11-30 v5.4.3 同名兜底定版落地（老总拍板「可以。加」）**：
    - **背景**：装机 v5.4.2 后 08:26 首次真触发（liush 2.4G -77 跌破 -75 → ScanAsync → 8 网络全被同 SSID 过滤/低于目标 → 正确跳过，零崩溃）——暴露真痛点：**四台桥接路由器同名，iOS 漫游赖在差 AP 不走**。老总问「四路由器同名不算吗」→ 定版同名兜底档（需求定版第 6 条）。
    - **改动**：① MobileWiFi.m `scanNetworks` 字典补 `bssid` 键；② Engine 新增 `meshRescueCandidate`（四重防蹦判定）+ `!best` 分支兜底执行路径（跨 SSID 主路径零改动）+ `sameMeshLowSince/lastMeshRescueAt` 状态（SSID 变化/信号回升/needScan 不成立三处清零）；③ `executeSwitchViaHelper:bssid:` 第 4 参传 BSSID；④ Helper `join <ssid> [bssid]` 两轮匹配（SSID+BSSID 精确 → 退回仅 SSID → 已存网络兜底），extern 补 `WiFiNetworkGetBSSID`；⑤ 面板新增「同名兜底」组（开关/深水线/观察期/最小改善）。
    - **CI/发版**：run#54（854ca1f）**链接失败**——`WiFiNetworkGetBSSID` 不在 theos SDK 的 MobileWiFi.tbd（同 `CopyAvailableNetworks` 先例，直链必炸），helper 改 **dlsym 运行时解析**（引擎侧同配方；符号缺失时 findNetwork 自动降级仅 SSID 匹配，与引擎「bssid 空串跳过兜底」语义闭环）；run#55（5488491）绿，**Release v5.4.3-55 双 asset**：rootless 原版 + roothide 直装版（convert_roothide.py 转换补传，产物验收 PASS：helper thin arm64 + dlsym 无直链 undefined、tweak fat、dylib 含 meshRescueCandidate/新参数键、面板 plist 含 4 新键）。**新铁律候选：helper 侧加新 MobileWiFi 直链符号前必查 tbd 清单，没有就 dlsym。**
    - **验证状态**：本机语法级自检过（调用点一致、括号平衡、plist 合法）；**helper 指定 BSSID 关联未真机验证**——待真实触发（跌深水线 + 同名有优 AP）或老总手动弱信号场景。
    - **验证状态**：本机语法级自检过（调用点一致、括号平衡、plist 合法）；**helper 指定 BSSID 关联未真机验证**——待真实触发（跌深水线 + 同名有优 AP）或老总手动弱信号场景。
    - **运维侧根治（同日）**：手机换节点反复失联的总根因 = Tailscale 客户端升 1.104.6 后 `status --json` 字段 `os`→`OS`（大写），mcpcli 发现全落空；已修三层（OS/os 双兼容 + 候选队列在线优先逐个 4s 试连故障转移 + 记住最后可用节点 `_mcp_last_base.txt`），冷启动 9.5s 自动挂上 liush14pm-8；守护 pid 27508 持续只读收证。
    - **AP 定位取不到 BSSID 的根因（2026-11-30 真机取证，liush14pm）**：`tools/ios_ap_agent.py` 三条取数路径全挂在同一处——`dlopen("/System/Library/PrivateFrameworks/…")` 被 Dopamine 的 `/System` 重定向拼成 `/var/containers/Bundle/Application/.jbroot-XXXX/System/…`（未打补丁的私有框架不在 jbroot 快照里）→ file-not-found，连锁导致 objc 拿不到 `WiFiManager` 类、`CNCopy` 回 null。**真机实证**：三条候选路径 `[ -f ]` 全 NO、`JBROOT=`（空）、`PY=/usr/bin/python3`。**定性：守护经 `launchctl submit` 起在 mobile 用户域 = jb 域外，本就拿不到私有框架；这不是路径写法问题，页面侧/脚本侧改 dlopen 候选表不可能修好。** 唯一零权限、零重编、零 root 的取数源 = **本插件 SpringBoard 侧（在 jb 域内 + 有 wlan entitlement）已落盘的 `snapshot.json`**：`/var/mobile/Library/Caches/com.liush.wifistrongest/snapshot.json`，顶层 `{timestamp, available, canScan, diagnostic, current:{ssid,bssid,rssi,pct,channel,band,security}, networks:[…]}`，`current.bssid` 即所需；面板进程读同一份快照是既有设计先例（无 entitlement 只能读快照）。**已落地**：agent 新增 `_wifi_tweak_snapshot` 作第一优先方法（`current.bssid` 空则退 `networks[]` 中 `current=1` 那条；`timestamp` 超 `AP_SNAP_AGE`(默 900s) 判过期并明报「插件扫描未运行」），原三条降为兜底；`ios-ap-install.sh` 修掉 `command -v python3` 无条件覆盖首选解释器的真 bug（改为仅全落空才退 PATH）。**新铁律候选：jb 域外进程不得指望私有框架，一律走 jb 域内进程落盘的快照。**

---

## 五、铁律（违反=事故）

1. **未连接 WiFi 绝不扫描**（含手动扫描入口）——v5.3.1 已拦，别拆
2. **MobileWiFi 私有 CF 回调一律借用+拷贝**，禁止 CFBridgingRelease（v5.3.3 血案）
3. **历史构建全保留**（dist/ releases/ 与 GitHub Release），版本号只增不减
4. **设置面板进程没有 wlan entitlement**，面板内禁止任何扫描/关联动作（v5.3.0 砍 GoodWiFi 的原因）
5. 切网过渡期（关联后 ≥45s）内**一切 MobileWiFi 调用全停，连读都不读**
6. 插件重绑成熟期 30 分钟+，成熟期内禁止反复重绑（对齐 6066 项目铁律）
7. 修改只做被点名的，追加不覆盖；落地前查本文档与 git log 避免重复试错
8. **禁止再尝试的已失败路线**：CFRetain 保活（5.3.9）、关联后静默期（5.3.10）、切网冷静期+空退避（5.3.4）——均为进程内方案，已证明压不住
9. **多架构 fat 二进制没有签名**（roothide/theos per-arch 链接分支无 codesign 步骤）：凡需要 entitlement 的工具（helper 及后继），必须 Makefile `after-stage::` 显式 `ldid -S<目标名>.entitlements`；换 theos/升级 fork 后先拆包验证签名再装机
10. **helper 关联签名禁改**：`WiFiDeviceClientAssociateAsync` 用本机实证三参 block 形式；扫描回调 `WiFiDeviceClientScanAsync` 用四参 C 函数指针形式——均以本机实跑为准，老头文件签名已失效
11. **本机 = roothide（iphoneos-arm64e）**：装机一律走「rootless deb → control 改 arm64e + Pre-Depends rootless-compat(>=0.9) → repack → dpkg」约定；直接 dpkg 装 rootless 包报 architecture mismatch。给本机出包 CI 要不要加 roothide matrix 由老总定（转换装法已验证可用）
12. **台账/文档类提交必须带 `[skip ci]`**——每次 push 都会出新 release（run#50 已因此白跑一次被取消）
13. **helper 崩必有 .ips**：出问题先 `get_crash_logs` 查 liushwifihelper-*.ips，别再盲改

---

## 六、版本演进史（供回溯）

| 版本 | run# | 内容 |
|---|---|---|
| 5.2.8-22 | | 改事件驱动：跌破触发阈值才扫 |
| 5.2.9-24 | | 分频段触发（2.4G -75 / 5G -72 两针确认），候选不分频段 5G 加分 |
| 5.3.0-26 | | 砍 GoodWiFi 全部功能（WiFi 详情页扫描按钮崩） |
| 5.3.1-28 | | 未连接一律不扫（含手动） |
| 5.3.2-30 | | 日志降噪（固定文案去重） |
| 5.3.3-32 | | ScanAsync 回调 CFBridgingRelease 过度释放修复（借用+拷贝） |
| 5.3.4-34 | | 切网 30s 冷静期 + 空候选 60s 退避 |
| 5.3.5~5.3.7 | | 崩溃日志复制按钮 / 全量摘要 / Filza→面板内分享 |
| 5.3.8-44 | | 白名单语义纠正：准入门槛 → 优先加分 20 |
| 5.3.9-46 | | 关联目标 CFRetain 保活 + _scanned 加锁（无效但保留，对象生命周期正确性仍必要） |
| 5.3.10-47 | | 关联后 45s 全面静默期（无效但保留，防御纵深） |
| 5.4.0-48/49 | run#48 = 46256237282 / run#49 = 46257217820 | 架构改造：切换执行移出 SpringBoard，独立工具 liushwifihelper（TOOL+entitlements+posix_spawn+结果文件）；-49 补 after-stage 显式 ldid 签 entitlements（run#48 实测多架构产物零签名） |
| 5.4.1-51 | run#51 = 46259781131 | helper runloop 预热 2.5s（首测 .ips：GetDevice 读未就绪字典 SIGBUS）；真机装机成功、引擎健康、SpringBoard 零崩溃；三连测仍崩同栈 → 头号嫌疑 mobile uid，root 上下文实测进行中 |
| 5.4.2-52 | run#52 = 46285174792 | helper 根修双因定稿：GetDevice→CopyDevices 0.5s 轮询 15s 截止（竞态 SIGBUS 根修，wifiutil 配方；root 探针 .ips 225317 同栈崩推翻 uid 嫌疑）+ helper 纯 arm64 弃 arm64e slice（.ips 230030 PAC failure）；已验收、双包上传手机缓存待装 |
| 5.4.3-55 | run#54 失败 / run#55 = 46331821846 | 同名兜底档（老总拍板）：引擎 meshRescueCandidate 四重防蹦判定 + helper `join <ssid> [bssid]` 指定 BSSID 关联（BSSID 符号 dlsym，tbd 无此符号）+ 扫描字典补 bssid + 面板「同名兜底」组；v5.4.2 已装机（06:38 引擎日志实锤），08:26 首次真触发全链正确零崩溃 |

**当前装机版本：v5.4.2-52（2026-11-30 06:38 装机，引擎日志自检实锤）；v5.4.3-55 双 asset 就绪待装机。最新发布：GitHub Release v5.4.3-55。**

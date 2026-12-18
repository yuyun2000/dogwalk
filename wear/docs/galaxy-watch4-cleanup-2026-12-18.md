# Galaxy Watch4（SM-R870）清理与救砖复盘

日期：2026-12-18。设备：Galaxy Watch4 44mm（SM-R870），
`AW2E.240318.016.R870ZCU1IYH1` / Android 14（API 34）。
用途：只给 DogWalk 项圈 Wear 应用测试用，目标是省空间、省电。

> 这是本机这台国行固件上的实测经验，不是通用 debloat 清单。
> 最关键的一条：**不要批量删除核心/常驻系统组件；删到某一条会让手表卡在开机动画，
> 没有 root 时只能 Recovery 恢复出厂。**

## 1. 这次踩的坑

### 安全的一批（重启验证过）

`docs/watch4-safe-remove-20261218.txt` 里的 145 个包（去除 4 个删不掉的）。
执行后重启能正常进系统。清理后剩 **77 个包、0 个第三方应用、4 个 disabled-user**。

4 个 `pm uninstall --user 0` 会报 `DELETE_FAILED_INTERNAL_ERROR` 的包，用
`pm disable-user --user 0`：

```
com.samsung.android.app.telephonyui
com.samsung.android.incallui
com.samsung.chn.apps.devicemanagement
com.samsung.sec.android.application.csc
```

效果（恢复出厂后的基线 → 清理后，均已重启等系统稳定）：

| 项目 | 恢复出厂后 | 安全清理后 |
|---|---:|---:|
| 已安装包 | 218 | 77 |
| 第三方包 | 26 | 0 |
| disabled 用户包 | 0 | 4 |
| /data 已用 | 960 MB | 280 MB |
| /data 可用 | 7.3 GB | 7.9 GB |
| Used RAM (dumpsys meminfo) | 1,090,876 K | 1,002,664 K |
| ServiceRecord 数 | 65 | 53 |

### 出事的第二批（未隔离，别再在这台表上照抄）

在安全的一批之后，又删/停了下面这些（合起来导致重启卡在开机画面）：

```
com.android.intentresolver
com.android.networkstack.tethering
com.android.nfc
com.android.vending
com.baidu.map.location
com.samsung.android.batterysavingsettings
com.samsung.android.clientconnection
com.google.android.clockwork.lesetup
com.google.android.clockwork.modes
com.google.android.gsmediator
com.google.android.gms
com.google.android.gsf
com.google.wear.services
com.samsung.android.wcs.extension
com.samsung.android.wearable.samsungaccount
```

这批没有逐个做“删一个、重启一次”的隔离，所以**不能断言是哪一个**。最可疑的是
GMS / GSF、`com.google.wear.services`、`com.samsung.android.wcs.extension`、
`com.samsung.android.wearable.samsungaccount` —— 它们被 SystemUI / system_server
直接绑定，删掉后 sysui 可能起不来。**不要为了省几十 MB 再删第二批；代价是恢复出厂。**

### 另外两个实测细节

- 删 `com.sec.location.nfwlocationprivacy` 后，`system_server` 持续刷
  `GnssVisibilityControl: Proxy app com.sec.location.nfwlocationprivacy is not found`
  和 `AppOps: Operation not found ... WAKE_LOCK`。用
  `pm install-existing --user 0 com.sec.location.nfwlocationprivacy` 装回即可。
  **这个包不要删**（安全清单里已排除）。
- 大批卸载后 `system_server` 可能飙到 100%+，日志反复出现
  `HealthFirstGrantTimeMan: onPermissionsChanged: no known packages for UID: ...`。
  这不是 boot loop，但会持续；**必须重启一次才会回到 idle**。重启后实测
  `top` 空闲 173/200（system_server 0%），`dumpsys meminfo` 也恢复正常。

## 2. 卡开机后的救砖：Recovery 恢复出厂

没有 root，`pm uninstall --user 0` 删掉的是 user 0 的包状态，**没有可靠的非重置恢复办法**；
`Wipe cache partition` 也救不回来（本次直接做了数据双清）。

Galaxy Watch4 进入 Recovery 的按键步骤（Samsung 官方说明，本机实测可行）：

1. 同时按住**两个侧键**，直到屏幕熄灭并出现 `Samsung rebooting`。
2. 出现 `Samsung rebooting` 时，**连续短按上侧（电源）键 3 下**，进入 Reboot mode 菜单。
3. 短按上侧键移动光标到 **Recovery**，然后**长按**上侧键确认。
4. 进入 Android Recovery 后：**下侧（返回）键移动，上侧（电源）键确认**。
   选 `Wipe data/factory reset` → `Factory data reset` / 确认 → 再选 `Reboot system now`。
   不要选 Bootloader / Upload mode。

参考：Samsung 法国官方复位说明
<https://www.samsung.com/fr/support/mobile-devices/reinitialiser-ma-galaxy-watch4-et-modeles-ulterieurs/>。

## 3. 没有安卓手机：Galaxy Watch4 独立设置

**Watch4 不支持 iOS**。iPhone 上的“三星智能穿戴”（Galaxy Wearable）连不上 Watch4 是正常的，
不用折腾 iPhone。恢复出厂后可以用手表的 standalone 设置，不需要手机和 Samsung 账号：

1. 在欢迎页（有“语言 / 帮助 / 辅助功能”那一页）从屏幕底部**上滑**。
2. 到“连接手机 / 等待连接手机”的页面后，连续点**最上方中央的 Wear OS 小图标**
   约 3–5 次，直到出现英文
   `Please long-tap watch icon for more than 3 seconds`。
3. **长按同一个图标 3 秒以上**，出现 `Starting/正在开始`，等它进入系统。
4. 进系统后：设置 → 关于手表 → 软件信息 → 连点“软件版本”几次开开发者选项，
   再进 设置 → 开发者选项 → 打开 ADB 调试 / 无线调试。

参考：Samsung 德国官方 standalone 说明
<https://www.samsung.com/de/support/mobile-devices/galaxy-watch-ohne-smartphone-einrichten/>。

独立设置后没有手机通知、商店、健康账号等，但**不影响 Wi-Fi ADB 装 APK**——对项圈测试够用。
（网上有些 Samsung 美国页面说 Watch4 必须配手机；本机国行固件用上面的 Wear 图标长按法确实进去了。）

恢复出厂后另外两个坑：

- 时区是 GMT：`adb shell cmd alarm set-timezone Asia/Shanghai`，然后 `date` 确认是 CST。
- 恢复的出厂预装里多了 `com.baidu.BaiduMap`、`com.codoon.gps`、
  `com.samsung.android.watch.budscontroller`、`com.tencent.qqlite`、`com.tencent.qqmusicwatch`。
  这些在本轮安全清单里一起删了。

## 4. ADB 连接 / 配对（macOS）

- 无线调试页的 **connect 端口** 与“配对新设备”的 **pairing 端口** 不同；
  `adb pair <ip>:<pairing_port> <6位码>` 成功后，再 `adb connect <ip>:<connect_port>`。
- 端口每次重启/重开无线调试会变。用 mDNS 找：

```bash
dns-sd -B _adb-tls-pairing._tcp local.   # 配对时
dns-sd -L '<instance>' _adb-tls-pairing._tcp local.
dns-sd -B _adb-tls-connect._tcp local.   # 连接时
dns-sd -L '<instance>' _adb-tls-connect._tcp local.  # 输出里有 host.:port
```

- `adb connect` 报 `No route to host` 不一定是网络问题。`ADB_TRACE=all` 可看到
  `Post-handshake SSL_peek failed [SSLV3_ALERT_CERTIFICATE_UNKNOWN]`，意思是**没配对**，
  用配对码 `adb pair` 即可。
- 本机 DSH 沙箱下 adb 写不了 `~/.android`（`Failed to open .../TemporaryFile: Operation not permitted`），
  会导致配对记录丢失。办法：把 adb server 的 `HOME` 放到 workspace 内并拷入 `~/.android/adbkey*`，
  例如 `HOME=$PWD/.local/android-home adb start-server`。配对成功后下次重启普通 adb 也能用
  （信任关系在手表侧）。
- 清理后**必须重启一次**才省电（见上）。重启后 Wi-Fi 会自动回来，但**无线调试开关不会自动恢复**：
  要在手表上 设置 → 开发者选项 → 无线调试 再手动打开一次（不用重新配对，本次实测再次配对码都不用）。
  打开后 adb 的 mDNS 自动连接就会重新出现。

## 5. 省电设置（已应用）

```
settings put global ambient_tilt_to_wake 0
settings put global ambient_touch_to_wake 0
settings put global smart_illuminate_enabled 0
settings put global wifi_scan_always_enabled 0
settings put global window_animation_scale 0.5
settings put global transition_animation_scale 0.5
settings put global animator_duration_scale 0.5
settings put global master_gestures_enabled 0
settings put secure wake_gesture_enabled 0
settings put secure double_tap_to_wake 0
settings put secure screensaver_enabled 0
settings put secure charging_sounds_enabled 0
settings put secure charging_vibration_enabled 0
settings put system charging_show_info 0
settings put system setting_touch_bezel_on 0
settings put system setting_wake_by_turning_bezel 0
settings put system setting_touch_bezel_vib_feedback_on 0
```

**没有开 `low_power`**：Wear OS 的省电模式会关 Wi-Fi / 定位，项圈后台记录需要定位和 BLE，
反而破坏核心用途。`ambient_enabled` 本来就是 0（息屏常亮已关）。
`auto_wifi` 也没动（保持 Wi-Fi 能连，ADB 和项圈调试要用）。

之后：`pm trim-caches 999999999999999999`（清缓存），再重启一次由用户手动打开无线调试。
最终 ADB 连接以 mDNS 名自动出现（`adb-<设备标识>._adb-tls-connect._tcp`），不用固定端口。

### 项圈专用设置：关闭手腕检测，避免表背反复闪光

手表固定在狗狗胸背上时，表背反复闪光。当时没有活跃的心率采集，系统的佩戴状态却在反复切换。DogWalk 不需要手腕检测。

连接目标 Watch4 后，先记下原值。本机原值为 `0`（开启），设置为 `1` 后关闭手腕检测。

```sh
adb shell settings get global setting_wrist_detection_disabled
adb shell settings put global setting_wrist_detection_disabled 1
adb shell settings get global setting_wrist_detection_disabled  # 应返回 1
```

**SM-R870 实测**：两次回读均为 `1`，现场确认表背停止闪光。项圈前台服务仍在运行，蓝牙、定位和 Wi-Fi 均保持开启。系统仍有佩戴检测监听，无法据此确认光学模块完全断电。此项对续航的贡献未单独测量。

如需恢复本机原来的手腕检测设置，执行以下命令并确认回读为 `0`。

```sh
adb shell settings put global setting_wrist_detection_disabled 0
adb shell settings get global setting_wrist_detection_disabled
```

## 6. 现在的保留项（不要动）

SystemUI / Wear OS Launcher / 设置 / 权限控制器 / PackageInstaller / 输入法（`com.samsung.android.honeyboard`） /
Bluetooth（含 `com.sec.android.app.bluetoothagent`）/ Wi-Fi / 定位（`com.android.location.fused`、
`com.samsung.android.location.locproxy`、`com.sec.location.nfwlocationprivacy`）/
`com.google.android.gms` / `com.google.android.gsf` / `com.google.wear.services` /
`com.samsung.android.wcs.extension` / `com.samsung.android.wearable.samsungaccount` /
Phone/Telecom / keychain / Package/Media provider 等。

这些都是本轮实测“删了就开不了机”或“删了会不停打日志/系统 UI 报错”的范围。
后续如果还要再抠，**一次只动一个包，重启验证，确认稳定后再继续**；不要在连着 ADB 时贪多。

## 7. 当前状态（2026-12-18 23:36 CST）

- 77 个包，0 个第三方，4 个 disabled-user；设备在安全清理后已经重启并验证过，
  `top` 空闲，23:36 时间正确（Asia/Shanghai）。
- 清理后已安装并启动项圈 Wear APK：`com.yunxuanwu.dogwalk.collar` 0.2（versionCode 2）。
  已授予精确定位、后台定位、蓝牙连接/广播、通知；`CollarService` 是前台服务（notification id 41），
  BLE 广告已启动。界面显示「等待主人连接 / GPS 与 IMU 休眠 / 低功耗待机」，截图
  `docs/watch4-collar-installed.png`。
- 首次盘点/清理前的详细 dump 与命令结果在 `wear/.local/watch4-cleanup-20261218/`（git ignored，只供本机查）。

# 带狗去（DogWalk）— 遛狗、旅行、记录

一个本机优先、支持 **iCloud（CloudKit）私有跨设备自动同步**、Apple Watch 与 iPhone 双端联动的 iOS / watchOS 应用：专为记录带狗狗散步的 GPS 轨迹、时长、沿途排泄、幼犬社会化进度、体重变化与狗狗旅行日记而设计，并支持免服务器 AI 界面定制与个人 Agent 开放读取。

- **在线产品与文档**：https://yuyun2000.github.io/dogwalk/
- **隐私政策**：https://yuyun2000.github.io/dogwalk/privacy.html
- **技术支持**：https://yuyun2000.github.io/dogwalk/support.html
- [三星 Galaxy Watch4 项圈测试版 0.4 下载与安装](wear/README.md) · [GitHub 版本页](https://github.com/yuyun2000/dogwalk/releases/tag/watch4-v0.4)

## 第一次出门

1. 在 iPhone 首页点「开始遛狗」。名字可留空，第一次记录自动创建「我的狗狗」。之后在「狗狗」里补充生日或修改目标。
2. 平时点「随手记尿尿」或「随手记便便」，点错可在提示条撤销。近 7 天的图表按有散步记录的天数统计，短途也算。
3. 默认首页右上角「更多」可打开统计、补录和切换完整首页。底栏隐藏的足迹或狗狗也可从此处打开，返回后保持原布局。主题编辑统一从「设置」进入。
4. 手表上先点一下记下遇见的对象，回家后在「狗狗 → 社会化清单」确认反应。待确认不计入正向进度。旧记录中原有的「平静」不会被改写，可从项目历史逐条修正。建议同步更新手机与手表。
5. 浏览足迹时，点击「附近」才请求定位。点选地点可查看对应散步中距标记 200 米内最近三次带坐标的社会化记录。

## 备份与分享

在「设置 → iCloud 云同步、备份与遛狗人」生成的离线备份采用 **v2 流式 `.dogwalk` 单文件归档**（标准 ZIP STORE 容器，元信息 `archive.json` 与原始二进制 `media/` 照片分离存储），导出与恢复均在后台分批按需流式读写、支持实时进度与随时取消，大幅降低大相册备份的内存峰值；同时完全向下兼容历史 v1 JSON 单卷/分卷 `.dogwalk`（每卷上限 128 MiB）与标准 GPX（上限 100 MiB）。重复导入会按原记录标识自动去重并跳过重复媒体读取。

备份未加密，可能包含精确路线、备注、心率与训练标识，请仅存放在可信位置。**iCloud（CloudKit）同步严格隔离 Apple 健康数据**：所有从 Apple 健康读取的历史补录记录、心率与体能训练标识均单独存放在本机专属健康存储区（`DogWalkLocalHealth.store`，`cloudKitDatabase: .none` 且排除系统云备份），不上传至 iCloud，也不写入 Agent 目录。分享卡默认关闭备注；自动 Agent 目录会移除心率、训练标识、相册标识和照片，但仍可能包含备注、地点或已授权的路线，请先检查定位隐私选项和目录访问权限。

## 核心特性

- **Apple Watch + iPhone 三模式记录与健康保护**
  - **双端联动（主力）**：手表开启 `HKWorkoutSession` 与路线记录，通过原生 `startMirroringToCompanionDevice` + `WatchConnectivity` 实时镜像同步到 iPhone 锁屏实时活动 / 灵动岛，两端均可一键记尿/便/社会化/喝水/暂停，结束遛狗带二次确认与「放弃本次」保护，崩溃/重启自动恢复活跃体能训练。
  - **可选的 Apple 健康写入**。经授权后，训练默认按「其他体能训练」写入，也可切换为「户外步行」或「不写入 Apple 健康」。活动圆环和有氧适能估算由系统决定。
  - **忘关遛狗保护**：回到家停留超 8 分钟或长时间静止超 10 分钟，iPhone 与 Watch 自动提醒是否结束遛狗，防止把回家躺沙发也录进轨迹。
  - **手表独立（不带手机）与手机独立（不戴表）**：手表支持双频 GPS 离线队列持久化回传，手机支持后台 CoreLocation 轨迹记录、断点自动恢复及从 Apple 健康补录历史步行/其他户外训练。
- **温馨视觉主题与零门槛 AI 界面定制（Agent UI DSL v2）**
  - 内置 4 套治愈系主题（**暖阳草坪**、**燕麦奶咖**、**星夜 Ultra**、**落日海岸**，支持深浅外观）与 5 种卡片材质、4 套字形、3 档密度与自定义圆角。
  - **让 AI 编排首页**　在「设置 → 外观主题与 AI 界面定制」选「完整离线」或「简短联网」，复制提示词并补一句需求，例如“开始遛狗用胶囊按钮，今日进度用切角大数字，狗狗与足迹并排，不显示天气”。粘贴整段回复，核对布局和隐藏项，再应用。可撤销，手动导入不改变 Agent 目录权限。
  - **手动试用**　[首页布局和配色工具](https://yuyun2000.github.io/dogwalk/theme.html)可直接生成 JSON。只换颜色可以粘贴 `{"accent":"#14735F"}`。新简写 `modules` 与 `tabs` 仅显示列出的项，省略字段保留现有设置。原有完整格式和 MCP 提案仍使用 `enabled: false` 隐藏单项。遛狗、设置和开始按钮常驻。
  - **示例**　粘贴以下一行，会把开遛放到最上面，两个半宽模块紧随其后。隐藏底栏的足迹与狗狗，卡片仍然能点开。

    ```json
    {"modules":[{"kind":"quickActions","shape":"capsule"},{"kind":"dogProfileMini","span":1,"shape":"rounded"},{"kind":"footprintsMini","span":1,"shape":"chamfered"}],"actions":["startWalk","logWater"],"tabs":["walks","settings"]}
    ```

  - **进阶 MCP 目录自动化**：也支持通过用户授权的 iCloud Drive 目录配合 `dogwalk-mcp` 的 `get_ui_layout` / `propose_ui_layout` 异步提交草案。
- **出门贴心工具与完整统计分享**
  - **Apple 天气与地面防烫爪 / 防冻爪微提示**：接入原生 **Apple WeatherKit** 实时天气（仅发送粗化至约 1.1 km 的坐标，含官方署名与法律链接），结合日照与紫外线区分日间柏油烫爪、夜间闷热、雨天与冬季冰雪防冻爪提示（可在设置随时关闭）。
  - **3:4 散步日记**　可选狗名、日期、路线、时长、距离、配速、尿尿、便便、喝水、社会化与备注。默认隐藏地点，路线只保留裁剪后的轮廓。允许显示具体地点并勾选路线后，有效轨迹叠加到 Apple 地图。请先检查地图、照片和文字再分享。
  - **单次遛狗随手拍 & 就诊 1 页摘要**：遛狗详情页与旅行日记支持 `ImageIO` 后台降采样附加照片；狗狗档案页支持一键导出近 14 天肠胃排便（含全部 ≥5 分异常明细）与体重走势图 1 页长图给兽医。
- **快捷指令、锁屏组件与手表表盘复杂功能**
  - 内置全套 `App Intents`（开始遛狗、结束遛狗、记尿尿、记便便、记体重、查今日摘要/上次便便时间）与中文 Siri 短语。
  - 支持 iPhone 操作按钮、Apple Watch Ultra 操作按钮（`StartWorkoutIntent` + 遛狗中再次按下快速打点）、控制中心 `ControlWidget`、iPhone 桌面与锁屏交互小组件（支持跨午夜自动清零与零解锁记尿/便）、Apple Watch 表盘复杂功能（`DogWalkWatchWidgets`）与 NFC 贴纸自动化。
  - 排泄事件 `walkID` 可空：既可在遛狗中打点在轨迹上，也可平时在家/阳台独立随手记。
- **主角是狗：科学保护、足迹地图与旅行日记**
  - 幼犬保护模式（按每月龄 5 分钟单次上限且不超过成犬目标上限，支持自定义覆盖，超量手表与手机双重提醒防过载）与成犬按品种能量等级目标；7 大类 40 项社会化清单（支持自定义增删与撤销单条记录）与 3–16 周黄金窗口期提示。
  - 地图总览叠加最近 60 条含轨迹记录的降采样路线 + 自动地点聚类 + 离家超过 30 km 自动建议生成旅行日记。
- **iCloud 私有同步、精准地图与开放生态**
  - **iCloud 私有同步**。启用时通过 SwiftData 与 CloudKit 同步普通记录。本机健康补录、训练关联与心率不参与同步。手动导出未加密的 .dogwalk 完整备份时请妥善保存文件。
  - **中国大陆坐标系精准纠偏**：底层统一存储国际标准 WGS-84 坐标（确保 GPX、HealthKit 与海外旅途 100% 标准），在中国大陆 Apple MapKit 高德底图渲染时自动转为 GCJ-02，手动选点设家高精度逆解回 WGS-84。
  - 原生支持多遛狗人署名与 IoU 智能去重；支持进阶授权本地/iCloud Drive 文件夹作为 Agent 同步目录（`NSFileCoordinator` diff 增量写出，默认开启家附近 200 m 隐私区，未设家时 fail-closed 降级），并配套纯 Python 零依赖开源 MCP Server（`tools/dogwalk-mcp/dogwalk_mcp.py`）。

## 工程结构

```
dogwalk/
├── Packages/DogWalkCore/      # 共享领域模型、L0 Open Format、主题/布局规范、气象/统计/防忘关引擎、GPX 1.1 与单测
├── DogWalk/                   # iOS 26+ 主应用（SwiftUI + SwiftData + 主题系统 + WeatherKit + WatchConnectivity + App Intents）
├── DogWalkWatch/              # watchOS 26+ Apple Watch 伴随端（HKWorkoutSession + 崩溃恢复 + Ultra 操作按钮 + 声明式手表布局）
├── DogWalkWidgets/            # Live Activity / 灵动岛 + 控制中心 ControlWidget + 桌面与锁屏交互小组件
├── DogWalkWatchWidgets/       # watchOS 表盘复杂功能（圆形 / 矩形 / 行内 / 边角）
├── Config/                    # 4 个 Target 的 Info.plist、Entitlements 与 PrivacyInfo.xcprivacy
├── design/icon/               # 浅色户外松绿 + 深色 Ultra 暗钛橙极简 SVG 源稿与预览
├── tools/dogwalk-mcp/         # 伴随本地 MCP Server（11 个工具 + 单元测试）
└── docs/DESIGN.md             # 总体设计文档
```

## 运行与验证

1. 用 Xcode 26+ 打开 `DogWalk.xcodeproj`，为 `DogWalk`、`DogWalkWatch`、`DogWalkWidgets`、`DogWalkWatchWidgets` 选定自己的开发 Team，并在 Apple Developer 后台为 `DogWalk` App ID 启用 **App Groups（`group.com.yunxuanwu.dogwalk`）**、**iCloud（CloudKit 容器 `iCloud.com.yunxuanwu.dogwalk`）**、**HealthKit** 与 **WeatherKit** 能力。
2. 运行 `DogWalkCore` 核心单测：
   ```bash
   cd Packages/DogWalkCore && swift test
   ```
3. 运行 `dogwalk-mcp` 单元测试：
   ```bash
   cd tools/dogwalk-mcp && python3 -m unittest -v test_dogwalk_mcp.py
   ```
4. 启动本地 MCP Server（指向 App 授权的同步目录，例如 iCloud Drive 中的 `DogWalk-Agent`）：
   ```bash
   python3 tools/dogwalk-mcp/dogwalk_mcp.py ~/Library/Mobile\ Documents/com~apple~CloudDocs/DogWalk-Agent
   ```

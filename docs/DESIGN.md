# 带狗去（DogWalk）总体设计 v0.5

> 状态：总体设计待确认稿，2026-12-12。标注「待真机验证」的项在 M1/M2 实机调试时核实。

## 0. 名称、标识与图标

- **App 名称**：`带狗去 - 遛狗、旅行、记录`
  - 顺着读即“带狗去遛狗 / 带狗去旅行 / 带狗去记录”，同时直白概括三大核心场景。
  - 主屏显示名：`带狗去`。
  - 查重情况：App Store 中文「遛狗」品类已有《汪迹》《遛遛汪》《遛狗么》《去遛狗》《遛一圈》《拉了没》《遛探》《狗搭》等；「带狗去」经公开检索暂未发现同名 App，**最终以 App Store Connect 能否占用为准**。
  - SKU 建议：`daigouqu-ios`（纯英文不可变标识）。
  - 工程内部代号保持 `DogWalk`，Bundle ID 保持 `com.yunxuanwu.dogwalk`（Watch 目标为 `com.yunxuanwu.dogwalk.watchkitapp`）。
  - 英文名待后续出海/英文版时再定。
- **App 图标**（极简几何纯手写 SVG，无动物肖像、无位图依赖、不透明 1024×1024）：
  - 设计语言：仅 3 个清晰几何元素——**地图定位针（出行/足迹）+ 极简狗爪印（狗）+ 单笔轨迹曲线与起点圆点（遛狗路线）**；结构极简、代码不足百行、后期极易微调，完美适配 Liquid Glass / 深色 / 着色模式。
  - 浅色户外松绿版：[icon-minimal-green.svg](../design/icon/icon-minimal-green.svg)（预览 [icon-minimal-green-preview.png](../design/icon/icon-minimal-green-preview.png)）
  - 深色 Watch Ultra 暗钛国际橙版：[icon-minimal-ultra.svg](../design/icon/icon-minimal-ultra.svg)（预览 [icon-minimal-ultra-preview.png](../design/icon/icon-minimal-ultra-preview.png)）
  - 多尺寸与 Watch 圆标对比图：[icon-minimal-compare.png](../design/icon/icon-minimal-compare.png)
  - 两者天然可配对为 iOS 的**浅色默认图标 + 深色模式图标**（或任选其一为主图标、另一套作为 App 内可选替换图标）。
  - 分层结构：`background` / `route` / `pin-paw`，可直接导入 Apple Icon Composer。

## 1. 产品定位与核心原则

- **自用优先，按上架标准建设**：先满足自己遛 Zero 的真实日常，但从第一天按 App Store 审核规范、多狗架构、空状态与隐私披露要求实现。
- **Apple Watch 为主、iPhone 联动 + 独立兜底**：初期仅支持 Apple Watch（自用设备 Ultra 4）。带手机出门时双端联动，不带手机时手表独立记录回来自动同步，不戴表时 iPhone 独立记录。
- **本地优先、数据主权归用户**：无账号、无自建后端、无第三方统计 SDK；数据全部保存在本机 SwiftData，支持完整导出与恢复。
- **主角是狗，不伪造测不到的指标**：人的步数和心率交给 Apple 健康，本 App 记录狗去了哪、走了多久、排泄状态、社会化接触与旅行回忆。
- **Agent 友好**：从 v1 数据模型与文件规范起，为用户的个人 Agent 预留清晰、安全、只读优先的开放读取链路。

## 2. 功能范围与边界

| 模块 | v1（首发范围） | 后续迭代 |
|---|---|---|
| 遛狗记录（轨迹 + 时长） | ✅ 手表独立/联动记录 + 手机独立记录 + HealthKit 历史步行补录 | 自动识别遛狗 |
| 快捷指令与一键触发 | ✅ 快捷指令动作全套 + 控制中心/锁屏按钮 + 操作按钮 + Siri + NFC 自动化 | Watch 复杂功能扩展 |
| 便便 / 尿尿 | ✅ 遛狗中一键打点 + 平时在家/阳台独立随手记 + 1–7 粪便评分 | 异常趋势提醒 |
| 运动量预估与提醒 | ✅ 幼犬单次上限（防过量轻震）+ 成犬按品种每日目标 + 未遛提醒 | 配速强度分级、高温烫爪提示 |
| 足迹（带狗去过的地方） | ✅ 路线、探索迷雾、地点聚类（去过几次/最近一次） | 新地点解锁 |
| 狗狗旅行日记 | ✅ 离家阈值自动建议建旅行 + 关联遛狗记录 + 相册照片 + 每日图文时间线 | 旅行长图/明信片分享 |
| 社会化清单 | ✅ 7 大类约 40 项预置清单 + 遛狗中快捷打勾 + 反应记录 + 窗口期提示 | 自定义训练计划 |
| 体重 | ✅ 简单记录（kg）+ 折线图 | 品种生长曲线参考 |
| 多人遛狗 | 🔌 模型预留 `walkerID` / `source` + `.dogwalk` / GPX 文件导入去重 | CloudKit 家庭共享（另评估隐私口径） |
| Agent 生态 | ✅ L0 开放格式 + L1 App Intents + L2 Agent 同步文件夹 + L3 开源 `dogwalk-mcp` | 按用户反馈扩展查询工具 |
| 疫苗 / 医疗病历 | ❌ 不做（频次极低，不增加复杂度） | — |

## 3. 系统架构与双端联动

```mermaid
flowchart LR
  subgraph Watch["watchOS App (Apple Watch Ultra 4)"]
    WS["HKWorkoutSession + HKWorkoutRouteBuilder"]
    WE["大按钮打点: 尿 / 便 / 社会化"]
    WM["双端实时状态镜像 + 离线待传队列"]
  end
  subgraph Phone["iOS App (iPhone)"]
    PR["手机独立模式: CoreLocation + Live Activity"]
    LA["锁屏实时活动 / 灵动岛 (联动控制)"]
    ST[("SwiftData 本地库 (唯一真相源)")]
    UI["遛狗 / 足迹 / 狗狗 / 设置"]
    IM["导入器: .dogwalk / GPX / HealthKit 补录"]
    EX["全量备份 + Agent 同步文件夹写出"]
  end
  HK[("Apple 健康 (HealthKit)")]
  WS -- 写入本 App 训练与路线 --> HK
  WS <-->|startMirroring / WCSession| LA
  WM -- 结束后 transferFile 完整包 --> ST
  PR --> ST
  LA --> ST
  HK -- 可选只读补录 / 丢包兜底 --> IM --> ST
  ST --> UI
  ST --> EX
```

### 3.1 三种记录模式
1. **双端联动模式（主力：戴 Ultra 4 + 带手机）**：
   - 在手表开始遛狗 → 启动 `HKWorkoutSession`（`.walking` 户外）+ `HKWorkoutRouteBuilder`，并通过 `startMirroringToCompanionDevice()` 与 `WCSession` 同步会话状态到 iPhone。
   - iPhone 锁屏同步拉起 **Live Activity / 灵动岛**，显示实时时长、距离与「尿 / 便」快捷按钮；任意一端打点，两端即时同步。
   - 达到幼犬单次建议上限时，手表轻震提醒。
   - 结束后：手表写入一条带本 App metadata（`dogwalk.walkID`、`dogIDs`）的 HealthKit 训练与路线，同时将完整记录包（元数据 + 轨迹点 + 事件列表）通过 `transferFile` 发给 iPhone 入库。
2. **手表独立模式（戴 Ultra 4 不带手机）**：
   - 借助 Ultra 4 双频 GPS 独立记录轨迹与打点；记录包落手表本地待传队列，回到手机附近后自动 `transferFile` 补传，同时可从 HealthKit 路线作二次兜底。
   - Ultra 操作按钮：支持 App Intents `StartWorkoutIntent` 一键开始遛狗；**待真机验证**：遛狗进行中按操作按钮能否映射为打点“便便/标记段”。
3. **手机独立模式（未戴手表）**：
   - 从 iPhone 直接开始遛狗，使用 `CoreLocation` 后台定位 + 锁屏实时活动 / 灵动岛单手打点，结束后直接写入 SwiftData，并可按设置决定是否同步写入一条步行训练到 Apple 健康。

### 3.2 信息架构（页面结构）

**iPhone 端（4 个底部 Tab）**
1. **遛狗**：今日状态卡（今日已遛次数/累计时长 vs 目标、上次便便距今、未遛/超量提示）、单一主入口「开始遛狗」、按时间轴排列的遛狗记录列表（点入详情看地图轨迹、事件图钉、照片、编辑备注与狗）。
2. **足迹**：顶部切换「足迹地图 / 旅行日记」。地图模式可查看路线、探索迷雾与地点聚类（去过次数、最近日期）。旅行模式按时间线展示每次出行，支持离家 > 30 km 自动弹窗建议创建旅行。
3. **狗狗**：狗狗档案切换、简单体重记录与曲线、社会化清单（带窗口期提示与正向体验进度）。
4. **设置**：Apple 健康（HealthKit）授权与数据边界说明页、遛狗与如厕提醒、多人/历史记录导入（`.dogwalk` / GPX / Apple 健康补录）、Agent 开放接口与隐私区配置、全量数据备份恢复、隐私政策。

**watchOS 端（3 屏左右滑动）**
1. **控制屏**：开始 / 暂停 / 结束、大号时长、距离、幼犬单次上限进度条。
2. **打点屏（遛狗中默认居中）**：超大单手按键「尿尿」「便便」（点击即记时间 + 当前 GPS + 震动；便便后可选 1–7 性状或直接忽略）+ 下方「社会化」常用项快捷入口。
3. **状态屏**：当前选中的狗、手机连接状态、人的实时心率（次要参考）。

### 3.3 快捷指令与系统级一键触发（App Intents + ControlWidget）

与 Agent 生态 L1 共用同一套 `App Intents` 底层，避免重复实现，把“开始遛狗”和“随手记一笔”压缩到 1 秒内完成：

- **快捷指令（Shortcuts）动作清单**：
  - `开始遛狗`：可选指定狗与记录模式（手表联动 / 纯手机），默认采用默认狗免弹窗立即开遛。
  - `暂停 / 继续遛狗`、`结束遛狗`：结束动作返回本次时长、距离、地点与排泄摘要，方便用户自己串联备忘录或消息模板。
  - `记一次尿尿` / `记一次便便`：支持**遛狗进行中实时打点**（自动挂到当前遛狗记录与 GPS 坐标），也支持**平时在家/阳台未遛狗时独立记一笔**（归属当天排泄记录）；便便动作支持可选 1–7 性状参数。
  - `记一次社会化接触`（选清单项 + 反应）、`记体重`（输入 kg）。
  - `查今日遛狗摘要`、`查距上次便便多久`（可配合早晚自动化或 Siri 播报）。
- **物理按键与系统零跳转入口**：
  - **Apple Watch Ultra 4 操作按钮**：通过 `StartWorkoutIntent` 一键开始遛狗（遛狗中能否复用作打点标记，M2 真机验证）。
  - **iPhone 操作按钮（Action Button）**：直接绑定「开始遛狗」或弹出 3 项快捷菜单（开始遛狗 / 记尿尿 / 记便便）。
  - **控制中心控件（`ControlWidget`）与锁屏快捷按钮**：无需解锁进 App，一键开遛或一键记尿/记便。
  - **Siri 预置中文短语（`AppShortcutsProvider`）**：如「用带狗去开始遛狗」「用带狗去记一下便便了」「用带狗去查今天遛了多久」。
  - **NFC 贴纸自动化（零代码复用快捷指令）**：门口牵引绳挂钩贴一张 NFC 标签，手机一碰自动开遛；阳台厕所旁贴一张，一碰记尿/便。

## 4. 数据模型

```mermaid
erDiagram
  Dog ||--o{ WalkDog : walks
  Walk ||--o{ WalkDog : includes
  Walk |o--o{ WalkEvent : has
  Walk ||--o| RouteTrack : has
  Walk }o--o| Trip : "belongs to"
  Trip ||--o{ TripEntry : has
  Dog ||--o{ WeightEntry : has
  Dog ||--o{ SocialExposure : has
  SocialItem ||--o{ SocialExposure : "checked by"
  Walker ||--o{ Walk : records

  Dog { uuid id string name string breed date birthday string energyLevel string avatarPath }
  Walk { uuid id date start date end double distanceMeters int activeSeconds string source uuid walkerID uuid hkWorkoutID string placeName string note date updatedAt }
  RouteTrack { uuid walkID blob encodedPoints "压缩: 时间偏移/经纬度/精度/海拔" double minLat double maxLat double minLon double maxLon }
  WalkEvent { uuid id uuid walkID "可空: 在家/阳台独立记录时为空" string type "pee/poop/social/photo/note" date time double lat double lon int stoolScore uuid dogID uuid socialItemID string note }
  Trip { uuid id string title date start date end string city string coverAssetID string note date updatedAt }
  TripEntry { uuid id date day string text string photoAssetIDs }
  WeightEntry { uuid id date date double kg string note }
  SocialItem { uuid id string category string title bool builtin }
  SocialExposure { uuid id date date string reaction "calm/curious/afraid" uuid walkID string note }
  Walker { uuid id string name bool isMe }
```

- **唯一真相源**：SwiftData 存储全部业务数据；`RouteTrack` 以轻量二进制（delta 编码）独立存表，避免列表页加载大量坐标点拖慢滑动。
- **照片只存引用**：仅存 PhotoKit `localIdentifier`，不重复拷贝原图。
- **可追溯去重**：每条 `Walk` 均有稳定 `UUID`、`source`（`watch` / `phone` / `import` / `healthkit`）、`walkerID` 与 `updatedAt`，天然支持多人导入去重与 Agent 增量同步。

## 5. 运动量预估与提醒

- **口径诚实**：传感器测的是人走过的时长和路线，不是狗自由奔跑的真实里程，UI 统一称「遛狗时长」，不虚标「狗狗运动量」。
- **幼犬保护模式（默认 < 12 月龄，边牧等中大型犬可延至 15 月龄）**：
  - 按常见经验法则「每月龄 5 分钟 / 次，每日 2 次」计算**单次建议上限**（用户可微调），重点防止幼犬关节过载或边牧过度兴奋。
  - 遛狗进行中接近/达到单次上限时，手表轻震提示。
- **成犬目标模式**：按品种能量等级给默认每日时长（如边牧属高能量，默认 ≥ 90 分钟/天，可自由调整）。
- **本地提醒（均可单独开关）**：① 设定时段尚未遛狗；② 遛狗中达到幼犬单次上限；③ 距上次便便超过设定小时数。

### 5.1 三端记录与统计口径

- 首页标明发起设备。运动模式下，手机和 Apple Watch 可以相互提供辅助定位。详情分别显示通过过滤的辅助定位点数和用于修正或补齐轨迹的点数。只有实际采用了辅助定位才标记「已融合」。旧记录缺少计数时保留未知。
- 手机发起运动模式时，手表辅助采集，手机保存唯一一条训练。若手表未回应，手机最多尝试唤醒三次，每次间隔至少 20 秒。实时消息按会话和本次恢复时间过滤，暂停前后的辅助训练分别计算。手表回传每段动态能量累计值，重传只更新同段的总量。手机优先关联已有的手表能量样本，实时段与已有样本重叠时不重复写入，不用心率估热量。
- 保存、打开详情或切回前台时，在授权范围内查询本机发起的记录。按本机训练 UUID 或唯一匹配的行程标识和起止时间查训练统计。训练已保存时即使路线写入失败也要保留 UUID。无训练统计时单列同期手表样本，排除手工输入、暂停、重复时间戳和重叠累计样本。同期步行与跑步距离、动态能量只用于对照，不修改原训练、主人或项圈里程。关闭健康写入时不补查。
- 对开启牵绳修正的记录，若无法在主人定位间插值，则以最近 10 秒内主人的定位、定位精度、允许移动距离和绳长排除明显漂移。仅影响地图和时间轴显示。逐秒项圈轨迹相邻点相隔 6 秒或以上时分段，末段缺定位时显示最后定位及缺口时长。录制起止依据项圈时间轴，不能由最后一个坐标推断。
- 「统计与里程碑」按近 7 天、近 30 天或全部记录汇总项圈数据。独立项圈记录不增加主人里程。多狗同行时，只把数据归给已知佩戴者。无法确认佩戴者的多狗历史记录只参与全部记录的汇总。
- 狗狗里程以项圈活动摘要为准。估算步数和步态仅供参考，采样中断单列，缺少活动摘要的记录不计入狗狗活动合计。

## 6. 足迹与旅行日记（融合设计）

- 单日可以从图形日历直接选择，也可以用前后箭头逐日浏览。保留自定义日期及时间区间。
- 地图优先显示有归属的项圈轨迹，缺少可用数据时按遛狗人轨迹估算并标注来源。路线图展示最近 60 条有效路线。探索迷雾按筛选内所有有效散步计算，每格约 25 米见方，同一趟在一格只计一次。到访 1、2、5 次逐级减淡，远景保留最小开口。柔化边缘只影响显示，格数按实际落点统计。切换到迷雾时默认从最近一次展开到全部日期，保留用户手选的日期和狗狗。
- 记录自动命名会从过滤后的轨迹中段取最多三个相距至少 25 米的点。至少两处返回同一非道路地标时使用该名称，其余按出发时段显示。历史疑似路名仅在界面隐藏，详情编辑可恢复原名。手工更名优先，标记随备份保留。

- **同一套空间底座**：每次遛狗结束后计算边界框与主停留点，通过系统逆地理编码获取街区/公园/城市名，自动归并到「地点」（半径阈值内聚合为同一常去地点）。
- **旅行自动发现**：用户在设置中标记“家”的大致位置后，当某次遛狗起点离家超过阈值（默认 30 km），首页/足迹页弹出轻提示：“带 Zero 去了【城市/地点】，要整理成一次旅行日记吗？”。
- **旅行时间线**：一次旅行自动聚合该日期区间内的遛狗轨迹与足迹地图，按日期和地点从系统相册推荐候选照片（需授权选择性相册访问），配每日文字形成时间线卡片。

## 7. 社会化清单（预置约 40 项）

- 按幼犬月龄展示社会化黄金窗口期提示（约 3–16 周，过后自动切换为“日常脱敏与巩固”）。
- 每项支持多次接触记录与反应标记（`平静` / `好奇` / `紧张害怕`），默认目标为每项累计 ≥ 3 次正向接触。
- 预置 7 大类（可自定义增删）：
  - **人**：小孩、老人、戴帽子/口罩的人、外卖骑手、穿制服的人、撑伞的人
  - **动物**：小型犬、大型犬、猫、鸽子/鸟
  - **交通工具**：电动车、自行车、公交车、汽车近距离经过、坐车、电梯
  - **声音**：鸣笛、施工、雷雨、鞭炮烟花、吹风机、吸尘器
  - **地面**：草地、金属井盖/格栅、楼梯、湿滑地砖、沙地
  - **环境**：宠物医院、宠物店、夜晚街道、人多的广场、商场门口
  - **身体接触**：摸爪、看耳朵、剪指甲、洗澡、戴牵引绳和胸背

## 8. 多人遛狗与导入（预留接口）

- 每条 `Walk` 原生携带 `walkerID` + `source`，默认创建“我”一位遛狗人，可新增家人/朋友/代遛人。
- v1 支持导入两种文件：
  1. **`.dogwalk` 包**（本 App 导出的单次或批量记录，遵循 L0 开放格式，含 JSON 元数据、事件与 GPX 轨迹），别人通过微信或 AirDrop 发来后点击即可导入。
  2. **标准 `.gpx` 文件**（代遛人使用其他运动 App 记录时）。
- 导入器自动按 `UUID` 与时间重叠度检测重复，导入前让用户确认归属哪只狗、由哪位 `Walker` 遛的。

## 9. Agent 生态（开放读取方案）

目标：不引入任何自建云服务，让用户自己的各类 Agent（Siri / Apple Intelligence、快捷指令、Mac 上的 Claude Code / Codex、OpenViking、家庭 NAS 服务等）都能**稳定、低摩擦、安全地读取**遛狗与旅行数据；任何写入都必须经过用户在 App 内显式确认。

```mermaid
flowchart TB
  subgraph L0["L0 开放数据规范 (DogWalk Open Format v1)"]
    F["JSON Schema + GPX 1.1 + Markdown 摘要 + llms.txt"]
  end
  subgraph L1["L1 本机即时访问: App Intents"]
    AI["AppEntity: Dog / Walk / Place / Trip"]
    SI["Siri / Apple Intelligence / Spotlight / 快捷指令"]
  end
  subgraph L2["L2 跨设备镜像: Agent 同步文件夹"]
    DIR["用户通过系统文件选择器授权目录 (iCloud Drive / NAS / 本地)"]
  end
  subgraph L3["L3 桌面与自建 Agent 桥接: dogwalk-mcp (开源)"]
    MCP["本地 MCP Server (stdio / Streamable HTTP), 读同步文件夹"]
  end
  APP[("SwiftData 本地库")] --> AI --> SI
  APP -- 每次变动原子增量写出 --> DIR --> MCP --> AG["用户的 Agent"]
  AG -- 仅可向 inbox/ 提交草案 --> DIR -- 用户在 App 内逐条确认 --> APP
  F -.统一契约.-> AI
  F -.统一契约.-> DIR
```

### 9.1 四层设计细节
- **L0 开放数据格式（所有对外接口的单一契约）**：
  - 带明确 `schemaVersion`（如 `1.0`）与稳定 `UUID`。
  - 每次遛狗对应三个互补文件：`<walkID>.json`（结构化元数据/统计/事件）、`<walkID>.gpx`（标准轨迹）、`<walkID>.md`（人类与大模型可直接阅读的自然语言摘要）。
  - 根目录附带 `manifest.json`（格式版本、隐私脱敏级别、最后更新时间）、`index.json`（轻量目录索引，Agent 无需全盘扫描）以及 `llms.txt`（格式自述，任何 Agent 读完即可自主解析目录）。
  - 多人分享的 `.dogwalk` 导出包复用完全相同的 JSON/GPX 格式。
- **L1 本机接口：App Intents**：
  - 暴露核心实体 `Dog`、`Walk`、`Place`、`Trip`。
  - 只读意图：`GetTodayWalkSummary`、`QueryWalks`、`GetWalkDetail`、`GetWeeklyStats`、`GetLastPoopTime`、`GetSocialProgress`。
  - 写入意图：`StartDogWalk`、`LogWalkEvent`（尿/便）、`AddTripNote`，均遵循系统确认交互。
  - 既原生接入 Siri / Apple Intelligence / Spotlight，又可通过「快捷指令」自由转发给任意个人 Webhook 或本地 Agent。
- **L2 Agent 同步文件夹（无需服务器即可打通 Mac / NAS Agent）**：
  - 设置页提供「开放给 Agent」开关，用户通过系统 `UIDocumentPickerViewController` 选定任意目录（例如 iCloud Drive 里的 `DogWalk-Agent/` 或挂载的飞牛/群晖 NAS SMB 共享目录），App 保存安全作用域书签（Security-Scoped Bookmark）。
  - 每次遛狗结束或数据修改后，使用原子写入增量更新：
    ```
    DogWalk-Agent/
      llms.txt
      manifest.json
      index.json
      dogs.json
      places.json
      stats/daily.json
      walks/2026/12/<walkID>.json | .gpx | .md
      trips/<tripID>.json | .md
      inbox/          # 仅用于接收 Agent 写入提议（待用户在 App 内确认）
    ```
- **L3 开源伴随组件 `dogwalk-mcp`**：
  - 独立开源轻量 MCP Server（读用户本机/iCloud/NAS 上的 `DogWalk-Agent/` 目录），开箱提供 `list_dogs`、`list_walks`、`get_walk`、`get_stats`、`list_places`、`list_trips`、`get_social_progress`、`search_walks` 等只读工具。
  - 唯一写入工具 `propose_entry` 只往 `inbox/` 写一条带来源说明的 JSON 草案；**Agent 永远无法直接修改 App 主库**，需用户下次打开 App 时审核点“采纳”才入库。

### 9.2 Agent 隐私分级保护
- 因为外部 Agent 可能将文本或坐标送往云端大模型，L2 同步文件夹提供三档位置隐私（默认启用第 1 档）：
  1. **家附近隐私区（默认）**：自动裁掉距离“家”半径 200 m（可调）以内的轨迹点并模糊起终点坐标。
  2. **仅地点名模式**：只导出街区/公园/城市名与时长/距离统计，不导出精确经纬度与 GPX。
  3. **完整原始坐标**：适用于纯本地模型/私有 NAS 环境。
- 支持按类别独立勾选导出内容（轨迹 / 排泄记录 / 体重 / 社会化 / 旅行日记），并在 `manifest.json` 中如实声明当前隐私级别。

### 9.3 v1 明确不做
- 不在 iOS App 内常驻本地 HTTP / MCP Server（受后台挂起限制且存在审核风险）。
- 不在 App 内捆绑聊天式大模型 UI（保持工具纯粹，把智能对话交给用户自己的 Agent）。

## 10. 隐私、本地化与 App Store 合规

- **HealthKit 显式披露（Guideline 2.5.1）**：设置一级入口、授权引导、记录来源标识与隐私页均明确写明「Apple 健康（HealthKit）」读写范围，并提供独立说明页。
- **隐私营养标签**：不收集用户数据。开启 Agent 同步文件夹时明确提示：“App 仅写入你指定的本机/文件目录；若该目录同步至云端或接入第三方大模型，数据去向由你的目录与 Agent 决定，建议开启家附近隐私区。”
- **本地化与发行节奏（沿用 HealthArchive 规范）**：
  - 首发全界面锁定简体中文（统一 `zh_CN` 公历日期格式，图表轴显式中文标签，不随英文系统语言回落）。
  - 首发地区：中国大陆（配合相应合规）、港澳台、新加坡、马来西亚、美加澳新；欧盟暂缓。
  - 商业化：免费下载、首发全功能免费无付费墙、暂不接 IAP。
- **备份恢复**：支持一键导出完整 `.zip`（L0 JSON + GPX + 配置），删除重装后可完整恢复。

## 11. 技术选型与工程拆分

- **开发工具**：本机已确认安装 Xcode 27.0（iOS 27.0 SDK / watchOS 27.0 SDK）。
- **代码架构**：同一 Xcode 工程含 `DogWalk`（iOS）、`DogWalkWatch`（watchOS）、`DogWalkWidgets`（锁屏实时活动 + 桌面小组件）三个 Target，共享本地 Swift Package `DogWalkCore`（领域模型、轨迹压缩与 GPX/L0 编解码、运动量规则引擎、地点聚类、脱敏工具）。
- **地图**：MapKit（国内坐标偏移交给系统地图处理，底层统一存储系统定位坐标）。
- **旧脚手架处置**：现有约 960 行脚手架中，`HealthKitService` 的部分读取/路线查询与 `WalkDetailView` 的地图渲染可作为参考，旧主流程（读 Apple 原生步行再打标）直接废弃重构，开发期不背兼容包袱。

## 12. 里程碑规划

> Zero 将于 **2026-12-15（周二）** 打第三针。具体何时能落地行走以兽医意见为准（通常建议最后一针后再观察一段时间）；在此之前，抱出门或推车出门已可真机实测双端轨迹与社会化打点。

| 阶段 | 核心交付 | 验收标准 |
|---|---|---|
| **M1 双端记录闭环** | `DogWalkCore` + SwiftData 模型 + L0 格式定稿；Watch `HKWorkoutSession` 录制与 `transferFile` 回传；iPhone 列表与详情地图 | 真机（Ultra 4 + iPhone）遛一次，手机端自动出现完整轨迹、时长与距离 |
| **M2 双端联动、打点与快捷指令** | Watch 尿/便/社会化大按钮；iPhone 独立模式 + 锁屏 Live Activity / 灵动岛双端联动；全套快捷指令动作 + 控制中心/操作按钮/Siri + 在家独立记排泄；Ultra 操作按钮实测 | 单手牵绳 1 秒打点；操作按钮/控制中心/NFC 一碰即开遛或记排泄，两端同步无丢点 |
| **M3 运动量与提醒** | 幼犬单次上限规则 + 手表超量轻震；成犬每日目标；本地未遛/如厕提醒 | 连续 3 天实测提醒准确、无误报 |
| **M4 足迹与旅行日记** | 全轨迹足迹地图 + 地点聚类；离家 30 km 自动旅行建议；相册照片与每日文字时间线 | 用一次真实带狗出行生成完整旅行日记 |
| **M5 体重、社会化与导入导出** | 体重记录与曲线；40 项社会化清单与窗口期；`.dogwalk` / GPX 导入去重；全量备份恢复 | 导出 → 卸载重装 → 导入可 100% 还原数据 |
| **M5.5 Agent 开放生态** | 补全只读/查询 App Intents + Agent 同步文件夹 + 三档位置脱敏 + 开源 `dogwalk-mcp` | 本机 Mac 上的 Agent 通过 MCP 准确回答“Zero 这周遛了多久、便便几次、去过哪些地方” |
| **M6 上架准备** | 首次引导、空状态、HealthKit 显式披露页、公开隐私/支持页、多尺寸图标与商店截图 | TestFlight 真机验收通过 → 提交 App Store 审核 |

## 13. 进入开发前最后确认（3 个决策点）

1. **最低系统版本**：建议 **iOS 26 / watchOS 26 起**（覆盖最新两个大版本，原生统一 Liquid Glass、SwiftData、App Intents 与双端训练镜像，几乎无兼容包袱）；如果希望兼容更多老机型，可降到 iOS 18 / watchOS 11。
2. **首发语言与地区**：是否确定沿用 HealthArchive 节奏（首发简体中文，首批覆盖中国大陆、港澳台、新马、美加澳新，暂缓欧盟）？
3. **图标定稿**：上面两套极简几何图标（户外松绿 [icon-minimal-green.svg](../design/icon/icon-minimal-green.svg) 与 Ultra 暗钛橙 [icon-minimal-ultra.svg](../design/icon/icon-minimal-ultra.svg)），倾向选哪一套作默认图标（或直接浅色用绿、深色用暗钛橙配成一对）？

# DogWalk Collar BLE Protocol v1（StickS3 + Unit GPS v1.1 ↔ iPhone / Watch）

> 本文档为 `feat/sticks3-collar-firmware`（固件端）与 `feat/collar-ble-app`（App 端）的**唯一二进制线协议合同**。所有多字节整数统一为 **Little-Endian（小端序）**，经纬度统一采用 **标准 WGS-84 × 10⁷（`int32`）**；中国大陆地图展示纠偏（WGS-84 → GCJ-02）仅在 iOS App 渲染层执行，固件与协议始终存储和传输纯 WGS-84。

---

## 1. 硬件基准（M5Stack StickS3 + Unit GPS v1.1）

| 项目 | 规格 |
| --- | --- |
| 主控 | M5Stack StickS3（ESP32-S3-PICO-1-N8R8，8MB Flash / 8MB OPI PSRAM，内置 BMI270 6 轴 IMU + 250 mAh 锂电 + 135×240 LCD + 蜂鸣/扬声器） |
| 外部 GNSS | Unit GPS v1.1（U032-V11，ATGM336H-6N / AT6668 多星 GPS+BDS+GLONASS+Galileo，接 Grove Port A） |
| Grove PORT.CUSTOM 引脚 | Black=GND，Red=5V，Yellow=G9，White=G10。R8 仅接收，G10 优先，G9 备用，不驱动 UART TX。 |
| UART 波特率 | 启动默认不开启 Grove 输出。R10 手机开遛后自动检查供电，外部有效输入连续 3 次或纯电池 3650–4300 mV 连续 5 次后尝试开启 GPS。115200、9600（8N1）依次尝试，每种速率各监听两脚，每脚 3 秒，校验正确后锁定。 |
| 本地持久化 | ESP32 LittleFS 环形会话存储（保留最近 32 条会话 / 按实际分区预留 32 KiB，仅回收已同步会话） |

---

## 2. BLE 广播与 GATT UUID 定义

- **广播设备名**：`DogWalk-Collar-XXXX`（取芯片 BLE MAC 后 2 字节大写十六进制，如 `DogWalk-Collar-A3F9`）
- **主服务 UUID（带入广播包以便 iOS 后台唤醒扫描）**：
  - `SERVICE_UUID`: **`D06A0001-4B7A-4D57-9C31-7A6F5E8B0001`**
- **Manufacturer Specific Data（可选，6 字节，Company ID `0xFFFF` 测试/开源段）**：
  - Byte `0..1`: `0xFFFF`（Little-Endian）
  - Byte `2`: `protocolVersion` = `0x01`
  - Byte `3`: `mode`（`0=idle`, `1=walking`, `2=syncing`, `3=charging`, `4=savePending`（等待校时或重试写入，保持供电））
  - Byte `4`: `batteryPct`（`0..100`）
  - Byte `5`: `unsyncedSessionCount`（`0..255`）
- **特征值（Characteristics）**：
  1. **`CTRL_UUID`**: **`D06A0002-4B7A-4D57-9C31-7A6F5E8B0001`** — `Write` / `WriteWithoutResponse`（App → 项圈控制指令）
  2. **`STATUS_UUID`**: **`D06A0003-4B7A-4D57-9C31-7A6F5E8B0001`** — `Read` + `Notify`（项圈 → App 状态与 1Hz 实时轨迹点，固定 **32 字节**）
  3. **`DATA_STREAM_UUID`**: **`D06A0004-4B7A-4D57-9C31-7A6F5E8B0001`** — `Notify`（项圈 → App 离线会话列表与分包二进制轨迹流）
  4. **`GPS_DIAG`**（R7 可选）：`D06A0005-4B7A-4D57-9C31-7A6F5E8B0001`，Read + Notify，1 字节。0 待机、1 检测、2 有有效报文、3 有报文后休眠、4 无数据、5 供电未就绪（不代表必须接 USB）、6 低电、7 电压读数异常、8 输出异常、9 上次启动中断或欠压复位、10 存储失败。握手不依赖此特征。仅在有效报文后才向原 STATUS 上报搜星；拒绝启动时不进入 Walking。
  5. **`STEPS`**（R9 可选）：`D06A0006-4B7A-4D57-9C31-7A6F5E8B0001`，Read + Notify，8 字节小端：`sessionId(u32), totalSteps(u32)`。开始时清零，记录中每秒更新，结束后为 0/0。App 仅接收与当前非零会话 ID 一致的数据。握手不依赖该特征，STATUS 和 DWCK 布局不变。

仅在遛狗会话中累计运动。StickS3 本地识别步态，过滤静止及疑似抓挠、甩头；步数是估计的步态次数，不是四爪落地总次数。GPS 质量不足时以走、跑步幅乘以相应步数估距，良好定位可在本次会话内校准步幅。同步时按 DWCK 的有效 `stepDelta` 汇总；全程没有有效坐标也保留运动数据，不生成虚拟轨迹。


---

## 3. 校验算法

- **CRC16-CCITT-FALSE**（用于 `DATA_STREAM` 每帧完整性校验）：
  - Poly `0x1021`，Init `0xFFFF`，RefIn `false`，RefOut `false`，XorOut `0x0000`。
  - 测试向量：ASCII `"123456789"` → **`0x29B1`**。
- **CRC32 (IEEE 802.3)**（用于整条离线会话文件的最终完整性校验）：
  - Poly `0xEDB88320`（反射），Init `0xFFFFFFFF`，XorOut `0xFFFFFFFF`。
  - 测试向量：ASCII `"123456789"` → **`0xCBF43926`**。

---

## 4. `CTRL` 控制指令格式（App → 项圈）

| Opcode | 名称 | Payload（小端序） | 总长度 | 说明 |
| --- | --- | --- | --- | --- |
| `0x01` | `SYNC_TIME` | `u32 unixTs` | 5 B | 校时；每次连上后 App 必须先发 |
| `0x02` | `START_WALK` | `u32 unixTs`, `u32 sessionId`, `i32 approxLatE7`, `i32 approxLonE7` | 17 B | 同一会话重连不重置记录。GPS 受限但已校时且电量允许时仅记录运动。以 STATUS 的 Walking 和匹配的 sessionId 确认，0 表示由固件生成非零 ID。 |
| `0x03` | `STOP_WALK` | `u32 sessionId` | 5 B | 结束当前记录，落盘完整二进制会话文件，立即关闭 Grove 5V 断电省电 |
| `0x04` | `REQ_SESSION_LIST` | 无 | 1 B | 请求所有本地会话摘要（通过 `DATA_STREAM` 的 `0x10` 帧返回） |
| `0x05` | `PULL_SESSION` | `u32 sessionId`, `u32 offsetBytes` | 9 B | 从 `offsetBytes` 起断点续传指定会话的二进制数据（通过 `DATA_STREAM` 的 `0x20` 帧分片推送） |
| `0x06` | `ACK_SESSION` | `u32 sessionId` | 5 B | App 校验 CRC32 后仅对已持久化或用户明确放弃的会话确认，固件将该会话标记为 `synced=1` |
| `0x07` | `BEEP_FIND` | `u8 durationSec`（1..10） | 2 B | 项圈蜂鸣并亮屏闪烁寻狗/找项圈 |
| `0x08` | `SET_CONFIG` | `u16 walkStrideCm`, `u16 runStrideCm`, `u8 autoScreenOffSec` | 6 B | 更新默认步幅初值与息屏时间（默认 `38 cm` / `72 cm` / `15 s`） |

---

## 5. `STATUS` 固定 32 字节通知包（项圈 → App，Read / Notify）

遛狗中每秒 Notify 1 次；待机中状态变化或每 10 秒 Notify 1 次。

| Offset | 类型 | 字段 | 说明 |
| --- | --- | --- | --- |
| `0` | `u8` | `protocolVersion` | 固定 `0x01` |
| `1` | `u8` | `mode` | `0=idle`, `1=walking`, `2=syncing`, `3=charging`, `4=savePending`（等待校时或重试写入，保持供电） |
| `2` | `u8` | `batteryPct` | `0..100` |
| `3` | `u8` | `gpsFix` | `0=off`, `1=searching`, `2=2D`, `3=3D` |
| `4` | `u8` | `satellites` | 当前有效卫星数 |
| `5` | `u8` | `hdopX10` | `HDOP × 10`（如 `1.4` → `14`，未知 `255`） |
| `6` | `u8` | `activityState` | `0=rest`, `1=sniffWalk`, `2=trot`, `3=sprint`, `4=playScratch` |
| `7` | `u8` | `unsyncedCount` | 未同步离线会话数 |
| `8..11` | `u32` | `sessionId` | 当前进行中的会话 ID（idle 时为 `0`） |
| `12..15` | `u32` | `elapsedSec` | 当前遛狗已进行秒数 |
| `16..19` | `u32` | `fusedDistanceMeters` | 本次融合后狗狗总里程（米） |
| `20..23` | `i32` | `latE7` | 最新有效 WGS-84 纬度 × 10⁷（无定位时为 `0`） |
| `24..27` | `i32` | `lonE7` | 最新有效 WGS-84 经度 × 10⁷（无定位时为 `0`） |
| `28..29` | `u16` | `speedCmps` | 当前速度（cm/s，例如 `250` = `2.5 m/s` = `9.0 km/h`） |
| `30..31` | `u16` | `sprintCount` | 本次冲刺次数 |

---

## 6. `DATA_STREAM` 分帧格式（项圈 → App，Notify）

每帧结构（最大 180 字节，兼容 iOS 默认协商 MTU ≥ 185）：

| Offset | 类型 | 字段 |
| --- | --- | --- |
| `0` | `u8` | `frameType`：`0x10`=会话列表，`0x20`=会话数据分片，`0x21`=传输完成/错误回执 |
| `1..4` | `u32` | `sessionId`（列表帧时为 `0`） |
| `5..6` | `u16` | `seq`（0-based 分片序号） |
| `7..8` | `u16` | `totalSeq`（总分片数） |
| `9..10` | `u16` | `payloadLen`（本帧负载字节数，≤ 160） |
| `11 .. 11+N-1` | `bytes` | `payload` |
| `11+N .. 12+N` | `u16` | `crc16`（对字节 `0 .. 11+N-1` 计算 CRC16-CCITT-FALSE） |

### 6.1 会话列表负载（`frameType = 0x10`）
- `count(u8)` + `count` 条定长 **24 字节** `SessionSummary`：
  - `sessionId(u32)`，`startUnixTs(u32)`，`durationSec(u32)`，`fusedDistanceMeters(u32)`，`pointCount(u16)`，`sprintCount(u16)`，`maxSpeedCmps(u16)`，`flags(u8: bit0=synced, bit1=hasGPS)`，`reserved(u8)`

### 6.2 完整离线会话二进制格式（`frameType = 0x20` 重组后的完整字节流）
1. **文件头（固定 36 字节）**：
   - `magic(4B)` = `"DWCK"` (`0x44 0x57 0x43 0x4B`)
   - `version(u8)` = `0x01`，`flags(u8)`，`reserved(u16)`
   - `sessionId(u32)`，`startUnixTs(u32)`，`durationSec(u32)`，`fusedDistanceMeters(u32)`
   - `restSec(u16)`，`walkSec(u16)`，`trotSec(u16)`，`sprintSec(u16)`，`sprintCount(u16)`，`maxSpeedCmps(u16)`
2. **点数量字段（2 字节）**：`pointCount(u16)`
3. **轨迹点数组（`pointCount × 16 字节`）**，每点 `CollarTrackPoint`：
   - `dtSec(u16)`（相对 `startUnixTs` 偏移秒数）
   - `latE7(i32)`，`lonE7(i32)`（WGS-84 × 10⁷；若本点仅 IMU 推算无有效 GPS，则填 `0, 0` 且 `flags bit0 = 0`）
   - `speedCmps(u16)`
   - `hdopX10(u8)`
   - `activityState(u8)`
   - `stepDelta(u8)`（自上一点以来 IMU 步数增量）
   - `flags(u8)`（`bit0 = hasValidGPS`, `bit1 = isStationaryZUPT`, `bit2 = isSprintPeak`）
4. **文件尾（4 字节）**：`crc32(u32)`（对文件头起至轨迹点数组末尾全部字节计算 IEEE CRC32）。

### 6.3 传输结果帧（`frameType = 0x21`）
- `statusCode(u8)`: `0x00=EOF_OK`, `0x01=NOT_FOUND`, `0x02=INVALID_OFFSET`, `0x03=READ_ERROR`, `0x04=ACK_OK`
- `totalBytes(u32)`

---

## 7. 连接、掉线容错与双轨融合逻辑

1. **配对与绑定**：
   - 用户在 App「设置 → 蓝牙项圈（StickS3）」允许蓝牙后自动扫描（按 `SERVICE_UUID` 过滤）→ 选择 `DogWalk-Collar-XXXX` → 绑定到指定狗狗 `dogID`（当前一次绑定一个设备）。
   - App 持久化 `peripheralUUID`、`deviceName`、`boundDogID`。
2. **自动重连与后台恢复**：
   - iPhone `CBCentralManager` 启用 `CBCentralManagerOptionRestoreIdentifierKey` 与 `UIBackgroundModes: bluetooth-central`；App 启动/切回前台时用 `retrievePeripherals(withIdentifiers:)` 直接发起挂起连接，无需持续耗电扫描。
   - 连上并订阅 `STATUS` + `DATA_STREAM` 后，自动执行握手：`SYNC_TIME` → `REQ_SESSION_LIST`；若发现 `synced == 0` 的离线会话，自动按序 `PULL_SESSION` → CRC32 校验 → 落盘 → `ACK_SESSION`。
3. **遛狗联动与跑远断连兜底**：
   - **同步开遛**：iPhone 开始或收到附近 Apple Watch 的新鲜开遛状态，且已绑定该狗的项圈并启用自动联动 → 自动下发 `START_WALK(now, sessionId, approxLat, approxLon)`；项圈先记录运动，供电条件允许时自动尝试开启 GPS，1Hz 推送 `STATUS`。有有效定位时 App 可实时画**狗子轨迹（暖橙色虚线/实线）**与**主人轨迹（森林绿）**。
   - **断连处理**：超出蓝牙范围时，已经开始记录的项圈继续在内存中收集轨迹，结束后写入 LittleFS。重连后补发停止指令。StickS3 的手表开遛需要 iPhone 中转，暂停时狗狗仍可活动，项圈持续记录直到结束。
   - **结束拉全量**：主人点「结束保存」→ 下发 `STOP_WALK` → 项圈落盘关闭 GPS 5V 电源 → App 自动拉取完整 `sessionId` 二进制包替换实时缓存点（补齐断连期间所有轨迹点！），保存进 `WalkEntity` 的狗子双轨字段并 `ACK_SESSION`。
4. **离线独立遛狗与自动时间归并**：
   - 没开手机/带手表独立出门，或家人带狗出门时，未连接手机可长按 B 2 秒开始，再长按结束。R11 短按 A 仅唤醒首页，不向 GPS 供电，长按 A 3 秒保存后关机。
   - 回家靠近 iPhone 自动拉回离线会话：若与已有 `WalkEntity`（例如 Apple Watch 刚传回来的那次遛狗！）存在**时间重叠（重叠占比 ≥ 40% 或起止差 ≤ 5 分钟）且狗狗匹配**，自动把狗子轨迹和活动统计**无缝合并**到该次遛狗记录；否则创建一条新的 `source = .collar`（或离线记录）遛狗卡片，绝不丢数据！

## Watch4 0.2 独立控制扩展

- 原手机 CTRL、STATUS、DATA_STREAM 与 STEPS 保持兼容。Watch4 无蜂鸣或步幅配置。新增同服务 UUID 前段 D06A0007 与 D06A0008，其余部分相同。
- 0007 只允许已绑定、加密、完成校时的手机读取 32 字节随机授权。手机通过配对的 WatchConnectivity 应用上下文传送，Apple Watch 存入本机钥匙串。更换手机配对时重新生成授权。轨迹拉取仍只开放给手机。
- 0008 为独立加密读写。读取返回授权 SHA-256 前 8 字节和 12 字节新随机数。带响应写入 20 字节，按顺序为操作码 02 或 03、非零 SID 小端 4 字节、HMAC-SHA256 前 15 字节。签名输入为完整读值加操作码与 SID。每次写入消费该连接的挑战。成功响应表示该 SID 已在采集或已停止。不同 SID 不会抢占运行中的记录。
- SID 取行程 UUID 的 16 字节 SHA-256 前 4 字节按大端解释，零映射到 1。手机与手表分别推导。手表开遛时以直连为主，已授权时手机只补停及同步。未收到授权时沿用附近手机中转。
- DWCK 与列表 flags 的 bit2 标记手表直连发起。iPhone 等待对应的保存或放弃消息后处理，禁止未认领的手表数据提前独立入库。重发 STOP 若记录已同步或从未创建，返回 ACK_OK 以清理队列。测试步骤见 wear/README.md。

## Watch4 0.3 运动估距

DWCK 每秒采样的 flags bit3 表示本秒使用步幅估距，与 bit0 的有效坐标标记独立。无定位时经纬度为零。Watch4 在 STATUS 和 DWCK 的 hdopX10 字段按现有换算约定传递系统水平精度半径的两倍（米 × 2，255 表示未知），这是精度编码，不能用于还原真实卫星几何 HDOP。里程由项圈累计，同一秒只选择定位速度或运动估距之一。

## Watch4 0.4

D06A0009 为能力标记。支持时 iPhone 的控制指令 09 为 13 字节，依次为操作码、开始秒、SID、狗狗 UUID 摘要（与 SID 同算法），整数小端。Apple Watch 可在开始指令 SID 后附 4 字节同一摘要，认证覆盖扩展字段，保留 15 字节签名。旧端仍使用原协议。
DWCK 点 flags 高三位为相对强度。bit4 和 bit3 同置且 bit0 清零表示前后定位约束的短时推算点。旧版按无 GPS 处理。状态 4 为剧烈晃动，不计前进步数，时长单独由点统计。

## Watch4 0.5

DWCK **会话头** flags 的 bit3 表示 0.5 运动算法，列表透传此位。bit4 仅用于本地离线回放预览，实表不会通过 BLE 发送回放。逐点 flags、分片格式和 ACK 语义不变。手机以项圈开始时间减去主人开始时间修正逐点相对时刻，牵绳修正只作用于坐标，不改变项圈里程。

## Watch4 0.6

会话头 flags 同时置 bit3 与 bit5 表示加入双 IMU 周期判别和新的强度量程。沿用 DWCK v1 点长和活动枚举。1 表示步行，2 表示可能跑动，3 为测速支持的冲刺，4 为剧烈晃动。逐秒 IMU 分类不用于切换计距步幅。缺速的 0 值不等同于可信静止。

iPhone 对带 bit3 的记录在活动汇总中可选保存 gaitSamples 和 collarOffsetSeconds。前者每秒一字节，第 i 字节对应项圈第 i+1 秒结束时的活动，停录缺口为 255。后者为项圈相对主人开录的时间差，Apple Watch 迟到时随轨迹一起对齐。两个字段都不存原始传感器读数、主人速度或坐标。旧记录只有合计时不生成时间轴。控制、回传、ACK 和 Apple Watch 独立开停命令不变。

## Watch4 0.7 寻主电话

可选特征 D06A000A-4B7A-4D57-9C31-7A6F5E8B0001，使用加密读、加密写并要求写入回执。只允许已绑定、完成校时的当前主人手机访问。旧客户端和不支持此特征的项圈沿用原握手。

- 读取只返回单字节 0 或 1，分别表示未设置或已设置。
- 写入单字节 0 删除。写入 1 后紧跟 ASCII 电话号码设置，格式为可选的加号和 7 至 15 位数字。最长 17 字节。拒绝空号、分片、偏移写和无回执写。
- 仅在本机存储成功后返回成功。号码不进入广播、轨迹、状态包、训练或备份。更换已绑定的主人设备时清除。用户应在原手机解绑前主动移除。

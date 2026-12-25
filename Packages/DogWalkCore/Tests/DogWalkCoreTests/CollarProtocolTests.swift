import Foundation
import Testing
@testable import DogWalkCore

@Suite("StickS3 项圈 BLE 二进制协议、校验与双轨归并测试")
struct CollarProtocolTests {
    private func location(_ time: Double, _ north: Double, accuracy: Double = 10) -> RoutePoint {
        RoutePoint(timestampOffsetSeconds: time, latitude: 22 + north / 111195,
                   longitude: 114, horizontalAccuracy: accuracy)
    }

    @Test("逐秒步态保留停录缺口，独立于主人速度与定位，兼容旧存档")
    func gaitTimeline() throws {
        let samples = [CollarActivityState.rest, .sniffWalk, .trot, .sprint, .trot].enumerated().map { i, state in
            CollarTrackPoint(dtSec: UInt16(i == 4 ? 6 : i+1), latE7: 0, lonE7: 0,
                speedCmps: 0, hdopX10: 255, activityState: state, stepDelta: 0, flags: 0)
        }
        var session = CollarSessionPayload(flags: 40, sessionId: 1, startUnixTs: 1000, durationSec: 6,
            fusedDistanceMeters: 7, restSec: 1, walkSec: 1, trotSec: 2, sprintSec: 1,
            sprintCount: 1, maxSpeedCmps: 0, points: samples)
        var metrics = session.toActivityMetrics()
        #expect(metrics.motionRevision == 6)
        metrics.collarOffsetSeconds = 10.03
        let restored = try JSONDecoder().decode(DogCollarActivityMetrics.self, from: JSONEncoder().encode(metrics))
        let owner = (6...21).map { location(Double($0), Double($0)*3) }
        let dog = [location(11, 1), location(12, 2, accuracy: 38), location(14, 3)]
        let timeline = try #require(CollarTimeline(metrics: restored, dog: dog, owner: owner))
        #expect(timeline.frames.count == 6)
        #expect(timeline.runs == [2..<4, 5..<6])
        #expect(timeline.frames[4].state == nil)
        #expect(timeline.frames[0].state == .rest)
        #expect((timeline.frames[0].ownerNetSpeed ?? 0) > 2.9)
        #expect(timeline.frames[0].position == dog[0])
        #expect(timeline.frames[1].position == nil)
        #expect(timeline.frames[2].position == nil)
        #expect(timeline.frames[3].position == dog[2])
        for route in [[], [location(7, 0), location(8, 1), location(15, 4)],
                      [location(8, 0), location(10, 99), location(14, 6)]] {
            let missing = try #require(CollarTimeline(metrics: restored, dog: [], owner: route))
            #expect(missing.frames[0].ownerNetSpeed == nil)
            #expect(missing.runs == timeline.runs)
        }
        session.flags = 0
        let old = try JSONDecoder().decode(DogCollarActivityMetrics.self, from: JSONEncoder().encode(session.toActivityMetrics()))
        #expect(CollarTimeline(metrics: old, dog: dog, owner: owner) == nil)
    }

    @Test("伸缩绳按同时刻插值，保留绳内折返，不能按标称精度豁免漂移")
    func leashProjection() {
        let owner = [location(0, 0), location(6, 6), location(10, 10)]
        let dog = [location(2, 4), location(3, -11, accuracy: 2), location(4, 2), location(9, 26)]
        let result = CollarRoute.constrained(dog, owner: owner, leash: 3)
        #expect(result.adjusted == 2)
        #expect(result.points[0] == dog[0])
        #expect(result.points[2] == dog[2])
        for p in result.points {
            #expect(CollarRoute.distance(p, location(p.timestampOffsetSeconds, p.timestampOffsetSeconds)) <= 3.001)
        }
        #expect(CollarRoute.constrained(dog, owner: owner, leash: 0).points == dog)
        #expect(CollarRoute.constrained(dog, owner: owner, leash: 15).adjusted == 1)
    }

    @Test("不跨停录、定位跳变、失效或低精度锚点拉动项圈")
    func ignoreBrokenOwnerRoute() {
        let dog = [location(3, 30)]
        for anchors in [[], [location(0, 0)], [location(0, 0), location(12, 12)],
                        [location(3, 1, accuracy: 40)], [location(0, 0), location(5, 60)],
                        [location(3, .nan)], [location(3, 2, accuracy: .nan)]] {
            #expect(CollarRoute.constrained(dog, owner: anchors, leash: 3).points == dog)
        }
    }

    @Test("延迟开录及项圈先到均使用相同的主人时间轴，保留原始里程")
    func collarClockAlignment() {
        let sample = CollarTrackPoint(dtSec: 2, latE7: 220002000, lonE7: 1140000000,
            speedCmps: 100, hdopX10: 6, activityState: .sniffWalk, stepDelta: 3, flags: 1)
        let payload = CollarSessionPayload(sessionId: 32, startUnixTs: 1000, durationSec: 5,
            fusedDistanceMeters: 8, restSec: 0, walkSec: 5, trotSec: 0, sprintSec: 0,
            sprintCount: 0, maxSpeedCmps: 100, points: [sample])
        let start = payload.startDate.addingTimeInterval(-20)
        let owner = [location(20, 0), location(24, 4)]
        let direct = payload.correctedRoute(owner: owner, ownerStart: start, leash: 3)
        let offline = payload.correctedRoute(owner: [], ownerStart: payload.startDate, leash: 3)
        let aligned = CollarRoute.aligned(offline.points, collarStart: payload.startDate, ownerStart: start)
        let later = CollarRoute.constrained(aligned, owner: owner, leash: 3)
        #expect(direct.adjusted == 1)
        #expect(direct.points.first?.timestampOffsetSeconds == 22)
        #expect(direct.points == later.points)
        #expect(payload.toActivityMetrics().fusedDistanceMeters == 8)
    }

    @Test("手表与项圈先后顺序互换，30 分钟对 60 分钟仍归并，隔离其他狗和其他会话")
    func reversedImport() throws {
        let dog = UUID(), id = UUID(), timestamp: UInt32 = 1765900800
        let start = Date(timeIntervalSince1970: Double(timestamp))
        var watch = WalkRecordDTO(startDate: start, endDate: start.addingTimeInterval(1800),
            activeSeconds: 1800, distanceMeters: 1000, source: .watch, dogIDs: [dog])
        var offline = CollarWalkCandidate(id: id, startDate: start, endDate: start.addingTimeInterval(3600),
                                          dogIDs: [dog], collarSessionID: 100)
        let payload = CollarSessionPayload(sessionId: 100, startUnixTs: timestamp, durationSec: 3600,
            fusedDistanceMeters: 1000, restSec: 3000, walkSec: 600, trotSec: 0, sprintSec: 0,
            sprintCount: 0, maxSpeedCmps: 200, points: [])
        let existing = CollarWalkCandidate(id: watch.id, startDate: start, endDate: watch.endDate, dogIDs: [dog])
        #expect(CollarWalkMatcher.match(session: payload, candidates: [existing], boundDogID: dog) ==
            .attachToExisting(walkID: watch.id))
        #expect(CollarWalkMatcher.standaloneTarget(walk: watch, candidates: [offline]) == id)
        watch.watchCollarDevice = "fixture"
        #expect(CollarWalkMatcher.standaloneTarget(walk: watch, candidates: [offline]) == nil)
        offline.collarSessionID = WatchCollarLink.sessionID(watch.id)
        let restored = try JSONDecoder().decode(WalkRecordDTO.self, from: JSONEncoder().encode(watch))
        #expect(restored.watchCollarDevice == "fixture")
        #expect(restored.collarSessionID == nil)
        #expect(CollarWalkMatcher.standaloneTarget(walk: restored, candidates: [offline]) == id)
        offline.dogIDs = [UUID()]
        #expect(CollarWalkMatcher.standaloneTarget(walk: restored, candidates: [offline]) == nil)
    }

    @Test("无定位项圈也能同步步数和距离，甩动不计步，旧记录不伪造零步")
    func indoorActivity() throws {
        let frame = Data([42,0,0,0, 44,1,0,0])
        #expect(CollarProtocol.steps(frame, for: 42) == 300)
        #expect(CollarProtocol.steps(frame, for: 41) == nil)
        #expect(CollarProtocol.steps(frame.prefix(7), for: 42) == nil)
        let points = [CollarActivityState.sniffWalk, .trot, .rest, .playScratch].enumerated().map { i, state in
            CollarTrackPoint(dtSec: UInt16(i), latE7: 0, lonE7: 0, speedCmps: 0, hdopX10: 255,
                             activityState: state, stepDelta: 2, flags: 0)
        }
        let payload = CollarSessionPayload(sessionId: 42, startUnixTs: 1765900800, durationSec: 4,
            fusedDistanceMeters: 2, restSec: 1, walkSec: 2, trotSec: 1, sprintSec: 0,
            sprintCount: 0, maxSpeedCmps: 140, points: points)
        let decoded = try CollarSessionPayload.decode(payload.encode())
        #expect(decoded.toRoutePoints().isEmpty)
        var metrics = decoded.toActivityMetrics()
        #expect(metrics.estimatedSteps == 4)
        #expect(metrics.motionOnly == true)
        #expect(metrics.fusedDistanceMeters == 2)
        let saved = try JSONEncoder().encode(metrics)
        #expect(try JSONDecoder().decode(DogCollarActivityMetrics.self, from: saved) == metrics)
        metrics.estimatedSteps = nil
        metrics.motionOnly = nil
        let old = try JSONEncoder().encode(metrics)
        #expect(try JSONDecoder().decode(DogCollarActivityMetrics.self, from: old).estimatedSteps == nil)
    }
    @Test("只有确认收到 GPS 报文才提示搜星，断电后优先报告保护状态")
    func gpsDiagnostics() {
        #expect(CollarGPSDiagnostic(rawValue: 1)?.label(fix: .searching) == "检测中")
        #expect(CollarGPSDiagnostic(rawValue: 2)?.label(fix: .searching) == "搜星中")
        #expect(CollarGPSDiagnostic(rawValue: 3)?.label(fix: .off) == "GPS 休眠")
        #expect(CollarGPSDiagnostic(rawValue: 5)?.label(fix: .off) == "供电未就绪")
        #expect(CollarGPSDiagnostic(rawValue: 8)?.label(fix: .fix3D) == "供电异常")
        #expect(CollarGPSDiagnostic(rawValue: 9)?.label(fix: .off) == "GPS 已暂停")
        #expect(CollarGPSFix.searching.displayName != "搜星中")
    }

    private func hexString(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    @Test("CRC16-CCITT-FALSE 与 IEEE CRC32 标准测试向量精确匹配")
    func crcGoldenVectors() {
        let input = Data("123456789".utf8)
        #expect(CollarCRC.crc16CCITTFalse(input) == 0x29B1)
        #expect(CollarCRC.crc32IEEE(input) == 0xCBF4_3926)
        #expect(CollarCRC.crc16CCITTFalse(Data()) == 0xFFFF)
        #expect(CollarCRC.crc32IEEE(Data()) == 0x0000_0000)
    }

    @Test("GATT UUID 常量与广播 Manufacturer Data (0xFFFF) 编解码")
    func uuidAndManufacturerData() {
        #expect(CollarProtocol.serviceUUIDString == "D06A0001-4B7A-4D57-9C31-7A6F5E8B0001")
        #expect(CollarProtocol.ctrlUUIDString == "D06A0002-4B7A-4D57-9C31-7A6F5E8B0001")
        #expect(CollarProtocol.statusUUIDString == "D06A0003-4B7A-4D57-9C31-7A6F5E8B0001")
        #expect(CollarProtocol.dataStreamUUIDString == "D06A0004-4B7A-4D57-9C31-7A6F5E8B0001")

        let info = CollarAdvertisedInfo(mode: .walking, batteryPct: 86, unsyncedSessionCount: 3)
        let raw = info.encode()
        #expect(raw == Data([0xFF, 0xFF, 0x01, 0x01, 86, 3]))
        #expect(CollarAdvertisedInfo.parse(manufacturerData: raw) == info)

        // Wrong company ID or version or truncated -> nil
        #expect(CollarAdvertisedInfo.parse(manufacturerData: Data([0x4C, 0x00, 0x01, 0x00, 80, 0])) == nil)
        #expect(CollarAdvertisedInfo.parse(manufacturerData: Data([0xFF, 0xFF, 0x02, 0x00, 80, 0])) == nil)
        #expect(CollarAdvertisedInfo.parse(manufacturerData: Data([0xFF, 0xFF, 0x01])) == nil)
    }

    @Test("CTRL 全部 8 条控制指令 (0x01–0x08) 小端序编解码与字节长度")
    func ctrlAllEightOpcodes() throws {
        let commands: [(CollarCtrlCommand, Int)] = [
            (.syncTime(unixTs: 1_765_900_800), 5),
            (.startWalk(unixTs: 1_765_900_800, sessionId: 1_765_900_800, approxLatE7: 225_144_100, approxLonE7: 1_139_466_210), 17),
            (.stopWalk(sessionId: 1_765_900_800), 5),
            (.reqSessionList, 1),
            (.pullSession(sessionId: 1_765_900_800, offsetBytes: 320), 9),
            (.ackSession(sessionId: 1_765_900_800), 5),
            (.beepFind(durationSec: 5), 2),
            (.setConfig(walkStrideCm: 38, runStrideCm: 72, autoScreenOffSec: 15), 6)
        ]

        for (cmd, expectedLen) in commands {
            let encoded = cmd.encode()
            #expect(encoded.count == expectedLen)
            #expect(encoded[0] == cmd.opcode)
            let decoded = try CollarCtrlCommand.decode(encoded)
            #expect(decoded == cmd)
        }

        // Verify negative coordinate sign-extension in START_WALK (southern/western hemisphere)
        let southWest = CollarCtrlCommand.startWalk(unixTs: 1000, sessionId: 2000, approxLatE7: -338_688_200, approxLonE7: -1_512_092_900)
        #expect(try CollarCtrlCommand.decode(southWest.encode()) == southWest)

        // Verify BEEP_FIND clamping to 1..10
        #expect(CollarCtrlCommand.beepFind(durationSec: 0).encode() == Data([0x07, 1]))
        #expect(CollarCtrlCommand.beepFind(durationSec: 25).encode() == Data([0x07, 10]))

        // Verify SET_CONFIG little-endian layout (38 = 0x0026, 72 = 0x0048, 15 = 0x0F)
        let cfgBytes = CollarCtrlCommand.setConfig(walkStrideCm: 38, runStrideCm: 72, autoScreenOffSec: 15).encode()
        #expect(cfgBytes == Data([0x08, 0x26, 0x00, 0x48, 0x00, 0x0F]))
    }

    @Test("STATUS 固定 32 字节黄金向量编解码精确匹配")
    func statusPacketGoldenVector() throws {
        let packet = CollarStatusPacket(
            protocolVersion: 0x01,
            mode: .walking,
            batteryPct: 87,
            gpsFix: .fix3D,
            satellites: 11,
            hdopX10: 12,
            activityState: .sprint,
            unsyncedCount: 2,
            sessionId: 1_765_900_800,
            elapsedSec: 1122,
            fusedDistanceMeters: 2450,
            latE7: 225_144_100,
            lonE7: 1_139_466_210,
            speedCmps: 320,
            sprintCount: 5
        )

        let encoded = packet.encode()
        #expect(encoded.count == 32)
        let hex = hexString(encoded)
        print("GOLDEN_STATUS_32B_HEX=\(hex)")

        // Exact byte-by-byte verification against protocol v1 specification:
        // [0]=01 [1]=01 [2]=57 [3]=03 [4]=0B [5]=0C [6]=03 [7]=02
        // sessionId = 1765900800 = 0x69418200 -> 00 82 41 69
        // elapsedSec = 1122 = 0x00000462 -> 62 04 00 00
        // fusedDistanceMeters = 2450 = 0x00000992 -> 92 09 00 00
        // latE7 = 225144100 = 0x0D6B6D24 -> 24 6D 6B 0D
        // lonE7 = 1139466210 = 0x43EADFE2 -> E2 DF EA 43
        // speedCmps = 320 = 0x0140 -> 40 01
        // sprintCount = 5 = 0x0005 -> 05 00
        let expectedHex = "010157030B0C0302008241696204000092090000246D6B0DE2DFEA4340010500"
        #expect(hex == expectedHex)

        let decoded = try CollarStatusPacket.decode(encoded)
        #expect(decoded == packet)
        var preview = decoded
        preview.mode = .charging
        preview.satellites = 6
        #expect(preview.recordingLabel(expected: nil, diagnostic: .receiving) == "GPS 预热中 · 未开遛")
        #expect(preview.recordingLabel(expected: packet.sessionId, diagnostic: .receiving) == "项圈未确认记录")
        #expect(decoded.recordingLabel(expected: 123, diagnostic: .receiving) == "正在记录其他行程")
        #expect(decoded.recordingLabel(expected: packet.sessionId, diagnostic: .receiving) == "项圈定位记录中")
        preview.mode = .walking
        preview.gpsFix = .off
        #expect(preview.recordingLabel(expected: packet.sessionId, diagnostic: .externalPower) == "仅记录运动 · 供电未就绪")
        #expect(preview.recordingLabel(expected: packet.sessionId, diagnostic: .lowBattery) == "仅记录运动 · 电量低")
        #expect(decoded.recordingLabel(expected: packet.sessionId, diagnostic: .railError) == "仅记录运动 · 供电异常")
        #expect(preview.recordingLabel(expected: packet.sessionId, diagnostic: .probing) == "记录中 · 检测 GPS")
        #expect(preview.recordingLabel(expected: packet.sessionId, diagnostic: nil) == "仅记录运动")
        #expect(decoded.speedMPS == 3.2)
        #expect(decoded.hdop == 1.2)
        #expect(decoded.coordinate != nil)
        #expect(abs((decoded.coordinate?.latitude ?? 0) - 22.51441) < 1e-7)
        #expect(abs((decoded.coordinate?.longitude ?? 0) - 113.946621) < 1e-7)

        // Truncated packet must fail
        #expect(throws: CollarProtocolError.invalidLength(expected: 32, actual: 31)) {
            _ = try CollarStatusPacket.decode(encoded.prefix(31))
        }
    }

    @Test("DWCK 2 点离线会话黄金向量往返、WGS-84 过滤与 CRC32 损坏拦截")
    func dwckSessionGoldenVectorAndCorruption() throws {
        let session = CollarSessionPayload(
            version: 0x01,
            flags: 0x00,
            reserved: 0x0000,
            sessionId: 1_765_900_800,
            startUnixTs: 1_765_900_800,
            durationSec: 120,
            fusedDistanceMeters: 260,
            restSec: 10,
            walkSec: 60,
            trotSec: 35,
            sprintSec: 15,
            sprintCount: 2,
            maxSpeedCmps: 410,
            points: [
                CollarTrackPoint(
                    dtSec: 0,
                    latE7: 225_140_000,
                    lonE7: 1_139_460_000,
                    speedCmps: 120,
                    hdopX10: 12,
                    activityState: .sniffWalk,
                    stepDelta: 2,
                    flags: 1
                ),
                CollarTrackPoint(
                    dtSec: 60,
                    latE7: 225_150_000,
                    lonE7: 1_139_470_000,
                    speedCmps: 380,
                    hdopX10: 11,
                    activityState: .sprint,
                    stepDelta: 45,
                    flags: 5
                )
            ]
        )

        let encoded = session.encode()
        // 36B header + 2B count + 2*16B points + 4B CRC32 = 74B
        #expect(encoded.count == 74)
        let hex = hexString(encoded)
        print("GOLDEN_DWCK_HEX=\(hex)")

        let expectedDWCKHex = "4457434B01000000008241690082416978000000040100000A003C0023000F0002009A0102000000205D6B0DA0C7EA4378000C0102013C0030846B0DB0EEEA437C010B032D05537A1E16"
        #expect(hex == expectedDWCKHex)

        let decoded = try CollarSessionPayload.decode(encoded)
        #expect(decoded == session)

        let routePoints = decoded.toRoutePoints()
        #expect(routePoints.count == 2)
        #expect(routePoints[0].timestampOffsetSeconds == 0)
        #expect(abs(routePoints[0].latitude - 22.5140) < 1e-7)
        #expect(abs(routePoints[0].longitude - 113.9460) < 1e-7)
        #expect(routePoints[1].timestampOffsetSeconds == 60)
        #expect(decoded.points[1].isSprintPeak == true)

        let metrics = decoded.toActivityMetrics(collarDeviceName: "DogWalk-Collar-A3F9")
        #expect(metrics.fusedDistanceMeters == 260)
        #expect(metrics.restSeconds == 10)
        #expect(metrics.walkSeconds == 60)
        #expect(metrics.trotSeconds == 35)
        #expect(metrics.sprintSeconds == 15)
        #expect(metrics.sprintCount == 2)
        #expect(abs(metrics.maxSpeedMPS - 4.1) < 1e-9)
        #expect(metrics.collarDeviceName == "DogWalk-Collar-A3F9")

        // Verify IMU-only points (hasValidGPS == false) are filtered out of toRoutePoints()
        var withIMUPoint = session
        withIMUPoint.points.append(CollarTrackPoint(
            dtSec: 90,
            latE7: 0,
            lonE7: 0,
            speedCmps: 150,
            hdopX10: 255,
            activityState: .trot,
            stepDelta: 20,
            flags: 0 // bit0 = 0 -> no GPS
        ))
        let decodedWithIMU = try CollarSessionPayload.decode(withIMUPoint.encode())
        #expect(decodedWithIMU.points.count == 3)
        #expect(decodedWithIMU.toRoutePoints().count == 2)

        // Flip 1 bit in body -> CRC32 must reject
        var corrupted = encoded
        corrupted[20] ^= 0x01
        do {
            _ = try CollarSessionPayload.decode(corrupted)
            Issue.record("预期损坏的 DWCK 包触发 CRC32 校验错误")
        } catch let error as CollarProtocolError {
            if case .invalidCRC32 = error {
                // expected
            } else {
                Issue.record("预期 invalidCRC32，实际收到 \(error)")
            }
        }
    }

    @Test("DATA_STREAM 多分片乱序重组、会话列表解析、回执帧与损坏 CRC16 拦截")
    func dataStreamAssemblyAndCRC16Rejection() throws {
        var assembler = CollarDataStreamAssembler()

        // 1. Session List (0x10) split across 2 frames (chunk size 30 -> 49B total = 2 frames)
        let summaries = [
            CollarSessionSummary(
                sessionId: 1_765_900_800,
                startUnixTs: 1_765_900_800,
                durationSec: 1200,
                fusedDistanceMeters: 2800,
                pointCount: 240,
                sprintCount: 6,
                maxSpeedCmps: 590,
                flags: 0x02 // unsynced, hasGPS
            ),
            CollarSessionSummary(
                sessionId: 1_765_800_000,
                startUnixTs: 1_765_800_000,
                durationSec: 900,
                fusedDistanceMeters: 1500,
                pointCount: 180,
                sprintCount: 2,
                maxSpeedCmps: 420,
                flags: 0x03 // synced, hasGPS
            )
        ]
        let listRaw = CollarSessionSummary.encodeList(summaries)
        #expect(listRaw.count == 1 + 2 * 24)
        let listFrames = CollarDataStreamFrame.encodeFrames(
            frameType: .sessionList,
            sessionId: 0,
            payload: listRaw,
            maxChunkSize: 30
        )
        #expect(listFrames.count == 2)

        // Deliver out of order: frame 1 first, then frame 0
        let ev1 = try assembler.ingest(listFrames[1])
        #expect(ev1 == .progress(frameType: .sessionList, sessionId: 0, receivedFrames: 1, totalFrames: 2))
        let ev2 = try assembler.ingest(listFrames[0])
        #expect(ev2 == .sessionList(summaries))

        // 2. Session Chunk (0x20) multi-frame out-of-order + corrupted frame injection
        let bigPoints: [CollarTrackPoint] = (0..<25).map { idx in
            let lat: Int32 = 225_140_000 + Int32(idx * 100)
            let lon: Int32 = 1_139_460_000 + Int32(idx * 120)
            return CollarTrackPoint(
                dtSec: UInt16(idx * 5),
                latE7: lat,
                lonE7: lon,
                speedCmps: 210,
                hdopX10: 11,
                activityState: .trot,
                stepDelta: 12,
                flags: 1
            )
        }
        let session = CollarSessionPayload(
            sessionId: 1_765_900_800,
            startUnixTs: 1_765_900_800,
            durationSec: 125,
            fusedDistanceMeters: 310,
            restSec: 5,
            walkSec: 40,
            trotSec: 60,
            sprintSec: 20,
            sprintCount: 3,
            maxSpeedCmps: 510,
            points: bigPoints
        )
        let sessionRaw = session.encode() // 36 + 2 + 25*16 + 4 = 442 B -> 3 frames of 160B
        let dataFrames = CollarDataStreamFrame.encodeFrames(
            frameType: .sessionChunk,
            sessionId: session.sessionId,
            payload: sessionRaw,
            maxChunkSize: 160
        )
        #expect(dataFrames.count == 3)

        // Feed frame 2 first
        let p1 = try assembler.ingest(dataFrames[2])
        #expect(p1 == .progress(frameType: .sessionChunk, sessionId: session.sessionId, receivedFrames: 1, totalFrames: 3))

        // Corrupt frame 1 and verify it throws invalidCRC16 WITHOUT breaking assembly
        var badFrame1 = dataFrames[1]
        badFrame1[12] ^= 0xFF
        do {
            _ = try assembler.ingest(badFrame1)
            Issue.record("预期损坏的 DATA_STREAM 帧被 CRC16 拦截")
        } catch let err as CollarProtocolError {
            if case .invalidCRC16 = err {
                // expected
            } else {
                Issue.record("预期 invalidCRC16，实际收到 \(err)")
            }
        }

        // Now deliver valid frame 0 and valid frame 1 (plus duplicate frame 0 first)
        _ = try assembler.ingest(dataFrames[0])
        let dupProgress = try assembler.ingest(dataFrames[0])
        #expect(dupProgress == .progress(frameType: .sessionChunk, sessionId: session.sessionId, receivedFrames: 2, totalFrames: 3))

        let assembledEvent = try assembler.ingest(dataFrames[1])
        if case let .sessionData(sid, payloadData) = assembledEvent {
            #expect(sid == session.sessionId)
            #expect(try CollarSessionPayload.decode(payloadData) == session)
        } else {
            Issue.record("预期重组完成输出 .sessionData，实际为 \(assembledEvent)")
        }

        // 3. Transfer Result (0x21)
        let resultPayload = CollarTransferResult(statusCode: .ackOK, totalBytes: UInt32(sessionRaw.count)).encode()
        let resultFrame = CollarDataStreamFrame.encodeFrames(
            frameType: .transferResult,
            sessionId: session.sessionId,
            payload: resultPayload
        )[0]
        let resEvent = try assembler.ingest(resultFrame)
        #expect(resEvent == .transferResult(
            sessionId: session.sessionId,
            result: CollarTransferResult(statusCode: .ackOK, totalBytes: UInt32(sessionRaw.count))
        ))
    }

    @Test("CollarWalkMatcher：重叠归并、起止 5 分钟容差、多狗隔离、sessionId 去重与独立记录创建")
    func collarWalkMatcherRules() {
        let dogA = UUID()
        let dogB = UUID()
        let t0: UInt32 = 1_765_900_800 // 08:00:00
        let baseDate = Date(timeIntervalSince1970: TimeInterval(t0))

        let session = CollarSessionPayload(
            sessionId: t0,
            startUnixTs: t0,
            durationSec: 1200, // 20 min: 08:00 - 08:20
            fusedDistanceMeters: 2400,
            restSec: 60,
            walkSec: 600,
            trotSec: 420,
            sprintSec: 120,
            sprintCount: 4,
            maxSpeedCmps: 550,
            points: []
        )

        // 1. Already synced deduplication takes priority across any walk
        let syncedWalkID = UUID()
        let alreadySyncedDecision = CollarWalkMatcher.match(
            session: session,
            candidates: [
                CollarWalkCandidate(
                    id: syncedWalkID,
                    startDate: baseDate,
                    endDate: baseDate.addingTimeInterval(1200),
                    dogIDs: [dogA],
                    collarSessionID: t0
                )
            ],
            boundDogID: dogA
        )
        #expect(alreadySyncedDecision == .alreadySynced(existingWalkID: syncedWalkID))

        // 2. Overlap >= 40% for bound dog attaches to existing Watch/Phone walk
        let watchWalkID = UUID()
        let otherDogWalkID = UUID()
        let overlapDecision = CollarWalkMatcher.match(
            session: session,
            candidates: [
                // Exact same time but belongs to Dog B -> must NOT match Dog A's collar
                CollarWalkCandidate(
                    id: otherDogWalkID,
                    startDate: baseDate,
                    endDate: baseDate.addingTimeInterval(1200),
                    dogIDs: [dogB]
                ),
                // Overlaps 10 min out of 20 min (50% >= 40%) for Dog A -> MUST match
                CollarWalkCandidate(
                    id: watchWalkID,
                    startDate: baseDate.addingTimeInterval(600),
                    endDate: baseDate.addingTimeInterval(1800),
                    dogIDs: [dogA]
                )
            ],
            boundDogID: dogA
        )
        #expect(overlapDecision == .attachToExisting(walkID: watchWalkID))

        // 3. Short walk shifted within 5 min start & end tolerance (overlap < 40% yet startDiff & endDiff <= 300s)
        let shortSession = CollarSessionPayload(
            sessionId: t0 + 10,
            startUnixTs: t0,
            durationSec: 300, // 5 min: 08:00 - 08:05
            fusedDistanceMeters: 500,
            restSec: 0,
            walkSec: 200,
            trotSec: 80,
            sprintSec: 20,
            sprintCount: 1,
            maxSpeedCmps: 400,
            points: []
        )
        let shiftedWalkID = UUID()
        let boundaryDecision = CollarWalkMatcher.match(
            session: shortSession,
            candidates: [
                // 08:04 - 08:09 (1 min overlap = 20% < 40%, but startDiff = 4m <= 5m, endDiff = 4m <= 5m)
                CollarWalkCandidate(
                    id: shiftedWalkID,
                    startDate: baseDate.addingTimeInterval(240),
                    endDate: baseDate.addingTimeInterval(540),
                    dogIDs: [dogA]
                )
            ],
            boundDogID: dogA
        )
        #expect(boundaryDecision == .attachToExisting(walkID: shiftedWalkID))

        // 4. Unrelated walk > 30 min away -> createStandaloneWalk
        let standaloneDecision = CollarWalkMatcher.match(
            session: session,
            candidates: [
                CollarWalkCandidate(
                    id: UUID(),
                    startDate: baseDate.addingTimeInterval(3600),
                    endDate: baseDate.addingTimeInterval(4800),
                    dogIDs: [dogA]
                )
            ],
            boundDogID: dogA
        )
        #expect(standaloneDecision == .createStandaloneWalk)
    }

    @Test("WalkRecordDTO 与 WalkSource.collar 向后兼容旧版 JSON 解码与双轨往返")
    func walkRecordDTOBackwardCompatibility() throws {
        let encoder = DogWalkJSON.makeEncoder(prettyPrinted: false)
        let decoder = DogWalkJSON.makeDecoder()

        // Legacy JSON missing all 4 new optional collar fields
        let walkID = UUID()
        let legacyJSON = """
        {
          "schemaVersion": "1.0",
          "id": "\(walkID.uuidString)",
          "startDate": "2026-12-16T08:00:00Z",
          "endDate": "2026-12-16T08:20:00Z",
          "activeSeconds": 1200,
          "distanceMeters": 1300,
          "source": "watch",
          "walkerName": "我",
          "dogIDs": [],
          "events": [],
          "points": [],
          "updatedAt": "2026-12-16T08:20:00Z"
        }
        """
        let decodedLegacy = try decoder.decode(WalkRecordDTO.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.id == walkID)
        #expect(decodedLegacy.dogPoints == nil)
        #expect(decodedLegacy.dogDistanceMeters == nil)
        #expect(decodedLegacy.dogActivity == nil)
        #expect(decodedLegacy.collarSessionID == nil)

        // New dual-track record + .collar source round-trip
        #expect(WalkSource.collar.rawValue == "collar")
        #expect(WalkSource.collar.displayName == "项圈离线")

        let metrics = DogCollarActivityMetrics(
            fusedDistanceMeters: 2860,
            restSeconds: 120,
            walkSeconds: 540,
            trotSeconds: 450,
            sprintSeconds: 210,
            sprintCount: 6,
            maxSpeedMPS: 6.2,
            collarDeviceName: "DogWalk-Collar-A3F9"
        )
        let dualWalk = WalkRecordDTO(
            startDate: Date(timeIntervalSince1970: 1_765_900_800),
            endDate: Date(timeIntervalSince1970: 1_765_902_000),
            activeSeconds: 1200,
            distanceMeters: 1400,
            source: .collar,
            updatedAt: Date(timeIntervalSince1970: 1_765_902_000),
            dogPoints: [RoutePoint(timestampOffsetSeconds: 0, latitude: 22.514, longitude: 113.946)],
            dogDistanceMeters: 2860,
            dogActivity: metrics,
            collarSessionID: 1_765_900_800
        )
        let encodedDual = try encoder.encode(dualWalk)
        let decodedDual = try decoder.decode(WalkRecordDTO.self, from: encodedDual)
        #expect(decodedDual == dualWalk)
    }
}

extension CollarProtocolTests {
    @Test func driftAtEndOfLeashedWalkDoesNotCreateAFalseFinish() throws {
        let owner = [location(17, 1), location(21, 4), location(39.6, 4), location(45, 5)]
        let dog = [location(17, 0), location(21, 6), location(22, 48), location(27, 59)]
        let clean = CollarRoute.displayPoints(dog, owner: owner, leash: 3)
        #expect(clean == Array(dog.prefix(2)))
        #expect(CollarRoute.displayPoints(dog, owner: owner, leash: 0) == dog)
        #expect(CollarRoute.displayPoints(dog, owner: [], leash: 3) == dog)
        let nearby = [location(23, 9)]
        #expect(CollarRoute.displayPoints(nearby, owner: owner, leash: 3) == nearby)
        var metrics = DogCollarActivityMetrics(fusedDistanceMeters: 43, restSeconds: 0, walkSeconds: 43,
            trotSeconds: 0, sprintSeconds: 0, sprintCount: 0, maxSpeedMPS: 2)
        metrics.gaitSamples = Data(repeating: 1, count: 43)
        metrics.collarOffsetSeconds = 10
        let playback = try #require(CollarTimeline(metrics: metrics, dog: clean, owner: owner))
        #expect(playback.secondsWithoutFinalPosition == 32)
        #expect(playback.frames.last?.state == .sniffWalk)
        #expect(playback.frames.last?.position == nil)
        #expect(metrics.fusedDistanceMeters == 43)
        let interrupted = clean + [location(29, 10), location(31, 16)]
        #expect(FootprintMap.segments(interrupted, speedLimit: 18, gapSeconds: 6).count == 2)
    }

    @Test("项圈留在家中时，伸缩绳修正不会把家中定位拉到主人河边路线")
    func leashDoesNotTeleportLeftBehindCollar() {
        // Owner walks 0m -> 300m -> 0m over 60 seconds (5m per step).
        let owner = (0...60).map { t -> RoutePoint in
            let progress = t <= 30 ? Double(t) : Double(60 - t)
            return location(Double(t), progress * 10.0)
        }
        // Collar stays stationary at home (0m..4m jitter) the whole time.
        let homeCollar = (0...60).map { t in
            location(Double(t), Double(t % 3), accuracy: 8)
        }
        let result = CollarRoute.constrained(homeCollar, owner: owner, leash: 3)
        #expect(result.adjusted == 0)
        #expect(result.points == homeCollar)

        // Single huge 120m GPS glitch during an otherwise normal leashed walk must not be pulled either.
        let walkOwner = [location(0, 0), location(2, 2), location(4, 4), location(6, 6)]
        let glitchDog = [location(0, 1), location(2, 12, accuracy: 8), location(4, 150, accuracy: 8), location(6, 7)]
        let glitchResult = CollarRoute.constrained(glitchDog, owner: walkOwner, leash: 3)
        #expect(glitchResult.adjusted == 1)
        #expect(glitchResult.points[2] == glitchDog[2])
    }

    @Test("项圈未带出门检测：在家静止含室内定位/无定位均拦截，正常随行与推车不误杀")
    func leftBehindAndStationaryDetection() {
        let startTs: UInt32 = 1_765_900_800
        let ownerStart = Date(timeIntervalSince1970: Double(startTs))

        // Owner walks 600m out-and-back over 10 minutes (every 10s).
        let ownerRoute = (0...60).map { step -> RoutePoint in
            let dist = step <= 30 ? Double(step) * 10.0 : Double(60 - step) * 10.0
            return location(Double(step * 10), dist, accuracy: 6)
        }

        // Case 1: Collar left at home with indoor GPS fixes (pinned near 0m) + 99% rest.
        let homeGPSPoints = (1...60).map { step -> CollarTrackPoint in
            let latE7 = Int32(((22.0 + Double(step % 3) / 111195.0) * 10_000_000.0).rounded())
            return CollarTrackPoint(
                dtSec: UInt16(step * 10), latE7: latE7, lonE7: 1_140_000_000,
                speedCmps: 0, hdopX10: 16, activityState: step == 12 ? .trot : .rest,
                stepDelta: step == 12 ? 3 : 0, flags: 1
            )
        }
        let homeGPSPayload = CollarSessionPayload(
            sessionId: 101, startUnixTs: startTs, durationSec: 600, fusedDistanceMeters: 5,
            restSec: 590, walkSec: 5, trotSec: 5, sprintSec: 0, sprintCount: 0, maxSpeedCmps: 0,
            points: homeGPSPoints
        )
        #expect(CollarRoute.isLeftBehind(payload: homeGPSPayload, owner: ownerRoute, ownerStart: ownerStart, ownerDistance: 600))
        #expect(CollarRoute.isStationaryStandalone(payload: homeGPSPayload))

        // Case 2: Collar left at home indoors with ZERO GPS fixes and 99% rest.
        let homeNoGPSPayload = CollarSessionPayload(
            sessionId: 102, startUnixTs: startTs, durationSec: 1560, fusedDistanceMeters: 4,
            restSec: 1548, walkSec: 10, trotSec: 2, sprintSec: 0, sprintCount: 0, maxSpeedCmps: 0,
            points: []
        )
        #expect(CollarRoute.isLeftBehind(payload: homeNoGPSPayload, owner: ownerRoute, ownerStart: ownerStart, ownerDistance: 665))
        #expect(CollarRoute.isStationaryStandalone(payload: homeNoGPSPayload))

        // Case 3: Collar left at home, someone shakes/handles it at home (20% active) -> still caught by GPS separation!
        let handledAtHomePayload = CollarSessionPayload(
            sessionId: 103, startUnixTs: startTs, durationSec: 600, fusedDistanceMeters: 60,
            restSec: 480, walkSec: 100, trotSec: 20, sprintSec: 0, sprintCount: 0, maxSpeedCmps: 0,
            points: homeGPSPoints
        )
        #expect(CollarRoute.isLeftBehind(payload: handledAtHomePayload, owner: ownerRoute, ownerStart: ownerStart, ownerDistance: 600))

        // Case 4: Dog carried in stroller/backpack alongside owner (low gait, BUT GPS travels with owner) -> NOT left behind!
        let strollerPoints = (1...60).map { step -> CollarTrackPoint in
            let dist = step <= 30 ? Double(step) * 10.0 : Double(60 - step) * 10.0
            let latE7 = Int32(((22.0 + (dist + 1.5) / 111195.0) * 10_000_000.0).rounded())
            return CollarTrackPoint(
                dtSec: UInt16(step * 10), latE7: latE7, lonE7: 1_140_000_000,
                speedCmps: 100, hdopX10: 12, activityState: .rest, stepDelta: 0, flags: 1
            )
        }
        let strollerPayload = CollarSessionPayload(
            sessionId: 104, startUnixTs: startTs, durationSec: 600, fusedDistanceMeters: 10,
            restSec: 590, walkSec: 10, trotSec: 0, sprintSec: 0, sprintCount: 0, maxSpeedCmps: 100,
            points: strollerPoints
        )
        #expect(!CollarRoute.isLeftBehind(payload: strollerPayload, owner: ownerRoute, ownerStart: ownerStart, ownerDistance: 600))
        #expect(!CollarRoute.isStationaryStandalone(payload: strollerPayload))

        // Case 5: Real walk with IMU-only (no GPS) -> NOT left behind!
        let imuWalkPayload = CollarSessionPayload(
            sessionId: 105, startUnixTs: startTs, durationSec: 600, fusedDistanceMeters: 720,
            restSec: 100, walkSec: 400, trotSec: 100, sprintSec: 0, sprintCount: 0, maxSpeedCmps: 250,
            points: []
        )
        #expect(!CollarRoute.isLeftBehind(payload: imuWalkPayload, owner: ownerRoute, ownerStart: ownerStart, ownerDistance: 600))
        #expect(!CollarRoute.isStationaryStandalone(payload: imuWalkPayload))

        // Case 6: Legacy saved record whose home points were ALREADY leash-projected onto the owner route -> looksLeftBehind catches it!
        var legacyMetrics = DogCollarActivityMetrics(
            fusedDistanceMeters: 8, restSeconds: 1550, walkSeconds: 10, trotSeconds: 2,
            sprintSeconds: 0, sprintCount: 0, maxSpeedMPS: 0
        )
        legacyMetrics.leashMeters = 3
        legacyMetrics.leashCorrections = 55
        let projectedDogRoute = ownerRoute.map { p in
            location(p.timestampOffsetSeconds, (p.latitude - 22.0) * 111195.0 - 3.0, accuracy: 8)
        }
        #expect(CollarRoute.looksLeftBehind(
            dogPoints: projectedDogRoute, activity: legacyMetrics, dogDistanceMeters: 8,
            owner: ownerRoute, ownerDistance: 665, durationSeconds: 1567
        ))

        // Case 7: Real saved leashed walk (active dog with leash corrections) -> looksLeftBehind is false!
        var realLeashedMetrics = DogCollarActivityMetrics(
            fusedDistanceMeters: 780, restSeconds: 120, walkSeconds: 900, trotSeconds: 450,
            sprintSeconds: 90, sprintCount: 3, maxSpeedMPS: 4.5
        )
        realLeashedMetrics.leashMeters = 3
        realLeashedMetrics.leashCorrections = 40
        #expect(!CollarRoute.looksLeftBehind(
            dogPoints: projectedDogRoute, activity: realLeashedMetrics, dogDistanceMeters: 780,
            owner: ownerRoute, ownerDistance: 665, durationSeconds: 1567
        ))
    }
}

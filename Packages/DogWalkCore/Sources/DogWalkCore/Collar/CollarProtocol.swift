import Foundation

// MARK: - Protocol Constants & Enums

public enum CollarProtocol {
    public static let serviceUUIDString = "D06A0001-4B7A-4D57-9C31-7A6F5E8B0001"
    public static let ctrlUUIDString = "D06A0002-4B7A-4D57-9C31-7A6F5E8B0001"
    public static let statusUUIDString = "D06A0003-4B7A-4D57-9C31-7A6F5E8B0001"
    public static let dataStreamUUIDString = "D06A0004-4B7A-4D57-9C31-7A6F5E8B0001"
    public static let gpsDiagnosticUUIDString = "D06A0005-4B7A-4D57-9C31-7A6F5E8B0001"
    public static let stepsUUIDString = "D06A0006-4B7A-4D57-9C31-7A6F5E8B0001"

    public static func steps(_ data: Data, for session: UInt32) -> Int? {
        guard data.count == 8, session != 0 else { return nil }
        var reader = BinaryReader(data)
        guard let id = try? reader.readUInt32LE(), id == session,
              let count = try? reader.readUInt32LE() else { return nil }
        return Int(count)
    }

    public static let deviceNamePrefix = "DogWalk-Collar-"
    public static let protocolVersion: UInt8 = 0x01
    public static let manufacturerCompanyID: UInt16 = 0xFFFF
    public static let manufacturerDataLength = 6

    public static let statusPacketLength = 32
    public static let dataStreamHeaderLength = 11
    public static let dataStreamCRCLength = 2
    public static let maxDataStreamPayloadLength = 160
    public static let sessionSummaryLength = 24
    public static let sessionHeaderLength = 36
    public static let trackPointLength = 16
    public static let transferResultLength = 5
    public static let dwckMagic: [UInt8] = [0x44, 0x57, 0x43, 0x4B] // "DWCK"
}

public enum CollarProtocolError: Error, Equatable, Sendable {
    case invalidLength(expected: Int, actual: Int)
    case truncatedData(minimumExpected: Int, actual: Int)
    case unsupportedVersion(UInt8)
    case invalidMagic
    case invalidOpcode(UInt8)
    case invalidEnumValue(field: String, rawValue: UInt8)
    case payloadTooLarge(Int)
    case invalidSequence(seq: UInt16, totalSeq: UInt16)
    case invalidCRC16(expected: UInt16, actual: UInt16)
    case invalidCRC32(expected: UInt32, actual: UInt32)
}

public enum CollarMode: UInt8, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case idle = 0
    case walking = 1
    case syncing = 2
    case charging = 3
    case savePending = 4

    public var displayName: String {
        switch self {
        case .idle: "待机"
        case .walking: "记录中"
        case .syncing: "同步中"
        case .charging: "充电中"
        case .savePending: "轨迹待保存"
        }
    }
}

// Optional single-byte characteristic. Older firmware sends only the 32-byte STATUS.
public enum CollarGPSDiagnostic: UInt8, Sendable {
    case idle = 0, probing, receiving, finished, noData, externalPower, lowBattery
    case batteryError, railError, interrupted, storageError

    public var message: String? {
        switch self {
        case .idle, .receiving: nil
        case .probing: "正在检测 GPS，等待有效数据。"
        case .finished: "GPS 已休眠，开始遛狗后会自动检查供电。"
        case .noData: "未收到有效 GPS 数据，请关机后检查连接。"
        case .externalPower: "GPS 供电未就绪。电池供电也能开遛，请查看电量和记录状态。"
        case .lowBattery: "电池电压低，请先充电。"
        case .batteryError: "电池读数异常，已暂停 GPS。"
        case .railError: "GPS 供电异常，已停止自动重试。请关机后检查线缆和 GPS 模块。"
        case .interrupted: "GPS 已暂停。使用 R13 时，请结束当前行程，让项圈开机待机并充电。电压稳定后，下次从手机开始新行程时可自动重试一次。"
        case .storageError: "无法写入启动记录，已暂停 GPS。"
        }
    }

    public func label(fix: CollarGPSFix) -> String {
        switch self {
        case .idle: "GPS 待机"
        case .probing: "检测中"
        case .receiving: fix.hasFix ? fix.displayName : "搜星中"
        case .finished: "GPS 休眠"
        case .noData: "无数据"
        case .externalPower: "供电未就绪"
        case .lowBattery: "电量低"
        case .batteryError, .railError: "供电异常"
        case .interrupted, .storageError: "GPS 已暂停"
        }
    }
}

public enum CollarGPSFix: UInt8, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case off = 0
    case searching = 1
    case fix2D = 2
    case fix3D = 3

    public var displayName: String {
        switch self {
        case .off: "GPS 待机"
        case .searching: "等待定位"
        case .fix2D: "2D 定位"
        case .fix3D: "3D 定位"
        }
    }

    public var hasFix: Bool {
        self == .fix2D || self == .fix3D
    }
}

extension CollarStatusPacket {
    public func recordingLabel(expected: UInt32?, diagnostic: CollarGPSDiagnostic?) -> String {
        if mode == .savePending { return "轨迹待保存" }
        if mode == .walking {
            if let expected, sessionId != expected { return "正在记录其他行程" }
            if let diagnostic {
                switch diagnostic {
                case .externalPower, .lowBattery, .batteryError, .railError, .interrupted, .storageError, .noData:
                    return "仅记录运动 · " + diagnostic.label(fix: gpsFix)
                default: break
                }
            }
            if gpsFix.hasFix { return "项圈定位记录中" }
            if gpsFix == .searching || diagnostic == .receiving { return "记录中 · 搜星中" }
            if diagnostic == .probing { return "记录中 · 检测 GPS" }
            return "仅记录运动"
        }
        if expected != nil { return "项圈未确认记录" }
        if gpsFix != .off || diagnostic == .probing || diagnostic == .receiving {
            return "GPS 预热中 · 未开遛"
        }
        return "已连接 · 待机"
    }
}

public enum CollarActivityState: UInt8, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case rest = 0
    case sniffWalk = 1
    case trot = 2
    case sprint = 3
    case playScratch = 4

    public var displayName: String {
        switch self {
        case .rest: "静止"
        case .sniffWalk: "步行"
        case .trot: "跑动"
        case .sprint: "冲刺"
        case .playScratch: "剧烈晃动"
        }
    }
}

public enum CollarFrameType: UInt8, Equatable, Hashable, Sendable {
    case sessionList = 0x10
    case sessionChunk = 0x20
    case transferResult = 0x21
}

public enum CollarTransferStatusCode: UInt8, Equatable, Hashable, Sendable {
    case eofOK = 0x00
    case notFound = 0x01
    case invalidOffset = 0x02
    case readError = 0x03
    case ackOK = 0x04

    public var displayName: String {
        switch self {
        case .eofOK: "传输完成"
        case .notFound: "会话不存在"
        case .invalidOffset: "断点偏移无效"
        case .readError: "读取失败"
        case .ackOK: "已确认同步"
        }
    }
}

// MARK: - CRC16-CCITT-FALSE & IEEE CRC32

public enum CollarCRC {
    private static let crc32Table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB8_8320 ^ (c >> 1)
                } else {
                    c >>= 1
                }
            }
            table[i] = c
        }
        return table
    }()

    /// CRC16-CCITT-FALSE: Poly 0x1021, Init 0xFFFF, RefIn false, RefOut false, XorOut 0x0000.
    /// Golden vector: ASCII "123456789" -> 0x29B1.
    public static func crc16CCITTFalse(_ data: Data) -> UInt16 {
        data.withUnsafeBytes { rawBuffer in
            var crc: UInt16 = 0xFFFF
            for byte in rawBuffer {
                crc ^= UInt16(byte) << 8
                for _ in 0..<8 {
                    if (crc & 0x8000) != 0 {
                        crc = (crc << 1) ^ 0x1021
                    } else {
                        crc <<= 1
                    }
                }
            }
            return crc
        }
    }

    /// CRC32 (IEEE 802.3): Poly 0xEDB88320 (reflected), Init 0xFFFFFFFF, XorOut 0xFFFFFFFF.
    /// Golden vector: ASCII "123456789" -> 0xCBF43926.
    public static func crc32IEEE(_ data: Data) -> UInt32 {
        let table = crc32Table
        return data.withUnsafeBytes { rawBuffer in
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in rawBuffer {
                let idx = Int((crc ^ UInt32(byte)) & 0xFF)
                crc = (crc >> 8) ^ table[idx]
            }
            return crc ^ 0xFFFF_FFFF
        }
    }
}

// MARK: - Little-Endian Binary Helpers

private struct BinaryReader {
    let bytes: [UInt8]
    private(set) var offset: Int = 0

    init(_ data: Data) {
        self.bytes = Array(data)
    }

    var remaining: Int { bytes.count - offset }

    mutating func readUInt8() throws -> UInt8 {
        guard offset + 1 <= bytes.count else {
            throw CollarProtocolError.truncatedData(minimumExpected: offset + 1, actual: bytes.count)
        }
        let v = bytes[offset]
        offset += 1
        return v
    }

    mutating func readUInt16LE() throws -> UInt16 {
        guard offset + 2 <= bytes.count else {
            throw CollarProtocolError.truncatedData(minimumExpected: offset + 2, actual: bytes.count)
        }
        let v = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        offset += 2
        return v
    }

    mutating func readUInt32LE() throws -> UInt32 {
        guard offset + 4 <= bytes.count else {
            throw CollarProtocolError.truncatedData(minimumExpected: offset + 4, actual: bytes.count)
        }
        let v = UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
        offset += 4
        return v
    }

    mutating func readInt32LE() throws -> Int32 {
        Int32(bitPattern: try readUInt32LE())
    }

    mutating func readBytes(_ count: Int) throws -> Data {
        guard count >= 0, offset + count <= bytes.count else {
            throw CollarProtocolError.truncatedData(minimumExpected: offset + max(0, count), actual: bytes.count)
        }
        let slice = Data(bytes[offset..<(offset + count)])
        offset += count
        return slice
    }
}

private struct BinaryWriter {
    var data: Data

    init(capacity: Int = 0) {
        self.data = Data()
        if capacity > 0 {
            self.data.reserveCapacity(capacity)
        }
    }

    mutating func writeUInt8(_ value: UInt8) {
        data.append(value)
    }

    mutating func writeUInt16LE(_ value: UInt16) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    mutating func writeUInt32LE(_ value: UInt32) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    mutating func writeInt32LE(_ value: Int32) {
        writeUInt32LE(UInt32(bitPattern: value))
    }

    mutating func writeBytes(_ bytes: [UInt8]) {
        data.append(contentsOf: bytes)
    }

    mutating func writeData(_ other: Data) {
        data.append(other)
    }
}

// MARK: - Advertising Manufacturer Specific Data (6B, Company ID 0xFFFF)

public struct CollarAdvertisedInfo: Equatable, Hashable, Sendable {
    public var protocolVersion: UInt8
    public var mode: CollarMode
    public var batteryPct: UInt8
    public var unsyncedSessionCount: UInt8

    public init(
        protocolVersion: UInt8 = CollarProtocol.protocolVersion,
        mode: CollarMode,
        batteryPct: UInt8,
        unsyncedSessionCount: UInt8
    ) {
        self.protocolVersion = protocolVersion
        self.mode = mode
        self.batteryPct = min(100, batteryPct)
        self.unsyncedSessionCount = unsyncedSessionCount
    }

    public static func parse(manufacturerData data: Data) -> CollarAdvertisedInfo? {
        guard data.count >= CollarProtocol.manufacturerDataLength else { return nil }
        var reader = BinaryReader(data)
        guard let companyID = try? reader.readUInt16LE(),
              companyID == CollarProtocol.manufacturerCompanyID,
              let version = try? reader.readUInt8(),
              version == CollarProtocol.protocolVersion,
              let modeRaw = try? reader.readUInt8(),
              let mode = CollarMode(rawValue: modeRaw),
              let battery = try? reader.readUInt8(),
              let unsynced = try? reader.readUInt8() else {
            return nil
        }
        return CollarAdvertisedInfo(
            protocolVersion: version,
            mode: mode,
            batteryPct: min(100, battery),
            unsyncedSessionCount: unsynced
        )
    }

    public func encode() -> Data {
        var writer = BinaryWriter(capacity: CollarProtocol.manufacturerDataLength)
        writer.writeUInt16LE(CollarProtocol.manufacturerCompanyID)
        writer.writeUInt8(protocolVersion)
        writer.writeUInt8(mode.rawValue)
        writer.writeUInt8(min(100, batteryPct))
        writer.writeUInt8(unsyncedSessionCount)
        return writer.data
    }
}

// MARK: - CTRL Commands (App -> Collar, Opcodes 0x01 - 0x08)

public enum CollarCtrlCommand: Equatable, Hashable, Sendable {
    /// 0x01 SYNC_TIME (5 B)
    case syncTime(unixTs: UInt32)
    /// 0x02 START_WALK (17 B)
    case startWalk(unixTs: UInt32, sessionId: UInt32, approxLatE7: Int32, approxLonE7: Int32)
    /// 0x03 STOP_WALK (5 B)
    case stopWalk(sessionId: UInt32)
    /// 0x04 REQ_SESSION_LIST (1 B)
    case reqSessionList
    /// 0x05 PULL_SESSION (9 B)
    case pullSession(sessionId: UInt32, offsetBytes: UInt32)
    /// 0x06 ACK_SESSION (5 B)
    case ackSession(sessionId: UInt32)
    /// 0x07 BEEP_FIND (2 B, durationSec 1..10)
    case beepFind(durationSec: UInt8)
    /// 0x08 SET_CONFIG (6 B)
    case setConfig(walkStrideCm: UInt16, runStrideCm: UInt16, autoScreenOffSec: UInt8)

    public static func startWalk(
        date: Date = .now,
        sessionId: UInt32,
        approxCoordinate: GeoCoordinate?
    ) -> CollarCtrlCommand {
        let unixTs = UInt32(max(0, Int64(date.timeIntervalSince1970)))
        let latE7: Int32
        let lonE7: Int32
        if let coord = approxCoordinate, coord.isValid {
            latE7 = Int32((coord.latitude * 10_000_000.0).rounded())
            lonE7 = Int32((coord.longitude * 10_000_000.0).rounded())
        } else {
            latE7 = 0
            lonE7 = 0
        }
        return .startWalk(unixTs: unixTs, sessionId: sessionId, approxLatE7: latE7, approxLonE7: lonE7)
    }

    public var opcode: UInt8 {
        switch self {
        case .syncTime: 0x01
        case .startWalk: 0x02
        case .stopWalk: 0x03
        case .reqSessionList: 0x04
        case .pullSession: 0x05
        case .ackSession: 0x06
        case .beepFind: 0x07
        case .setConfig: 0x08
        }
    }

    public func encode() -> Data {
        switch self {
        case .syncTime(let unixTs):
            var w = BinaryWriter(capacity: 5)
            w.writeUInt8(0x01)
            w.writeUInt32LE(unixTs)
            return w.data

        case .startWalk(let unixTs, let sessionId, let approxLatE7, let approxLonE7):
            var w = BinaryWriter(capacity: 17)
            w.writeUInt8(0x02)
            w.writeUInt32LE(unixTs)
            w.writeUInt32LE(sessionId)
            w.writeInt32LE(approxLatE7)
            w.writeInt32LE(approxLonE7)
            return w.data

        case .stopWalk(let sessionId):
            var w = BinaryWriter(capacity: 5)
            w.writeUInt8(0x03)
            w.writeUInt32LE(sessionId)
            return w.data

        case .reqSessionList:
            return Data([0x04])

        case .pullSession(let sessionId, let offsetBytes):
            var w = BinaryWriter(capacity: 9)
            w.writeUInt8(0x05)
            w.writeUInt32LE(sessionId)
            w.writeUInt32LE(offsetBytes)
            return w.data

        case .ackSession(let sessionId):
            var w = BinaryWriter(capacity: 5)
            w.writeUInt8(0x06)
            w.writeUInt32LE(sessionId)
            return w.data

        case .beepFind(let durationSec):
            var w = BinaryWriter(capacity: 2)
            w.writeUInt8(0x07)
            w.writeUInt8(min(10, max(1, durationSec)))
            return w.data

        case .setConfig(let walkStrideCm, let runStrideCm, let autoScreenOffSec):
            var w = BinaryWriter(capacity: 6)
            w.writeUInt8(0x08)
            w.writeUInt16LE(walkStrideCm)
            w.writeUInt16LE(runStrideCm)
            w.writeUInt8(autoScreenOffSec)
            return w.data
        }
    }

    public static func decode(_ data: Data) throws -> CollarCtrlCommand {
        var r = BinaryReader(data)
        let op = try r.readUInt8()
        switch op {
        case 0x01:
            guard data.count == 5 else { throw CollarProtocolError.invalidLength(expected: 5, actual: data.count) }
            return .syncTime(unixTs: try r.readUInt32LE())
        case 0x02:
            guard data.count == 17 else { throw CollarProtocolError.invalidLength(expected: 17, actual: data.count) }
            return .startWalk(
                unixTs: try r.readUInt32LE(),
                sessionId: try r.readUInt32LE(),
                approxLatE7: try r.readInt32LE(),
                approxLonE7: try r.readInt32LE()
            )
        case 0x03:
            guard data.count == 5 else { throw CollarProtocolError.invalidLength(expected: 5, actual: data.count) }
            return .stopWalk(sessionId: try r.readUInt32LE())
        case 0x04:
            guard data.count == 1 else { throw CollarProtocolError.invalidLength(expected: 1, actual: data.count) }
            return .reqSessionList
        case 0x05:
            guard data.count == 9 else { throw CollarProtocolError.invalidLength(expected: 9, actual: data.count) }
            return .pullSession(sessionId: try r.readUInt32LE(), offsetBytes: try r.readUInt32LE())
        case 0x06:
            guard data.count == 5 else { throw CollarProtocolError.invalidLength(expected: 5, actual: data.count) }
            return .ackSession(sessionId: try r.readUInt32LE())
        case 0x07:
            guard data.count == 2 else { throw CollarProtocolError.invalidLength(expected: 2, actual: data.count) }
            return .beepFind(durationSec: try r.readUInt8())
        case 0x08:
            guard data.count == 6 else { throw CollarProtocolError.invalidLength(expected: 6, actual: data.count) }
            return .setConfig(
                walkStrideCm: try r.readUInt16LE(),
                runStrideCm: try r.readUInt16LE(),
                autoScreenOffSec: try r.readUInt8()
            )
        default:
            throw CollarProtocolError.invalidOpcode(op)
        }
    }
}

// MARK: - STATUS Packet (Fixed 32 Bytes, Little-Endian)

public struct CollarStatusPacket: Equatable, Hashable, Sendable {
    public var protocolVersion: UInt8
    public var mode: CollarMode
    public var batteryPct: UInt8
    public var gpsFix: CollarGPSFix
    public var satellites: UInt8
    public var hdopX10: UInt8
    public var activityState: CollarActivityState
    public var unsyncedCount: UInt8
    public var sessionId: UInt32
    public var elapsedSec: UInt32
    public var fusedDistanceMeters: UInt32
    public var latE7: Int32
    public var lonE7: Int32
    public var speedCmps: UInt16
    public var sprintCount: UInt16

    public init(
        protocolVersion: UInt8 = CollarProtocol.protocolVersion,
        mode: CollarMode,
        batteryPct: UInt8,
        gpsFix: CollarGPSFix,
        satellites: UInt8,
        hdopX10: UInt8,
        activityState: CollarActivityState,
        unsyncedCount: UInt8,
        sessionId: UInt32,
        elapsedSec: UInt32,
        fusedDistanceMeters: UInt32,
        latE7: Int32,
        lonE7: Int32,
        speedCmps: UInt16,
        sprintCount: UInt16
    ) {
        self.protocolVersion = protocolVersion
        self.mode = mode
        self.batteryPct = batteryPct
        self.gpsFix = gpsFix
        self.satellites = satellites
        self.hdopX10 = hdopX10
        self.activityState = activityState
        self.unsyncedCount = unsyncedCount
        self.sessionId = sessionId
        self.elapsedSec = elapsedSec
        self.fusedDistanceMeters = fusedDistanceMeters
        self.latE7 = latE7
        self.lonE7 = lonE7
        self.speedCmps = speedCmps
        self.sprintCount = sprintCount
    }

    public var speedMPS: Double {
        Double(speedCmps) / 100.0
    }

    public var speedKmh: Double {
        speedMPS * 3.6
    }

    public var hdop: Double? {
        hdopX10 == 255 ? nil : Double(hdopX10) / 10.0
    }

    /// Pure WGS-84 coordinate when GPS has a 2D/3D fix and non-zero valid coordinates.
    public var coordinate: GeoCoordinate? {
        guard gpsFix.hasFix, !(latE7 == 0 && lonE7 == 0) else { return nil }
        let coord = GeoCoordinate(
            latitude: Double(latE7) / 10_000_000.0,
            longitude: Double(lonE7) / 10_000_000.0
        )
        return coord.isValid ? coord : nil
    }

    public var hasValidCoordinate: Bool {
        coordinate != nil
    }

    public func encode() -> Data {
        var w = BinaryWriter(capacity: CollarProtocol.statusPacketLength)
        w.writeUInt8(protocolVersion)
        w.writeUInt8(mode.rawValue)
        w.writeUInt8(batteryPct)
        w.writeUInt8(gpsFix.rawValue)
        w.writeUInt8(satellites)
        w.writeUInt8(hdopX10)
        w.writeUInt8(activityState.rawValue)
        w.writeUInt8(unsyncedCount)
        w.writeUInt32LE(sessionId)
        w.writeUInt32LE(elapsedSec)
        w.writeUInt32LE(fusedDistanceMeters)
        w.writeInt32LE(latE7)
        w.writeInt32LE(lonE7)
        w.writeUInt16LE(speedCmps)
        w.writeUInt16LE(sprintCount)
        return w.data
    }

    public static func decode(_ data: Data) throws -> CollarStatusPacket {
        guard data.count == CollarProtocol.statusPacketLength else {
            throw CollarProtocolError.invalidLength(expected: CollarProtocol.statusPacketLength, actual: data.count)
        }
        var r = BinaryReader(data)
        let version = try r.readUInt8()
        guard version == CollarProtocol.protocolVersion else {
            throw CollarProtocolError.unsupportedVersion(version)
        }
        let modeRaw = try r.readUInt8()
        guard let mode = CollarMode(rawValue: modeRaw) else {
            throw CollarProtocolError.invalidEnumValue(field: "mode", rawValue: modeRaw)
        }
        let batteryPct = try r.readUInt8()
        let gpsFixRaw = try r.readUInt8()
        guard let gpsFix = CollarGPSFix(rawValue: gpsFixRaw) else {
            throw CollarProtocolError.invalidEnumValue(field: "gpsFix", rawValue: gpsFixRaw)
        }
        let satellites = try r.readUInt8()
        let hdopX10 = try r.readUInt8()
        let actRaw = try r.readUInt8()
        guard let activityState = CollarActivityState(rawValue: actRaw) else {
            throw CollarProtocolError.invalidEnumValue(field: "activityState", rawValue: actRaw)
        }
        let unsyncedCount = try r.readUInt8()
        let sessionId = try r.readUInt32LE()
        let elapsedSec = try r.readUInt32LE()
        let fusedDistanceMeters = try r.readUInt32LE()
        let latE7 = try r.readInt32LE()
        let lonE7 = try r.readInt32LE()
        let speedCmps = try r.readUInt16LE()
        let sprintCount = try r.readUInt16LE()

        return CollarStatusPacket(
            protocolVersion: version,
            mode: mode,
            batteryPct: batteryPct,
            gpsFix: gpsFix,
            satellites: satellites,
            hdopX10: hdopX10,
            activityState: activityState,
            unsyncedCount: unsyncedCount,
            sessionId: sessionId,
            elapsedSec: elapsedSec,
            fusedDistanceMeters: fusedDistanceMeters,
            latE7: latE7,
            lonE7: lonE7,
            speedCmps: speedCmps,
            sprintCount: sprintCount
        )
    }
}

// MARK: - Session Summary (24 Bytes, Frame Type 0x10)

public struct CollarSessionSummary: Equatable, Hashable, Identifiable, Sendable {
    public static let syncedFlagMask: UInt8 = 0x01
    public static let hasGPSFlagMask: UInt8 = 0x02

    public var id: UInt32 { sessionId }
    public var sessionId: UInt32
    public var startUnixTs: UInt32
    public var durationSec: UInt32
    public var fusedDistanceMeters: UInt32
    public var pointCount: UInt16
    public var sprintCount: UInt16
    public var maxSpeedCmps: UInt16
    public var flags: UInt8
    public var reserved: UInt8

    public init(
        sessionId: UInt32,
        startUnixTs: UInt32,
        durationSec: UInt32,
        fusedDistanceMeters: UInt32,
        pointCount: UInt16,
        sprintCount: UInt16,
        maxSpeedCmps: UInt16,
        flags: UInt8,
        reserved: UInt8 = 0
    ) {
        self.sessionId = sessionId
        self.startUnixTs = startUnixTs
        self.durationSec = durationSec
        self.fusedDistanceMeters = fusedDistanceMeters
        self.pointCount = pointCount
        self.sprintCount = sprintCount
        self.maxSpeedCmps = maxSpeedCmps
        self.flags = flags
        self.reserved = reserved
    }

    public var isSynced: Bool { (flags & Self.syncedFlagMask) != 0 }
    public var hasGPS: Bool { (flags & Self.hasGPSFlagMask) != 0 }
    public var startDate: Date { Date(timeIntervalSince1970: TimeInterval(startUnixTs)) }
    public var maxSpeedMPS: Double { Double(maxSpeedCmps) / 100.0 }

    public func encode() -> Data {
        var w = BinaryWriter(capacity: CollarProtocol.sessionSummaryLength)
        w.writeUInt32LE(sessionId)
        w.writeUInt32LE(startUnixTs)
        w.writeUInt32LE(durationSec)
        w.writeUInt32LE(fusedDistanceMeters)
        w.writeUInt16LE(pointCount)
        w.writeUInt16LE(sprintCount)
        w.writeUInt16LE(maxSpeedCmps)
        w.writeUInt8(flags)
        w.writeUInt8(reserved)
        return w.data
    }

    public static func decode(_ data: Data) throws -> CollarSessionSummary {
        guard data.count == CollarProtocol.sessionSummaryLength else {
            throw CollarProtocolError.invalidLength(expected: CollarProtocol.sessionSummaryLength, actual: data.count)
        }
        var r = BinaryReader(data)
        return CollarSessionSummary(
            sessionId: try r.readUInt32LE(),
            startUnixTs: try r.readUInt32LE(),
            durationSec: try r.readUInt32LE(),
            fusedDistanceMeters: try r.readUInt32LE(),
            pointCount: try r.readUInt16LE(),
            sprintCount: try r.readUInt16LE(),
            maxSpeedCmps: try r.readUInt16LE(),
            flags: try r.readUInt8(),
            reserved: try r.readUInt8()
        )
    }

    public static func encodeList(_ summaries: [CollarSessionSummary]) -> Data {
        let clampedCount = min(255, summaries.count)
        var w = BinaryWriter(capacity: 1 + clampedCount * CollarProtocol.sessionSummaryLength)
        w.writeUInt8(UInt8(clampedCount))
        for summary in summaries.prefix(clampedCount) {
            w.writeData(summary.encode())
        }
        return w.data
    }

    public static func decodeList(_ data: Data) throws -> [CollarSessionSummary] {
        var r = BinaryReader(data)
        let count = Int(try r.readUInt8())
        let expectedLen = 1 + count * CollarProtocol.sessionSummaryLength
        guard data.count == expectedLen else {
            throw CollarProtocolError.invalidLength(expected: expectedLen, actual: data.count)
        }
        var result: [CollarSessionSummary] = []
        result.reserveCapacity(count)
        for _ in 0..<count {
            let entryData = try r.readBytes(CollarProtocol.sessionSummaryLength)
            result.append(try CollarSessionSummary.decode(entryData))
        }
        return result
    }
}

// MARK: - Complete Offline Session Binary ("DWCK" 36B Header + 2B Count + 16B*N Points + 4B CRC32)

public struct CollarTrackPoint: Equatable, Hashable, Sendable {
    public static let hasValidGPSFlagMask: UInt8 = 0x01
    public static let stationaryZUPTFlagMask: UInt8 = 0x02
    public static let sprintPeakFlagMask: UInt8 = 0x04

    public var dtSec: UInt16
    public var latE7: Int32
    public var lonE7: Int32
    public var speedCmps: UInt16
    public var hdopX10: UInt8
    public var activityState: CollarActivityState
    public var stepDelta: UInt8
    public var flags: UInt8

    public init(
        dtSec: UInt16,
        latE7: Int32,
        lonE7: Int32,
        speedCmps: UInt16,
        hdopX10: UInt8,
        activityState: CollarActivityState,
        stepDelta: UInt8,
        flags: UInt8
    ) {
        self.dtSec = dtSec
        self.latE7 = latE7
        self.lonE7 = lonE7
        self.speedCmps = speedCmps
        self.hdopX10 = hdopX10
        self.activityState = activityState
        self.stepDelta = stepDelta
        self.flags = flags
    }

    public var isProjected: Bool { flags & 16 != 0 && flags & 8 != 0 && !hasValidGPS }
    public var hasValidGPS: Bool { (flags & Self.hasValidGPSFlagMask) != 0 }
    public var isStationaryZUPT: Bool { (flags & Self.stationaryZUPTFlagMask) != 0 }
    public var isSprintPeak: Bool { (flags & Self.sprintPeakFlagMask) != 0 }
    public var speedMPS: Double { Double(speedCmps) / 100.0 }

    /// Converts to a pure WGS-84 `RoutePoint` if `hasValidGPS` is set and coordinates are valid.
    public func toRoutePoint() -> RoutePoint? {
        guard hasValidGPS, !(latE7 == 0 && lonE7 == 0) else { return nil }
        let lat = Double(latE7) / 10_000_000.0
        let lon = Double(lonE7) / 10_000_000.0
        let coord = GeoCoordinate(latitude: lat, longitude: lon)
        guard coord.isValid else { return nil }
        let accuracy: Double = (hdopX10 == 0 || hdopX10 == 255)
            ? 15.0
            : max(3.0, (Double(hdopX10) / 10.0) * 5.0)
        return RoutePoint(
            timestampOffsetSeconds: Double(dtSec),
            latitude: lat,
            longitude: lon,
            horizontalAccuracy: accuracy,
            altitude: nil
        )
    }
}

public struct CollarSessionPayload: Equatable, Hashable, Sendable {
    public var version: UInt8
    public var flags: UInt8
    public var reserved: UInt16
    public var sessionId: UInt32
    public var startUnixTs: UInt32
    public var durationSec: UInt32
    public var fusedDistanceMeters: UInt32
    public var restSec: UInt16
    public var walkSec: UInt16
    public var trotSec: UInt16
    public var sprintSec: UInt16
    public var sprintCount: UInt16
    public var maxSpeedCmps: UInt16
    public var points: [CollarTrackPoint]

    public init(
        version: UInt8 = CollarProtocol.protocolVersion,
        flags: UInt8 = 0,
        reserved: UInt16 = 0,
        sessionId: UInt32,
        startUnixTs: UInt32,
        durationSec: UInt32,
        fusedDistanceMeters: UInt32,
        restSec: UInt16,
        walkSec: UInt16,
        trotSec: UInt16,
        sprintSec: UInt16,
        sprintCount: UInt16,
        maxSpeedCmps: UInt16,
        points: [CollarTrackPoint]
    ) {
        self.version = version
        self.flags = flags
        self.reserved = reserved
        self.sessionId = sessionId
        self.startUnixTs = startUnixTs
        self.durationSec = durationSec
        self.fusedDistanceMeters = fusedDistanceMeters
        self.restSec = restSec
        self.walkSec = walkSec
        self.trotSec = trotSec
        self.sprintSec = sprintSec
        self.sprintCount = sprintCount
        self.maxSpeedCmps = maxSpeedCmps
        self.points = points
    }

    public var startDate: Date {
        Date(timeIntervalSince1970: TimeInterval(startUnixTs))
    }

    public var endDate: Date {
        startDate.addingTimeInterval(TimeInterval(durationSec))
    }

    /// Pure WGS-84 route points filtered by `hasValidGPS`.
    public func toRoutePoints() -> [RoutePoint] {
        points.compactMap { $0.toRoutePoint() }
    }

    public func toActivityMetrics(collarDeviceName: String? = nil) -> DogCollarActivityMetrics {
        var metrics = DogCollarActivityMetrics(
            fusedDistanceMeters: Double(fusedDistanceMeters),
            restSeconds: Int(restSec),
            walkSeconds: Int(walkSec),
            trotSeconds: Int(trotSec),
            sprintSeconds: Int(sprintSec),
            sprintCount: Int(sprintCount),
            maxSpeedMPS: Double(maxSpeedCmps) / 100.0,
            collarDeviceName: collarDeviceName
        )
        if flags & 8 != 0 { metrics.motionRevision = flags & 32 != 0 ? 6 : 5 }
        if flags & 8 != 0, (1...28800).contains(durationSec), !points.isEmpty {
            var samples = Data(repeating: 255, count: Int(durationSec))
            for point in points where point.dtSec > 0 && point.dtSec <= durationSec {
                samples[Int(point.dtSec) - 1] = point.activityState.rawValue
            }
            metrics.gaitSamples = samples
        }
        if !points.isEmpty {
            metrics.estimatedSteps = points.reduce(0) { sum, point in
                // Older firmware also stored raw peaks during scratching.
                if point.isStationaryZUPT || point.activityState == .rest || point.activityState == .playScratch {
                    return sum
                }
                return sum + Int(point.stepDelta)
            }
            if points.contains(where: { $0.flags & 8 != 0 }) { metrics.includesStepDistance = true }
            if points.contains(where: { $0.flags & 0xf0 != 0 || $0.activityState == .playScratch }) {
                metrics.inferredSeconds = points.filter { $0.isProjected }.count
                metrics.shakeSeconds = points.filter { $0.activityState == .playScratch }.count
                metrics.highIntensitySeconds = points.filter { ($0.flags >> 5) >= 4 }.count
            }
            metrics.motionOnly = !points.contains { $0.toRoutePoint() != nil }
        }
        return metrics
    }

    public func encode() -> Data {
        let count = min(Int(UInt16.max), points.count)
        let bodyCapacity = CollarProtocol.sessionHeaderLength + 2 + count * CollarProtocol.trackPointLength
        var w = BinaryWriter(capacity: bodyCapacity + 4)

        // 36-byte Header
        w.writeBytes(CollarProtocol.dwckMagic)
        w.writeUInt8(version)
        w.writeUInt8(flags)
        w.writeUInt16LE(reserved)
        w.writeUInt32LE(sessionId)
        w.writeUInt32LE(startUnixTs)
        w.writeUInt32LE(durationSec)
        w.writeUInt32LE(fusedDistanceMeters)
        w.writeUInt16LE(restSec)
        w.writeUInt16LE(walkSec)
        w.writeUInt16LE(trotSec)
        w.writeUInt16LE(sprintSec)
        w.writeUInt16LE(sprintCount)
        w.writeUInt16LE(maxSpeedCmps)

        // 2-byte pointCount
        w.writeUInt16LE(UInt16(count))

        // N * 16-byte TrackPoints
        for pt in points.prefix(count) {
            w.writeUInt16LE(pt.dtSec)
            w.writeInt32LE(pt.latE7)
            w.writeInt32LE(pt.lonE7)
            w.writeUInt16LE(pt.speedCmps)
            w.writeUInt8(pt.hdopX10)
            w.writeUInt8(pt.activityState.rawValue)
            w.writeUInt8(pt.stepDelta)
            w.writeUInt8(pt.flags)
        }

        // 4-byte IEEE CRC32 over header + count + points
        let crc = CollarCRC.crc32IEEE(w.data)
        w.writeUInt32LE(crc)
        return w.data
    }

    public static func decode(_ data: Data) throws -> CollarSessionPayload {
        let minLength = CollarProtocol.sessionHeaderLength + 2 + 4
        guard data.count >= minLength else {
            throw CollarProtocolError.truncatedData(minimumExpected: minLength, actual: data.count)
        }

        // Verify IEEE CRC32 trailer first
        let payloadBodyEnd = data.count - 4
        let bodyData = Data(data.prefix(payloadBodyEnd))
        let trailerData = Data(data.suffix(4))
        var trailerReader = BinaryReader(trailerData)
        let storedCRC = try trailerReader.readUInt32LE()
        let computedCRC = CollarCRC.crc32IEEE(bodyData)
        guard storedCRC == computedCRC else {
            throw CollarProtocolError.invalidCRC32(expected: storedCRC, actual: computedCRC)
        }

        var r = BinaryReader(bodyData)
        let magicBytes = Array(try r.readBytes(4))
        guard magicBytes == CollarProtocol.dwckMagic else {
            throw CollarProtocolError.invalidMagic
        }
        let version = try r.readUInt8()
        guard version == CollarProtocol.protocolVersion else {
            throw CollarProtocolError.unsupportedVersion(version)
        }
        let flags = try r.readUInt8()
        let reserved = try r.readUInt16LE()
        let sessionId = try r.readUInt32LE()
        let startUnixTs = try r.readUInt32LE()
        let durationSec = try r.readUInt32LE()
        let fusedDistanceMeters = try r.readUInt32LE()
        let restSec = try r.readUInt16LE()
        let walkSec = try r.readUInt16LE()
        let trotSec = try r.readUInt16LE()
        let sprintSec = try r.readUInt16LE()
        let sprintCount = try r.readUInt16LE()
        let maxSpeedCmps = try r.readUInt16LE()

        let pointCount = Int(try r.readUInt16LE())
        let expectedBodyLength = CollarProtocol.sessionHeaderLength + 2 + pointCount * CollarProtocol.trackPointLength
        guard bodyData.count == expectedBodyLength else {
            throw CollarProtocolError.invalidLength(expected: expectedBodyLength + 4, actual: data.count)
        }

        var points: [CollarTrackPoint] = []
        points.reserveCapacity(pointCount)
        for _ in 0..<pointCount {
            let dtSec = try r.readUInt16LE()
            let latE7 = try r.readInt32LE()
            let lonE7 = try r.readInt32LE()
            let speedCmps = try r.readUInt16LE()
            let hdopX10 = try r.readUInt8()
            let actRaw = try r.readUInt8()
            guard let act = CollarActivityState(rawValue: actRaw) else {
                throw CollarProtocolError.invalidEnumValue(field: "activityState", rawValue: actRaw)
            }
            let stepDelta = try r.readUInt8()
            let ptFlags = try r.readUInt8()
            points.append(CollarTrackPoint(
                dtSec: dtSec,
                latE7: latE7,
                lonE7: lonE7,
                speedCmps: speedCmps,
                hdopX10: hdopX10,
                activityState: act,
                stepDelta: stepDelta,
                flags: ptFlags
            ))
        }

        return CollarSessionPayload(
            version: version,
            flags: flags,
            reserved: reserved,
            sessionId: sessionId,
            startUnixTs: startUnixTs,
            durationSec: durationSec,
            fusedDistanceMeters: fusedDistanceMeters,
            restSec: restSec,
            walkSec: walkSec,
            trotSec: trotSec,
            sprintSec: sprintSec,
            sprintCount: sprintCount,
            maxSpeedCmps: maxSpeedCmps,
            points: points
        )
    }
}

// MARK: - Transfer Result (Frame Type 0x21)

public struct CollarTransferResult: Equatable, Hashable, Sendable {
    public var statusCode: CollarTransferStatusCode
    public var totalBytes: UInt32

    public init(statusCode: CollarTransferStatusCode, totalBytes: UInt32) {
        self.statusCode = statusCode
        self.totalBytes = totalBytes
    }

    public func encode() -> Data {
        var w = BinaryWriter(capacity: CollarProtocol.transferResultLength)
        w.writeUInt8(statusCode.rawValue)
        w.writeUInt32LE(totalBytes)
        return w.data
    }

    public static func decode(_ data: Data) throws -> CollarTransferResult {
        guard data.count == CollarProtocol.transferResultLength else {
            throw CollarProtocolError.invalidLength(expected: CollarProtocol.transferResultLength, actual: data.count)
        }
        var r = BinaryReader(data)
        let codeRaw = try r.readUInt8()
        guard let code = CollarTransferStatusCode(rawValue: codeRaw) else {
            throw CollarProtocolError.invalidEnumValue(field: "statusCode", rawValue: codeRaw)
        }
        let totalBytes = try r.readUInt32LE()
        return CollarTransferResult(statusCode: code, totalBytes: totalBytes)
    }
}

// MARK: - DATA_STREAM Frame Codec & Reassembler

public struct CollarDataStreamFrame: Equatable, Hashable, Sendable {
    public var frameType: CollarFrameType
    public var sessionId: UInt32
    public var seq: UInt16
    public var totalSeq: UInt16
    public var payload: Data

    public init(
        frameType: CollarFrameType,
        sessionId: UInt32,
        seq: UInt16,
        totalSeq: UInt16,
        payload: Data
    ) {
        self.frameType = frameType
        self.sessionId = sessionId
        self.seq = seq
        self.totalSeq = totalSeq
        self.payload = payload
    }

    public func encode() -> Data {
        var w = BinaryWriter(capacity: CollarProtocol.dataStreamHeaderLength + payload.count + CollarProtocol.dataStreamCRCLength)
        w.writeUInt8(frameType.rawValue)
        w.writeUInt32LE(sessionId)
        w.writeUInt16LE(seq)
        w.writeUInt16LE(totalSeq)
        w.writeUInt16LE(UInt16(payload.count))
        w.writeData(payload)
        let crc = CollarCRC.crc16CCITTFalse(w.data)
        w.writeUInt16LE(crc)
        return w.data
    }

    public static func decode(_ data: Data) throws -> CollarDataStreamFrame {
        let minLen = CollarProtocol.dataStreamHeaderLength + CollarProtocol.dataStreamCRCLength
        guard data.count >= minLen else {
            throw CollarProtocolError.truncatedData(minimumExpected: minLen, actual: data.count)
        }
        var r = BinaryReader(data)
        let typeRaw = try r.readUInt8()
        guard let frameType = CollarFrameType(rawValue: typeRaw) else {
            throw CollarProtocolError.invalidEnumValue(field: "frameType", rawValue: typeRaw)
        }
        let sessionId = try r.readUInt32LE()
        let seq = try r.readUInt16LE()
        let totalSeq = try r.readUInt16LE()
        let payloadLen = Int(try r.readUInt16LE())

        guard payloadLen <= CollarProtocol.maxDataStreamPayloadLength else {
            throw CollarProtocolError.payloadTooLarge(payloadLen)
        }
        guard totalSeq > 0, seq < totalSeq else {
            throw CollarProtocolError.invalidSequence(seq: seq, totalSeq: totalSeq)
        }

        let expectedLen = CollarProtocol.dataStreamHeaderLength + payloadLen + CollarProtocol.dataStreamCRCLength
        guard data.count == expectedLen else {
            throw CollarProtocolError.invalidLength(expected: expectedLen, actual: data.count)
        }

        let payload = try r.readBytes(payloadLen)
        let storedCRC = try r.readUInt16LE()
        let checkedSlice = Data(data.prefix(CollarProtocol.dataStreamHeaderLength + payloadLen))
        let computedCRC = CollarCRC.crc16CCITTFalse(checkedSlice)
        guard storedCRC == computedCRC else {
            throw CollarProtocolError.invalidCRC16(expected: storedCRC, actual: computedCRC)
        }

        return CollarDataStreamFrame(
            frameType: frameType,
            sessionId: sessionId,
            seq: seq,
            totalSeq: totalSeq,
            payload: payload
        )
    }

    public static func encodeFrames(
        frameType: CollarFrameType,
        sessionId: UInt32,
        payload: Data,
        maxChunkSize: Int = CollarProtocol.maxDataStreamPayloadLength
    ) -> [Data] {
        let chunkSize = max(1, min(CollarProtocol.maxDataStreamPayloadLength, maxChunkSize))
        if payload.isEmpty {
            return [CollarDataStreamFrame(
                frameType: frameType,
                sessionId: sessionId,
                seq: 0,
                totalSeq: 1,
                payload: Data()
            ).encode()]
        }
        let bytes = Array(payload)
        let total = (bytes.count + chunkSize - 1) / chunkSize
        var frames: [Data] = []
        frames.reserveCapacity(total)
        for i in 0..<total {
            let start = i * chunkSize
            let end = min(bytes.count, start + chunkSize)
            let chunk = Data(bytes[start..<end])
            frames.append(CollarDataStreamFrame(
                frameType: frameType,
                sessionId: sessionId,
                seq: UInt16(i),
                totalSeq: UInt16(total),
                payload: chunk
            ).encode())
        }
        return frames
    }
}

public enum CollarStreamEvent: Equatable, Sendable {
    case progress(frameType: CollarFrameType, sessionId: UInt32, receivedFrames: Int, totalFrames: Int)
    case sessionList([CollarSessionSummary])
    case sessionData(sessionId: UInt32, data: Data)
    case transferResult(sessionId: UInt32, result: CollarTransferResult)
}

/// Validates CRC16 on every `0x10` / `0x20` / `0x21` frame, reassembles chunked & out-of-order payloads,
/// and rejects corrupted frames without polluting in-progress streams.
public struct CollarDataStreamAssembler: Sendable {
    private struct StreamKey: Hashable, Sendable {
        let frameType: CollarFrameType
        let sessionId: UInt32
    }

    private struct AssemblyBuffer: Sendable {
        var totalSeq: UInt16
        var chunks: [UInt16: Data]
    }

    private var buffers: [StreamKey: AssemblyBuffer] = [:]

    public init() {}

    public mutating func reset(sessionId: UInt32? = nil) {
        if let sessionId {
            buffers = buffers.filter { $0.key.sessionId != sessionId }
        } else {
            buffers.removeAll()
        }
    }

    public mutating func ingest(_ frameData: Data) throws -> CollarStreamEvent {
        let frame = try CollarDataStreamFrame.decode(frameData)
        let key = StreamKey(frameType: frame.frameType, sessionId: frame.sessionId)

        var buffer = buffers[key]
        if buffer == nil || buffer?.totalSeq != frame.totalSeq {
            buffer = AssemblyBuffer(totalSeq: frame.totalSeq, chunks: [:])
        }
        buffer!.chunks[frame.seq] = frame.payload

        let received = buffer!.chunks.count
        let total = Int(frame.totalSeq)

        if received < total {
            buffers[key] = buffer
            return .progress(
                frameType: frame.frameType,
                sessionId: frame.sessionId,
                receivedFrames: received,
                totalFrames: total
            )
        }

        // Complete: assemble in strict 0..<totalSeq order and clear buffer
        buffers.removeValue(forKey: key)
        var assembled = Data()
        for idx in 0..<frame.totalSeq {
            if let chunk = buffer!.chunks[idx] {
                assembled.append(chunk)
            }
        }

        switch frame.frameType {
        case .sessionList:
            let list = try CollarSessionSummary.decodeList(assembled)
            return .sessionList(list)
        case .sessionChunk:
            return .sessionData(sessionId: frame.sessionId, data: assembled)
        case .transferResult:
            let result = try CollarTransferResult.decode(assembled)
            return .transferResult(sessionId: frame.sessionId, result: result)
        }
    }
}

/// Optional owner-only characteristic. The read response is a presence bit.
public enum CollarFinder {
    public static let uuid = "D06A000A-4B7A-4D57-9C31-7A6F5E8B0001"

    public static func packet(_ text: String?) -> Data? {
        guard let text else { return Data([0]) }
        let value = text.filter { !" ()-".contains($0) }
        let digits = value.dropFirst(value.first == "+" ? 1 : 0)
        guard (7...15).contains(digits.utf8.count),
              digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Data([1] + Array(value.utf8))
    }
}

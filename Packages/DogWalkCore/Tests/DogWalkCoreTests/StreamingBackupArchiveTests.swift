import Foundation
import Testing
@testable import DogWalkCore

@Suite("v2 流式离线备份")
struct StreamingBackupArchiveTests {
    @Test("v2 流式 ZIP 往返：头像、遛狗照片与旅行照片独立按需读取且保留元数据与兼容字段")
    func roundTripWithStreamingMedia() throws {
        let writer = try StreamingBackupArchiveWriter()
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let avatarBytes = Data((0..<4096).map { UInt8($0 % 251) })
        let walkPhoto1 = Data((0..<128_000).map { UInt8(($0 * 7) % 251) })
        let walkPhoto2 = Data((0..<96_000).map { UInt8(($0 * 13) % 251) })
        let tripPhoto = Data((0..<64_000).map { UInt8(($0 * 19) % 251) })

        let dogID = UUID()
        let walkID = UUID()
        let tripID = UUID()
        let entryID = UUID()

        let avatarPath = try writer.addMediaEntry(path: "media/dog_\(dogID.uuidString).bin", data: avatarBytes)
        let wp1Path = try writer.addMediaEntry(path: "media/walk_\(walkID.uuidString)_0.bin", data: walkPhoto1)
        let wp2Path = try writer.addMediaEntry(path: "media/walk_\(walkID.uuidString)_1.bin", data: walkPhoto2)
        let tpPath = try writer.addMediaEntry(path: "media/trip_\(entryID.uuidString)_0.bin", data: tripPhoto)

        let dog = DogProfileDTO(id: dogID, name: "肉桂", breed: "柴犬", avatarMediaPath: avatarPath)
        let walk = WalkRecordDTO(
            id: walkID,
            startDate: now,
            endDate: now.addingTimeInterval(1800),
            activeSeconds: 1800,
            distanceMeters: 2150,
            averageHeartRate: 108,
            source: .watch,
            hkWorkoutID: UUID(),
            dogIDs: [dogID],
            tripID: tripID,
            placeName: "中心公园",
            events: [WalkEventDTO(walkID: walkID, type: .poop, timestamp: now.addingTimeInterval(300), stoolScore: 2, dogID: dogID)],
            inlinePhotoMediaPaths: [wp1Path, wp2Path],
            updatedAt: now
        )
        let trip = TripDTO(
            id: tripID,
            title: "周末海边",
            startDate: now,
            endDate: now,
            walkIDs: [walkID],
            entries: [TripEntryDTO(id: entryID, day: now, text: "沙滩撒欢", inlinePhotoMediaPaths: [tpPath])],
            updatedAt: now
        )

        let envelope = DogWalkTransferEnvelope(
            exportedAt: now,
            isFullBackup: true,
            dogs: [dog],
            walks: [walk],
            trips: [trip]
        )

        let archiveURL = try writer.finish(envelope: envelope, includeMedia: true)
        defer { try? FileManager.default.removeItem(at: archiveURL.deletingLastPathComponent()) }

        #expect(try StreamingBackupArchiveReader.isZipArchive(at: archiveURL) == true)

        let reader = try StreamingBackupArchiveReader(url: archiveURL)
        defer { reader.close() }

        let manifest = try reader.readManifest()
        #expect(manifest?.formatVersion == 2)
        #expect(manifest?.includeMedia == true)
        #expect(manifest?.mediaEntryCount == 4)
        #expect(manifest?.totalMediaBytes == UInt64(avatarBytes.count + walkPhoto1.count + walkPhoto2.count + tripPhoto.count))
        #expect(manifest?.walkCount == 1)
        #expect(manifest?.dogCount == 1)
        #expect(manifest?.tripCount == 1)

        let decoded = try reader.readEnvelope()
        #expect(decoded.isFullBackup == true)
        #expect(decoded.dogs == [dog])
        #expect(decoded.walks == [walk])
        #expect(decoded.trips == [trip])
        #expect(decoded.dogs.first?.avatarDataBase64 == nil)
        #expect(decoded.walks.first?.inlinePhotosBase64 == nil)

        // 逐条按需读取并验证 CRC32 与原字节完全一致
        #expect(try reader.readMediaEntry(path: avatarPath) == avatarBytes)
        #expect(try reader.readMediaEntry(path: wp1Path) == walkPhoto1)
        #expect(try reader.readMediaEntry(path: wp2Path) == walkPhoto2)
        #expect(try reader.readMediaEntry(path: tpPath) == tripPhoto)
    }

    @Test("v1 JSON 包不被误判为 ZIP，且新旧字段完全兼容")
    func legacyJSONDetectionAndCompatibility() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        let legacyEnvelope = DogWalkTransferEnvelope(
            isFullBackup: true,
            dogs: [DogProfileDTO(name: "土豆", avatarDataBase64: Data([1, 2, 3]).base64EncodedString())]
        )
        let data = try DogWalkJSON.makeEncoder().encode(legacyEnvelope)
        let url = dir.appendingPathComponent("legacy.dogwalk")
        try data.write(to: url)

        #expect(try StreamingBackupArchiveReader.isZipArchive(at: url) == false)

        let decoded = try DogWalkJSON.makeDecoder().decode(DogWalkTransferEnvelope.self, from: data)
        #expect(decoded.dogs.first?.avatarDataBase64 != nil)
        #expect(decoded.dogs.first?.avatarMediaPath == nil)
    }

    @Test("安全校验：拒绝路径穿越、拒绝非 media 前缀媒体读取、捕获 CRC 损坏与不支持的压缩方式")
    func securityAndIntegrityGuards() throws {
        let writer = try StreamingBackupArchiveWriter()
        #expect(throws: StreamingBackupError.unsafeEntryPath("../evil.bin")) {
            try writer.addMediaEntry(path: "../evil.bin", data: Data([1, 2, 3]))
        }
        #expect(throws: StreamingBackupError.unsafeEntryPath("media/../escape.bin")) {
            try writer.addMediaEntry(path: "media/../escape.bin", data: Data([1, 2, 3]))
        }
        #expect(throws: StreamingBackupError.unsafeEntryPath("other/a.bin")) {
            try writer.addMediaEntry(path: "other/a.bin", data: Data([1, 2, 3]))
        }

        let payload = Data([10, 20, 30, 40, 50, 60, 70, 80])
        let mediaPath = try writer.addMediaEntry(path: "media/sample.bin", data: payload)
        let url = try writer.finish(envelope: DogWalkTransferEnvelope(isFullBackup: true), includeMedia: true)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        // 1. 拒绝用 readMediaEntry 读取 archive.json
        do {
            let reader = try StreamingBackupArchiveReader(url: url)
            defer { reader.close() }
            #expect(throws: StreamingBackupError.unsafeEntryPath("archive.json")) {
                _ = try reader.readMediaEntry(path: "archive.json")
            }
        }

        // 2. 篡改媒体内容中的 1 个字节 -> 必须触发 CRC32 校验失败
        var corrupted = try Data(contentsOf: url)
        let mediaOffset = 30 + "media/sample.bin".utf8.count
        corrupted[mediaOffset] ^= 0xFF
        let corruptURL = url.deletingLastPathComponent().appendingPathComponent("corrupt.dogwalk")
        try corrupted.write(to: corruptURL)
        do {
            let reader = try StreamingBackupArchiveReader(url: corruptURL)
            defer { reader.close() }
            #expect(throws: StreamingBackupError.crcMismatch(mediaPath)) {
                _ = try reader.readMediaEntry(path: mediaPath)
            }
        }

        // 3. 将 Central Directory 中第一个条目的 compression method 改为 8 (DEFLATE) -> 必须拒绝防 ZIP Bomb
        var deflated = try Data(contentsOf: url)
        if let cdRange = deflated.range(of: Data([0x50, 0x4B, 0x01, 0x02])) {
            deflated[cdRange.lowerBound + 10] = 8
            deflated[cdRange.lowerBound + 11] = 0
            let deflateURL = url.deletingLastPathComponent().appendingPathComponent("deflate.dogwalk")
            try deflated.write(to: deflateURL)
            #expect(throws: StreamingBackupError.unsupportedCompression(8)) {
                _ = try StreamingBackupArchiveReader(url: deflateURL)
            }
        }
    }
}

import Foundation
import Testing
@testable import DogWalkCore

@Suite("离线备份")
struct BackupVolumeTests {
    @Test("过大时按记录分卷，单个 JSON 可独立读取，保留媒体、时间重叠记录和行程关联")
    func roundTrip() throws {
        let limit = 3072
        let writer = try BackupVolumeWriter(settings: nil, limit: limit)
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let dog = DogProfileDTO(name: "小狗")
        let photo = Data(repeating: 255, count: 1200).base64EncodedString()
        let tripID = UUID()
        let walks = (0..<2).map { _ in
            WalkRecordDTO(startDate: time, endDate: time.addingTimeInterval(60),
                          activeSeconds: 60, distanceMeters: 30, source: .phone,
                          dogIDs: [dog.id], tripID: tripID, events: [WalkEventDTO(type: .pee, timestamp: time)],
                          inlinePhotosBase64: [photo], updatedAt: time)
        }
        let trip = TripDTO(id: tripID, title: "旅行", startDate: time, endDate: time, walkIDs: walks.map(\.id),
                           entries: [TripEntryDTO(day: time, text: "散步", inlinePhotosBase64: [photo])], updatedAt: time)

        try writer.append(dog, to: \.dogs)
        for walk in walks { try writer.append(walk, to: \.walks) }
        try writer.append(trip, to: \.trips)
        let files = try writer.finish(includeMedia: true)
        defer { try? FileManager.default.removeItem(at: files[0].deletingLastPathComponent()) }
        #expect(files.count == 3)
        #expect(files.first?.lastPathComponent.hasSuffix("-001-of-003.dogwalk") == true)
        let parts = try files.map { url in
            let bytes = try TransferFile.read(url)
            #expect(bytes.count <= limit)
            let archive = try DogWalkJSON.makeDecoder().decode(DogWalkTransferEnvelope.self, from: bytes)
            #expect(archive.isFullBackup == true)
            return archive
        }
        #expect(parts.flatMap(\.dogs) == [dog])
        #expect(parts.flatMap(\.walks) == walks)
        #expect(parts.flatMap(\.trips) == [trip])

        let prior = ExistingWalkFingerprint(id: walks[0].id, startDate: time,
                                            endDate: walks[0].endDate, dogIDs: [dog.id])
        #expect(DeduplicationEngine.findDuplicate(for: walks[1], against: [prior]) != nil)
        #expect(DeduplicationEngine.findDuplicate(for: walks[1], against: [prior], checkTimeOverlap: false) == nil)
        #expect(DeduplicationEngine.findDuplicate(for: walks[0], against: [prior], checkTimeOverlap: false) == .exactID(walks[0].id))
    }

    @Test("新包通过原 100 MiB 边界，超出各自上限时拒绝，GPX、外部 JSON 限制不变")
    func inputLimits() throws {
        let mib = 1_048_576
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        for (ext, size) in [("GPX", 100), ("xml", 100), ("json", 100), ("DOGWALK", 128)] {
            let url = dir.appendingPathComponent("file.\(ext)")
            try Data().write(to: url)
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.truncate(atOffset: UInt64(size * mib + 1))
            #expect(throws: TransferFile.SizeError.self) { try TransferFile.read(url) }
            if ext == "DOGWALK" {
                try file.truncate(atOffset: UInt64(101 * mib))
                let data = try TransferFile.read(url)
                #expect(data.count == 101 * mib)
                #expect(throws: TransferFile.SizeError.self) {
                    try TransferFile.write(data, to: dir.appendingPathComponent("large.gpx"))
                }
            }
        }
    }

    @Test("单条记录无法完整保存时明确失败，媒体预检包含 Base64 增量")
    func rejectOversizedRecord() throws {
        let writer = try BackupVolumeWriter(settings: nil, limit: 2048)
        let dog = DogProfileDTO(name: "A", avatarDataBase64: String(repeating: "a", count: 2048))
        #expect(throws: TransferFile.SizeError.self) { try writer.append(dog, to: \.dogs) }
        let photo = Data(repeating: 1, count: 1_048_576)
        #expect(throws: TransferFile.SizeError.self) {
            try TransferFile.checkMediaSize(repeatElement(photo, count: 97))
        }
    }
}

import Foundation

/// v2 流式离线备份清单：元信息与原始二进制媒体分离，彻底消除大体积 Base64 与整包常驻内存。
public struct StreamingBackupManifest: Codable, Hashable, Sendable {
    public var formatVersion: Int
    public var schemaVersion: String
    public var exportedAt: Date
    public var includeMedia: Bool
    public var mediaEntryCount: Int
    public var totalMediaBytes: UInt64
    public var walkCount: Int
    public var dogCount: Int
    public var tripCount: Int

    public init(
        formatVersion: Int = 2,
        schemaVersion: String = DogWalkSchema.version,
        exportedAt: Date = .now,
        includeMedia: Bool,
        mediaEntryCount: Int,
        totalMediaBytes: UInt64,
        walkCount: Int,
        dogCount: Int,
        tripCount: Int
    ) {
        self.formatVersion = formatVersion
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.includeMedia = includeMedia
        self.mediaEntryCount = mediaEntryCount
        self.totalMediaBytes = totalMediaBytes
        self.walkCount = walkCount
        self.dogCount = dogCount
        self.tripCount = tripCount
    }
}

public enum StreamingBackupError: LocalizedError, Sendable, Equatable {
    case invalidArchive(String)
    case unsupportedCompression(UInt16)
    case unsafeEntryPath(String)
    case duplicateEntryPath(String)
    case entryTooLarge(String)
    case archiveTooLarge
    case tooManyEntries
    case missingEntry(String)
    case crcMismatch(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive(let detail):
            return "备份文件格式无效或已损坏（\(detail)）。"
        case .unsupportedCompression(let method):
            return "备份文件包含不支持的压缩方式（method=\(method)），为防止异常解压已拒绝导入。"
        case .unsafeEntryPath(let path):
            return "备份文件包含不安全的内部路径（\(path)），已拒绝读取。"
        case .duplicateEntryPath(let path):
            return "备份文件包含重复条目（\(path)），已拒绝读取。"
        case .entryTooLarge(let path):
            return "备份文件内单个条目过大（\(path)），超出安全上限。"
        case .archiveTooLarge:
            return "备份文件体积超出安全上限（2 GiB）。"
        case .tooManyEntries:
            return "备份文件内包含过多条目，超出安全上限。"
        case .missingEntry(let path):
            return "备份文件缺少必需条目（\(path)）。"
        case .crcMismatch(let path):
            return "备份文件校验失败（\(path) CRC32 不匹配），文件可能传输不完整。"
        }
    }
}

/// 纯 Swift IEEE 802.3 CRC-32（零外部 C 依赖，支持分块流式校验）。
enum ZipCRC32 {
    static let table: [UInt32] = {
        (0..<256).map { i in
            var c = UInt32(i)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB8_8320 ^ (c >> 1)
                } else {
                    c >>= 1
                }
            }
            return c
        }
    }()

    static func compute(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { raw in
            for byte in raw {
                let idx = Int((crc ^ UInt32(byte)) & 0xFF)
                crc = table[idx] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    struct Stream: Sendable {
        private var state: UInt32 = 0xFFFF_FFFF

        mutating func update(_ data: Data) {
            data.withUnsafeBytes { raw in
                for byte in raw {
                    let idx = Int((state ^ UInt32(byte)) & 0xFF)
                    state = ZipCRC32.table[idx] ^ (state >> 8)
                }
            }
        }

        func finalize() -> UInt32 {
            state ^ 0xFFFF_FFFF
        }
    }
}

private enum StreamingBackupZipConstants {
    static let localFileHeaderSignature: UInt32 = 0x0403_4B50
    static let centralDirectorySignature: UInt32 = 0x0201_4B50
    static let endOfCentralDirectorySignature: UInt32 = 0x0605_4B50
    static let localFileMagicBytes: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
    static let versionNeeded: UInt16 = 20
    static let versionMadeBy: UInt16 = 20
    static let utf8Flag: UInt16 = 0x0800
    static let storeMethod: UInt16 = 0
    static let chunkBytes: Int = 256 * 1024
    static let archiveJSONPath = "archive.json"
    static let manifestJSONPath = "manifest.json"
    static let mediaPrefix = "media/"

    static func validatePath(_ path: String) throws {
        guard !path.isEmpty, path.utf8.count <= 512 else {
            throw StreamingBackupError.unsafeEntryPath(path)
        }
        guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else {
            throw StreamingBackupError.unsafeEntryPath(path)
        }
        for scalar in path.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7F {
            throw StreamingBackupError.unsafeEntryPath(path)
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        for comp in components {
            if comp.isEmpty || comp == "." || comp == ".." {
                throw StreamingBackupError.unsafeEntryPath(path)
            }
        }
    }
}

private extension Data {
    mutating func appendLE16(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }

    mutating func appendLE32(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 24))
    }
}

private struct ZipByteView {
    let bytes: [UInt8]

    init(_ data: Data) {
        self.bytes = Array(data)
    }

    var count: Int { bytes.count }

    func u16(at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    func u32(at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    func utf8String(at offset: Int, length: Int) -> String? {
        guard offset >= 0, length >= 0, offset + length <= bytes.count else { return nil }
        return String(bytes: bytes[offset..<(offset + length)], encoding: .utf8)
    }
}

/// v2 流式 `.dogwalk` 写入器：将原始图片二进制流式写入标准 ZIP STORE 容器的 `media/` 条目，
/// 末尾写入轻量 `archive.json` 与 `manifest.json`，导出期间内存仅持有单张照片，无 Base64 膨胀。
public final class StreamingBackupArchiveWriter {
    public static let maxArchiveBytes: UInt64 = 2 * 1024 * 1024 * 1024
    public static let maxMediaEntryBytes: Int = 32 * 1024 * 1024
    public static let maxArchiveJSONBytes: Int = 64 * 1024 * 1024
    public static let maxManifestJSONBytes: Int = 1 * 1024 * 1024
    public static let maxEntryCount: Int = 20_000

    private struct CentralRecord {
        let nameData: Data
        let crc32: UInt32
        let size: UInt32
        let localHeaderOffset: UInt32
    }

    private let directory: URL
    private let stagingURL: URL
    private var fileHandle: FileHandle?
    private var currentOffset: UInt64 = 0
    private var records: [CentralRecord] = []
    private var seenPaths: Set<String> = []
    private var mediaEntryCount: Int = 0
    private var totalMediaBytes: UInt64 = 0
    private var finished = false
    private let ownsDirectory: Bool

    public init(directory: URL? = nil) throws {
        if let directory {
            self.directory = directory
            self.ownsDirectory = false
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } else {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("dogwalk-backup-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: false)
            self.directory = tempDir
            self.ownsDirectory = true
        }
        let staging = self.directory.appendingPathComponent("staging-\(UUID().uuidString).dogwalk.tmp")
        guard FileManager.default.createFile(atPath: staging.path, contents: nil) else {
            throw StreamingBackupError.invalidArchive("无法创建临时备份文件")
        }
        self.stagingURL = staging
        self.fileHandle = try FileHandle(forWritingTo: staging)
    }

    deinit {
        closeHandle()
        if !finished {
            if ownsDirectory {
                try? FileManager.default.removeItem(at: directory)
            } else {
                try? FileManager.default.removeItem(at: stagingURL)
            }
        }
    }

    /// 流式写入一条原始二进制媒体到 `media/...`，写完立即落盘不常驻内存。
    @discardableResult
    public func addMediaEntry(path: String, data: Data) throws -> String {
        guard path.hasPrefix(StreamingBackupZipConstants.mediaPrefix) else {
            throw StreamingBackupError.unsafeEntryPath(path)
        }
        guard data.count <= Self.maxMediaEntryBytes else {
            throw StreamingBackupError.entryTooLarge(path)
        }
        try writeEntry(path: path, data: data)
        mediaEntryCount += 1
        totalMediaBytes += UInt64(data.count)
        return path
    }

    /// 写入轻量 `archive.json`、`manifest.json`、ZIP Central Directory 与 EOCD，关闭并返回最终 `.dogwalk` URL。
    public func finish(
        envelope: DogWalkTransferEnvelope,
        includeMedia: Bool,
        customFilename: String? = nil
    ) throws -> URL {
        guard !finished, let handle = fileHandle else {
            throw StreamingBackupError.invalidArchive("写入器已关闭")
        }

        let encoder = DogWalkJSON.makeEncoder(prettyPrinted: false)
        encoder.outputFormatting.insert(.withoutEscapingSlashes)

        let archiveData = try encoder.encode(envelope)
        guard archiveData.count <= Self.maxArchiveJSONBytes else {
            throw StreamingBackupError.entryTooLarge(StreamingBackupZipConstants.archiveJSONPath)
        }
        try writeEntry(path: StreamingBackupZipConstants.archiveJSONPath, data: archiveData)

        let manifest = StreamingBackupManifest(
            formatVersion: 2,
            schemaVersion: envelope.schemaVersion,
            exportedAt: envelope.exportedAt,
            includeMedia: includeMedia,
            mediaEntryCount: mediaEntryCount,
            totalMediaBytes: totalMediaBytes,
            walkCount: envelope.walks.count,
            dogCount: envelope.dogs.count,
            tripCount: envelope.trips.count
        )
        let manifestData = try encoder.encode(manifest)
        guard manifestData.count <= Self.maxManifestJSONBytes else {
            throw StreamingBackupError.entryTooLarge(StreamingBackupZipConstants.manifestJSONPath)
        }
        try writeEntry(path: StreamingBackupZipConstants.manifestJSONPath, data: manifestData)

        let cdOffset = currentOffset
        guard cdOffset <= UInt64(UInt32.max) else {
            throw StreamingBackupError.archiveTooLarge
        }

        var cdBytesCount: UInt64 = 0
        for rec in records {
            var header = Data(capacity: 46 + rec.nameData.count)
            header.appendLE32(StreamingBackupZipConstants.centralDirectorySignature)
            header.appendLE16(StreamingBackupZipConstants.versionMadeBy)
            header.appendLE16(StreamingBackupZipConstants.versionNeeded)
            header.appendLE16(StreamingBackupZipConstants.utf8Flag)
            header.appendLE16(StreamingBackupZipConstants.storeMethod)
            header.appendLE16(0) // mod time
            header.appendLE16(0) // mod date
            header.appendLE32(rec.crc32)
            header.appendLE32(rec.size)
            header.appendLE32(rec.size)
            header.appendLE16(UInt16(rec.nameData.count))
            header.appendLE16(0) // extra length
            header.appendLE16(0) // comment length
            header.appendLE16(0) // disk number start
            header.appendLE16(0) // internal file attrs
            header.appendLE32(0) // external file attrs
            header.appendLE32(rec.localHeaderOffset)
            header.append(rec.nameData)
            try handle.write(contentsOf: header)
            cdBytesCount += UInt64(header.count)
        }

        guard cdOffset + cdBytesCount + 22 <= Self.maxArchiveBytes,
              cdBytesCount <= UInt64(UInt32.max),
              records.count <= Int(UInt16.max) else {
            throw StreamingBackupError.archiveTooLarge
        }

        var eocd = Data(capacity: 22)
        eocd.appendLE32(StreamingBackupZipConstants.endOfCentralDirectorySignature)
        eocd.appendLE16(0) // disk number
        eocd.appendLE16(0) // cd start disk
        eocd.appendLE16(UInt16(records.count))
        eocd.appendLE16(UInt16(records.count))
        eocd.appendLE32(UInt32(cdBytesCount))
        eocd.appendLE32(UInt32(cdOffset))
        eocd.appendLE16(0) // comment length
        try handle.write(contentsOf: eocd)
        try handle.synchronize()
        closeHandle()

        let finalFilename: String
        if let customFilename, !customFilename.isEmpty {
            finalFilename = customFilename
        } else {
            let kind = includeMedia ? "完整备份" : "无图备份"
            let suffix = directory.lastPathComponent.suffix(6)
            finalFilename = "带狗去\(kind)-\(ChineseFormat.dayKey(envelope.exportedAt))-\(suffix).dogwalk"
        }
        let finalURL = directory.appendingPathComponent(finalFilename)
        if FileManager.default.fileExists(atPath: finalURL.path) {
            try FileManager.default.removeItem(at: finalURL)
        }
        try FileManager.default.moveItem(at: stagingURL, to: finalURL)
        finished = true
        return finalURL
    }

    private func writeEntry(path: String, data: Data) throws {
        guard !finished, let handle = fileHandle else {
            throw StreamingBackupError.invalidArchive("写入器已关闭")
        }
        try StreamingBackupZipConstants.validatePath(path)
        guard !seenPaths.contains(path) else {
            throw StreamingBackupError.duplicateEntryPath(path)
        }
        guard records.count < Self.maxEntryCount else {
            throw StreamingBackupError.tooManyEntries
        }
        guard data.count <= Int(UInt32.max) else {
            throw StreamingBackupError.entryTooLarge(path)
        }

        let nameData = Data(path.utf8)
        let entryTotalBytes = UInt64(30 + nameData.count) + UInt64(data.count)
        guard currentOffset + entryTotalBytes <= Self.maxArchiveBytes,
              currentOffset <= UInt64(UInt32.max) else {
            throw StreamingBackupError.archiveTooLarge
        }

        let localOffset = UInt32(currentOffset)
        let crc = ZipCRC32.compute(data)
        let size32 = UInt32(data.count)

        var header = Data(capacity: 30 + nameData.count)
        header.appendLE32(StreamingBackupZipConstants.localFileHeaderSignature)
        header.appendLE16(StreamingBackupZipConstants.versionNeeded)
        header.appendLE16(StreamingBackupZipConstants.utf8Flag)
        header.appendLE16(StreamingBackupZipConstants.storeMethod)
        header.appendLE16(0) // mod time
        header.appendLE16(0) // mod date
        header.appendLE32(crc)
        header.appendLE32(size32)
        header.appendLE32(size32)
        header.appendLE16(UInt16(nameData.count))
        header.appendLE16(0) // extra length
        header.append(nameData)

        try handle.write(contentsOf: header)
        if !data.isEmpty {
            let chunkSize = StreamingBackupZipConstants.chunkBytes
            var idx = data.startIndex
            while idx < data.endIndex {
                let end = data.index(idx, offsetBy: min(chunkSize, data.distance(from: idx, to: data.endIndex)))
                try handle.write(contentsOf: data[idx..<end])
                idx = end
            }
        }

        seenPaths.insert(path)
        records.append(CentralRecord(
            nameData: nameData,
            crc32: crc,
            size: size32,
            localHeaderOffset: localOffset
        ))
        currentOffset += entryTotalBytes
    }

    private func closeHandle() {
        if let handle = fileHandle {
            try? handle.close()
            fileHandle = nil
        }
    }
}

/// v2 流式 `.dogwalk` 读取器：仅解析 ZIP Central Directory 与轻量 `archive.json`，
/// 媒体文件按路径逐条定位按需读取并做 CRC32 校验，彻底消除整包读入内存峰值。
public final class StreamingBackupArchiveReader {
    public struct EntryInfo: Sendable, Hashable {
        public let path: String
        public let crc32: UInt32
        public let uncompressedSize: Int
        public let localHeaderOffset: UInt64
    }

    public let url: URL
    public let entriesByPath: [String: EntryInfo]
    private let centralDirectoryOffset: UInt64
    private var fileHandle: FileHandle?

    /// 快速检测前 4 字节是否为 ZIP Local File Header (`PK\x03\x04`)，不读取全文件。
    public static func isZipArchive(at url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let magic = try handle.read(upToCount: 4), magic.count == 4 else {
            return false
        }
        return Array(magic) == StreamingBackupZipConstants.localFileMagicBytes
    }

    public init(url: URL) throws {
        self.url = url
        let handle = try FileHandle(forReadingFrom: url)
        var keepOpen = false
        defer { if !keepOpen { try? handle.close() } }

        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else {
            throw StreamingBackupError.invalidArchive("文件过小")
        }
        guard fileSize <= StreamingBackupArchiveWriter.maxArchiveBytes else {
            throw StreamingBackupError.archiveTooLarge
        }

        // 只读取文件尾部最多 65,557 字节定位 EOCD
        let tailLength = min(fileSize, UInt64(65_535 + 22))
        let tailStart = fileSize - tailLength
        try handle.seek(toOffset: tailStart)
        guard let tailData = try handle.read(upToCount: Int(tailLength)), tailData.count == Int(tailLength) else {
            throw StreamingBackupError.invalidArchive("读取文件尾失败")
        }
        let tail = ZipByteView(tailData)

        var eocdRelOffset: Int?
        var cursor = tail.count - 22
        while cursor >= 0 {
            if tail.u32(at: cursor) == StreamingBackupZipConstants.endOfCentralDirectorySignature,
               let commentLen = tail.u16(at: cursor + 20),
               cursor + 22 + Int(commentLen) == tail.count {
                eocdRelOffset = cursor
                break
            }
            cursor -= 1
        }
        guard let eocdPos = eocdRelOffset else {
            throw StreamingBackupError.invalidArchive("未找到 ZIP 目录尾标识")
        }

        let eocdAbsOffset = tailStart + UInt64(eocdPos)
        guard let diskNum = tail.u16(at: eocdPos + 4),
              let cdDisk = tail.u16(at: eocdPos + 6),
              let diskEntries = tail.u16(at: eocdPos + 8),
              let totalEntries = tail.u16(at: eocdPos + 10),
              let cdSize32 = tail.u32(at: eocdPos + 12),
              let cdOffset32 = tail.u32(at: eocdPos + 16) else {
            throw StreamingBackupError.invalidArchive("EOCD 结构不完整")
        }
        guard diskNum == 0, cdDisk == 0, diskEntries == totalEntries else {
            throw StreamingBackupError.invalidArchive("不支持多分盘 ZIP")
        }
        guard Int(totalEntries) <= StreamingBackupArchiveWriter.maxEntryCount else {
            throw StreamingBackupError.tooManyEntries
        }
        let cdOffset = UInt64(cdOffset32)
        let cdSize = UInt64(cdSize32)
        guard cdSize <= 32 * 1024 * 1024, cdOffset + cdSize <= eocdAbsOffset else {
            throw StreamingBackupError.invalidArchive("Central Directory 越界")
        }

        try handle.seek(toOffset: cdOffset)
        guard let cdData = try handle.read(upToCount: Int(cdSize)), cdData.count == Int(cdSize) else {
            throw StreamingBackupError.invalidArchive("读取 Central Directory 失败")
        }
        let cd = ZipByteView(cdData)
        var parsed: [String: EntryInfo] = [:]
        parsed.reserveCapacity(Int(totalEntries))

        var pos = 0
        for _ in 0..<Int(totalEntries) {
            guard pos + 46 <= cd.count,
                  cd.u32(at: pos) == StreamingBackupZipConstants.centralDirectorySignature,
                  let method = cd.u16(at: pos + 10),
                  let crc = cd.u32(at: pos + 16),
                  let compSize = cd.u32(at: pos + 20),
                  let uncompSize = cd.u32(at: pos + 24),
                  let nameLen = cd.u16(at: pos + 28),
                  let extraLen = cd.u16(at: pos + 30),
                  let commentLen = cd.u16(at: pos + 32),
                  let localHeaderOffset32 = cd.u32(at: pos + 42) else {
                throw StreamingBackupError.invalidArchive("Central Directory 条目损坏")
            }

            // 严禁任何膨胀压缩，彻底免疫 ZIP Bomb
            guard method == StreamingBackupZipConstants.storeMethod else {
                throw StreamingBackupError.unsupportedCompression(method)
            }
            guard compSize == uncompSize else {
                throw StreamingBackupError.invalidArchive("STORE 条目压缩前后长度不一致")
            }

            let recordEnd = pos + 46 + Int(nameLen) + Int(extraLen) + Int(commentLen)
            guard recordEnd <= cd.count,
                  let path = cd.utf8String(at: pos + 46, length: Int(nameLen)) else {
                throw StreamingBackupError.invalidArchive("条目名称编码无效")
            }

            try StreamingBackupZipConstants.validatePath(path)
            guard parsed[path] == nil else {
                throw StreamingBackupError.duplicateEntryPath(path)
            }

            let sizeInt = Int(uncompSize)
            if path == StreamingBackupZipConstants.archiveJSONPath {
                guard sizeInt <= StreamingBackupArchiveWriter.maxArchiveJSONBytes else {
                    throw StreamingBackupError.entryTooLarge(path)
                }
            } else if path == StreamingBackupZipConstants.manifestJSONPath {
                guard sizeInt <= StreamingBackupArchiveWriter.maxManifestJSONBytes else {
                    throw StreamingBackupError.entryTooLarge(path)
                }
            } else {
                guard sizeInt <= StreamingBackupArchiveWriter.maxMediaEntryBytes else {
                    throw StreamingBackupError.entryTooLarge(path)
                }
            }

            let localOffset = UInt64(localHeaderOffset32)
            guard localOffset + 30 + UInt64(nameLen) <= cdOffset,
                  UInt64(uncompSize) <= cdOffset - localOffset else {
                throw StreamingBackupError.invalidArchive("条目数据区越界")
            }

            parsed[path] = EntryInfo(
                path: path,
                crc32: crc,
                uncompressedSize: sizeInt,
                localHeaderOffset: localOffset
            )
            pos = recordEnd
        }

        self.entriesByPath = parsed
        self.centralDirectoryOffset = cdOffset
        self.fileHandle = handle
        keepOpen = true
    }

    deinit {
        close()
    }

    public func close() {
        if let handle = fileHandle {
            try? handle.close()
            fileHandle = nil
        }
    }

    public func readManifest() throws -> StreamingBackupManifest? {
        guard let entry = entriesByPath[StreamingBackupZipConstants.manifestJSONPath] else {
            return nil
        }
        let data = try readEntryData(entry)
        return try DogWalkJSON.makeDecoder().decode(StreamingBackupManifest.self, from: data)
    }

    public func readEnvelope() throws -> DogWalkTransferEnvelope {
        guard let entry = entriesByPath[StreamingBackupZipConstants.archiveJSONPath] else {
            throw StreamingBackupError.missingEntry(StreamingBackupZipConstants.archiveJSONPath)
        }
        let data = try readEntryData(entry)
        return try DogWalkJSON.makeDecoder().decode(DogWalkTransferEnvelope.self, from: data)
    }

    public func readMediaEntry(path: String) throws -> Data {
        try StreamingBackupZipConstants.validatePath(path)
        guard path.hasPrefix(StreamingBackupZipConstants.mediaPrefix) else {
            throw StreamingBackupError.unsafeEntryPath(path)
        }
        guard let entry = entriesByPath[path] else {
            throw StreamingBackupError.missingEntry(path)
        }
        return try readEntryData(entry)
    }

    private func readEntryData(_ entry: EntryInfo) throws -> Data {
        guard let handle = fileHandle else {
            throw StreamingBackupError.invalidArchive("读取器已关闭")
        }

        try handle.seek(toOffset: entry.localHeaderOffset)
        guard let headerData = try handle.read(upToCount: 30), headerData.count == 30 else {
            throw StreamingBackupError.invalidArchive("本地头读取失败")
        }
        let header = ZipByteView(headerData)
        guard header.u32(at: 0) == StreamingBackupZipConstants.localFileHeaderSignature,
              let method = header.u16(at: 8),
              let localNameLen = header.u16(at: 26),
              let localExtraLen = header.u16(at: 28) else {
            throw StreamingBackupError.invalidArchive("本地头结构损坏")
        }
        guard method == StreamingBackupZipConstants.storeMethod else {
            throw StreamingBackupError.unsupportedCompression(method)
        }

        let dataStart = entry.localHeaderOffset + 30 + UInt64(localNameLen) + UInt64(localExtraLen)
        let dataEnd = dataStart + UInt64(entry.uncompressedSize)
        guard dataEnd <= centralDirectoryOffset else {
            throw StreamingBackupError.invalidArchive("条目内容越界")
        }

        try handle.seek(toOffset: dataStart)
        var result = Data()
        result.reserveCapacity(entry.uncompressedSize)
        var remaining = entry.uncompressedSize
        var crcStream = ZipCRC32.Stream()

        while remaining > 0 {
            let toRead = min(remaining, StreamingBackupZipConstants.chunkBytes)
            guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
                throw StreamingBackupError.invalidArchive("条目读取提前结束")
            }
            crcStream.update(chunk)
            result.append(chunk)
            remaining -= chunk.count
        }

        guard crcStream.finalize() == entry.crc32 else {
            throw StreamingBackupError.crcMismatch(entry.path)
        }
        return result
    }
}

import Foundation

/// 新旧 .dogwalk 共用同一个读写上限，GPX、XML 和其他外部文件仍限制在 100 MiB。
public enum TransferFile {
    public static let packageLimit = 128 * 1024 * 1024
    private static let externalLimit = 100 * 1024 * 1024

    public enum SizeError: LocalizedError {
        case package, external, record, multipleFiles

        public var errorDescription: String? {
            switch self {
            case .package: "这个文件超过 128 MiB。请在原设备上重新生成分卷备份。"
            case .external: "导入文件超过 100 MiB，请先拆分文件。"
            case .record: "单条记录超过 128 MiB，无法完整打包。请在备份时关闭「包含照片与头像」，并另存原图。"
            case .multipleFiles: "备份已分卷，请在「云同步与备份」中保存全部文件。"
            }
        }
    }

    public static func read(_ url: URL) throws -> Data {
        let package = url.pathExtension.lowercased() == "dogwalk"
        let limit = package ? packageLimit : externalLimit
        let error = package ? SizeError.package : .external
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        guard size <= limit else { throw error }
        try file.seek(toOffset: 0)

        // 文件提供者可能在读取时刷新内容。每次最多读 1 MiB，超限即停止。
        var data = Data()
        data.reserveCapacity(Int(size))
        while let chunk = try file.read(upToCount: min(1024 * 1024, limit - data.count + 1)), !chunk.isEmpty {
            guard chunk.count <= limit - data.count else { throw error }
            data.append(chunk)
        }
        return data
    }

    public static func write(_ data: Data, to url: URL) throws {
        let package = url.pathExtension.lowercased() == "dogwalk"
        guard data.count <= (package ? packageLimit : externalLimit) else {
            throw package ? SizeError.record : SizeError.external
        }
        try data.write(to: url, options: .atomic)
    }

    /// 在构造整条记录的 Base64 字符串前先检查，尤其是包含多个照片日记的旅行。
    public static func checkMediaSize<Media: Sequence>(_ media: Media) throws where Media.Element == Data {
        var available = packageLimit
        for photo in media {
            guard photo.count <= available else { throw SizeError.record }
            available -= (photo.count + 2) / 3 * 4
            guard available >= 0 else { throw SizeError.record }
        }
    }
}

/// 每个分卷都是独立的 v1 JSON 包。整条遛狗及其事件、整篇旅行及其日记始终同卷。
public final class BackupVolumeWriter {
    private let encoder: JSONEncoder
    private let limit: Int
    private let preferredSize: Int
    private let directory: URL
    private let empty: DogWalkTransferEnvelope
    private var volume: DogWalkTransferEnvelope
    private var byteCount: Int
    private var hasContent = false
    private var files: [URL] = []
    private var finished = false

    public init(
        settings: AppBackupSettingsDTO?,
        preferredSize: Int = 48 * 1024 * 1024,
        limit: Int = TransferFile.packageLimit
    ) throws {
        let encoder = DogWalkJSON.makeEncoder(prettyPrinted: false)
        encoder.outputFormatting.insert(.withoutEscapingSlashes)
        self.encoder = encoder
        self.limit = min(limit, TransferFile.packageLimit)
        self.preferredSize = min(preferredSize, self.limit)
        self.empty = DogWalkTransferEnvelope(isFullBackup: true)
        self.volume = empty
        self.volume.settings = settings
        self.hasContent = (settings != nil)
        self.byteCount = try encoder.encode(volume).count
        guard byteCount <= self.limit else { throw TransferFile.SizeError.record }
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    deinit {
        if !finished { try? FileManager.default.removeItem(at: directory) }
    }

    public func append<Item: Encodable>(_ item: Item, to field: WritableKeyPath<DogWalkTransferEnvelope, [Item]>) throws {
        let bytes = try encoder.encode(item).count
        // 初始大小已包括空数组的方括号。后续元素只多一个逗号。
        var added = bytes + (volume[keyPath: field].isEmpty ? 0 : 1)
        // 常规卷控制在 48 MiB 左右，减少恢复时的临时内存。允许单篇大型日记
        // 连同少量档案信息写入更大的分卷，但永远不得超过导入上限。
        let full = byteCount + added > limit
        let preferNewVolume = byteCount >= preferredSize / 4 && byteCount + added > preferredSize
        if full || preferNewVolume {
            let emptySize = try encoder.encode(empty).count
            guard emptySize + bytes <= limit else { throw TransferFile.SizeError.record }
            if hasContent {
                try flush()
                volume = empty
                byteCount = emptySize
                hasContent = false
                added = bytes
            } else if byteCount + added > limit {
                throw TransferFile.SizeError.record
            }
        }
        volume[keyPath: field].append(item)
        hasContent = true
        byteCount += added
    }

    private func flush() throws {
        let data = try encoder.encode(volume)
        guard data.count <= limit else { throw TransferFile.SizeError.record }
        let url = directory.appendingPathComponent("\(files.count).dogwalk")
        try TransferFile.write(data, to: url)
        files.append(url)
    }

    public func finish(includeMedia: Bool, singleFileOnly: Bool = false) throws -> [URL] {
        if singleFileOnly && !files.isEmpty { throw TransferFile.SizeError.multipleFiles }
        try flush()
        let kind = includeMedia ? "完整备份" : "无图备份"
        let name = "带狗去\(kind)-\(ChineseFormat.dayKey(empty.exportedAt))-\(directory.lastPathComponent.prefix(6))"
        let urls = try files.enumerated().map { index, file in
            let suffix = files.count == 1 ? "" : String(format: "-%03d-of-%03d", index + 1, files.count)
            let url = directory.appendingPathComponent("\(name)\(suffix).dogwalk")
            try FileManager.default.moveItem(at: file, to: url)
            return url
        }
        finished = true
        return urls
    }
}

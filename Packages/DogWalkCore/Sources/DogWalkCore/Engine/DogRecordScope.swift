import Foundation

/// 没有选择档案时可总览全部记录。选定一只狗时，只认记录上的 ID。
/// 旧档里的空 ID 可能来自已删除的档案，不能推断为当前唯一一只狗。
public struct DogRecordScope: Sendable {
    public let dogID: UUID?

    public init(_ dogID: UUID?) {
        self.dogID = dogID
    }

    public func includes(walkDogIDs: [UUID]) -> Bool {
        guard let dogID else { return true }
        return walkDogIDs.contains(dogID)
    }

    public func includes(eventDogID: UUID?) -> Bool {
        dogID == nil || eventDogID == dogID
    }
}

public extension DogWalkTransferEnvelope {
    /// 老版本的整库包没有 isFullBackup，预览和提交必须使用相同规则。
    var isBackupArchive: Bool {
        isFullBackup == true || settings != nil || (!dogs.isEmpty && !walkers.isEmpty)
    }

    /// 恢复备份时完整保留原始归属（包括空值）。手表单犬记录或用户指定单犬时才可补全。
    func eventOwner(_ event: WalkEventDTO, in walk: WalkRecordDTO?, overrideDogIDs: [UUID]?) -> UUID? {
        if let dogID = event.dogID { return dogID }
        guard !isBackupArchive else { return nil }
        if let overrideDogIDs, !overrideDogIDs.isEmpty {
            return overrideDogIDs.count == 1 ? overrideDogIDs.first : nil
        }
        guard let walk, walk.source == .watch, walk.dogIDs.count == 1 else { return nil }
        return walk.dogIDs.first
    }
}

import DogWalkCore
import Foundation
import SwiftData

/// 新打点与清单记录共用同一 ID。旧版分配了两个 ID，只在身份、场景、时间都吻合时关联。
@MainActor
enum SocialHistory {
    private static func matches(_ exposure: SocialExposureEntity, _ event: WalkEventEntity) -> Bool {
        event.type == .social && event.dogID == exposure.dogID && event.walkID == exposure.walkID
            && event.socialItemID == exposure.itemID
            && (event.id == exposure.id || event.timestamp == exposure.date)
    }

    static func linkedExposure(for event: WalkEventEntity, among exposures: [SocialExposureEntity]) -> SocialExposureEntity? {
        let candidates = exposures.filter { matches($0, event) }
        return candidates.first { $0.id == event.id } ?? (candidates.count == 1 ? candidates.first : nil)
    }

    static func linkedEvent(for exposure: SocialExposureEntity, among events: [WalkEventEntity]) -> WalkEventEntity? {
        let candidates = events.filter { matches(exposure, $0) }
        return candidates.first { $0.id == exposure.id } ?? (candidates.count == 1 ? candidates.first : nil)
    }

    static func update(_ exposure: SocialExposureEntity, reaction: SocialReaction, in context: ModelContext) throws {
        let events = try context.fetch(FetchDescriptor<WalkEventEntity>())
        let event = linkedEvent(for: exposure, among: events)
        let previousExposure = exposure.reactionRaw
        let previousEvent = event?.reactionRaw
        exposure.reaction = reaction
        event?.reaction = reaction
        do {
            try context.save()
        } catch {
            exposure.reactionRaw = previousExposure
            event?.reactionRaw = previousEvent
            throw error
        }
    }
}

import DogWalkCore
import Foundation
import Testing

@Suite("社会化快捷记录与达标统计")
struct SocialReactionTests {
    @Test("有重名的旧清单也能稳定同步至手表，保留内置项目归属")
    func duplicateCustomNames() {
        let a = SocialItemDTO(category: "人", title: "邮递员", builtin: false)
        let b = SocialItemDTO(category: "人", title: "邮递员", builtin: false)
        let reserved = SocialItemDTO(category: "人", title: "外卖骑手", builtin: false)
        let first = SocializationCatalog.watchCustomIDs(for: [a, b, reserved])
        #expect(first.count == 1)
        #expect(first["外卖骑手"] == nil)
        #expect(first == SocializationCatalog.watchCustomIDs(for: [reserved, b, a]))
    }

    @Test("未选择反应的接触即使重复三次也不会达标")
    func quickTaps() {
        let reactions = (0..<3).compactMap { _ in SocialReaction.recorded(for: .social, choice: nil) }
        #expect(reactions == [.pending, .pending, .pending])
        #expect(reactions.filter(\.isPositive).isEmpty)
        #expect(SocialReaction.recorded(for: .poop, choice: nil) == nil)
        #expect(SocialReaction.recorded(for: .note, choice: .curious) == nil)
    }

    @Test("历史反应维持原意，待确认与紧张都不计入正向次数")
    func explicitChoices() throws {
        let legacy = Data(#"["curious","afraid","calm"]"#.utf8)
        let decoded = try DogWalkJSON.makeDecoder().decode([SocialReaction].self, from: legacy)
        let all = decoded + [.pending]
        let reactions = all.compactMap { SocialReaction.recorded(for: .social, choice: $0) }
        #expect(reactions == [.curious, .afraid, .calm, .pending])
        #expect(reactions.filter(\.isPositive) == [.curious, .calm])
    }

    @Test("待确认反应可随打点和清单一起备份，旧事件缺少反应仍可读取")
    func backupRoundTrip() throws {
        let dog = UUID()
        let item = SocializationCatalog.builtinItems[0].id
        let event = WalkEventDTO(type: .social, dogID: dog, socialItemID: item, reaction: .pending)
        let legacy = WalkEventDTO(type: .social, dogID: dog, socialItemID: item)
        let exposure = SocialExposureDTO(id: event.id, dogID: dog, itemID: item, reaction: .pending)
        let backup = DogWalkTransferEnvelope(standaloneEvents: [event, legacy], socialExposures: [exposure])
        let data = try DogWalkJSON.makeEncoder().encode(backup)
        let result = try DogWalkJSON.makeDecoder().decode(DogWalkTransferEnvelope.self, from: data)
        #expect(result.socialExposures.first?.reaction == .pending)
        #expect(result.standaloneEvents.first?.id == result.socialExposures.first?.id)
        #expect(result.standaloneEvents.first?.reaction == .pending)
        let old = try #require(result.standaloneEvents.last)
        #expect(old.reaction == nil)
        #expect(SocialReaction.recorded(for: old.type, choice: old.reaction) == .pending)
    }

    @Test("传给旧版手机时留空反应，新版按待确认恢复")
    func watchCompatibility() throws {
        enum LegacyChoice: String, Codable { case calm, curious, afraid }
        struct LegacyEvent: Decodable { let id: UUID; let reaction: LegacyChoice? }
        let event = WalkEventDTO(type: .social, reaction: .pending)
        let bytes = try DogWalkJSON.makeEncoder().encode(event.forCompanion)
        let old = try DogWalkJSON.makeDecoder().decode(LegacyEvent.self, from: bytes)
        let new = try DogWalkJSON.makeDecoder().decode(WalkEventDTO.self, from: bytes)
        #expect(old.id == event.id && old.reaction == nil)
        #expect(SocialReaction.recorded(for: new.type, choice: new.reaction) == .pending)
        #expect(WalkEventDTO(type: .social, reaction: .curious).forCompanion.reaction == .curious)
    }
}

import Foundation
import Testing
@testable import DogWalkCore

@Suite("历史档案、单犬筛选与备份归属")
struct DogRecordScopeTests {
    private let a = UUID()
    private let b = UUID()
    private let now = Date()

    private func walk(_ ids: [UUID], source: WalkSource = .phone) -> WalkRecordDTO {
        WalkRecordDTO(
            startDate: now, endDate: now, activeSeconds: 60,
            distanceMeters: 40, source: source, dogIDs: ids
        )
    }

    @Test("只剩 B 时，B 的摘要不接收 A 或旧版无归属记录，全部历史仍包含它们")
    func remainingDog() {
        let walks = [walk([a]), walk([b]), walk([])]
        let events = [WalkEventDTO(type: .poop, timestamp: now, dogID: a),
                      WalkEventDTO(type: .poop, timestamp: now, dogID: b),
                      WalkEventDTO(type: .poop, timestamp: now)]
        let scope = DogRecordScope(b)
        #expect(walks.filter { scope.includes(walkDogIDs: $0.dogIDs) } == [walks[1]])
        #expect(events.filter { scope.includes(eventDogID: $0.dogID) } == [events[1]])
        for period in [StatsPeriod.week, .month, .all] {
            let report = WalkAnalyticsEngine.buildReport(walks: walks, events: events, dogID: b, period: period, referenceDate: now)
            #expect(report.totalWalks == 1)
            #expect(report.totalPoops == 1)
            let all = WalkAnalyticsEngine.buildReport(walks: walks, events: events, dogID: nil, period: period, referenceDate: now)
            #expect(all.totalWalks == 3)
            #expect(all.totalPoops == 3)
        }
    }

    @Test("整库往返保留多人同行、已删除档案和未归属打点，不将空归属指派给剩下的狗")
    func restore() throws {
        let removed = WalkEventDTO(type: .pee, dogID: a)
        let unassigned = WalkEventDTO(type: .poop)
        var shared = walk([b, a])
        shared.events = [removed, unassigned]
        let backup = DogWalkTransferEnvelope(
            isFullBackup: true, dogs: [DogProfileDTO(id: b, name: "B")],
            walks: [shared], standaloneEvents: [removed, unassigned]
        )
        let bytes = try DogWalkJSON.makeEncoder(prettyPrinted: false).encode(backup)
        let restored = try DogWalkJSON.makeDecoder().decode(DogWalkTransferEnvelope.self, from: bytes)
        let record = try #require(restored.walks.first)
        #expect(record.dogIDs == [b, a])
        #expect(record.events.map { restored.eventOwner($0, in: record, overrideDogIDs: nil) } == [a, nil])
        #expect(restored.standaloneEvents.map { restored.eventOwner($0, in: nil, overrideDogIDs: nil) } == [a, nil])
        let old = DogWalkTransferEnvelope(dogs: backup.dogs, walkers: [WalkerDTO(name: "我")])
        #expect(old.isBackupArchive)
        #expect(old.eventOwner(unassigned, in: walk([b], source: .watch), overrideDogIDs: nil) == nil)
    }

    @Test("单犬手表或显式单选可补全，多个候选时不猜测")
    func attribution() {
        let transfer = DogWalkTransferEnvelope()
        let event = WalkEventDTO(type: .pee)
        #expect(transfer.eventOwner(event, in: walk([a], source: .watch), overrideDogIDs: nil) == a)
        #expect(transfer.eventOwner(event, in: walk([a, b], source: .watch), overrideDogIDs: nil) == nil)
        #expect(transfer.eventOwner(event, in: walk([]), overrideDogIDs: [b]) == b)
        #expect(transfer.eventOwner(event, in: walk([]), overrideDogIDs: [b, a]) == nil)
        #expect(transfer.eventOwner(WalkEventDTO(type: .poop, dogID: a), in: walk([b]), overrideDogIDs: [b]) == a)
    }
}

extension DogRecordScopeTests {
    @Test func collarTotalsDoNotMixOwnerOrOtherDogs() {
        var metrics = DogCollarActivityMetrics(fusedDistanceMeters: 70, restSeconds: 15,
            walkSeconds: 30, trotSeconds: 10, sprintSeconds: 3, sprintCount: 1, maxSpeedMPS: 5)
        metrics.shakeSeconds = 2
        var solo = walk([a], source: .collar)
        solo.dogActivity = metrics
        var shared = walk([a,b])
        shared.dogActivity = metrics
        var known = walk([a,b], source: .watch)
        metrics.estimatedSteps = 100
        metrics.wearerID = b
        known.dogActivity = metrics
        var partial = walk([a])
        partial.dogDistanceMeters = 21
        func report(_ id: UUID?) -> WalkAnalyticsReport {
            WalkAnalyticsEngine.buildReport(walks: [solo, shared, known, partial], events: [],
                                            dogID: id, period: .week, referenceDate: now)
        }
        #expect(report(a).collar.meters == 70)
        #expect(report(a).collar.measuredSteps == 0)
        #expect(report(a).collar.partial == 1)
        #expect(report(b).collar.steps == 100)
        #expect(report(nil).collar.sessions == 3)
        #expect(report(nil).collar.recorded == 180)
        #expect(report(nil).totalDistanceMeters == 120)
        #expect(report(nil).dailyBuckets.last?.distanceMeters == 120)
    }
}

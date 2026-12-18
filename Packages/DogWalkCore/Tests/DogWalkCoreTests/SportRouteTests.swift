import Foundation
import Testing
@testable import DogWalkCore

@Suite("运动模式定位与手表补点")
struct SportRouteTests {
    private func fix(_ s: Int, _ meters: Double, _ accuracy: Double = 4) -> RoutePoint {
        RoutePoint(timestampOffsetSeconds: Double(s), latitude: 1 + meters / 111_200,
                   longitude: 1, horizontalAccuracy: accuracy)
    }

    @Test func slowWalkRecordsFixesWithoutLosingDistance() {
        var route = SportRoute()
        var samples: [RoutePoint] = []
        var meters = 0.0
        for t in 0...150 {
            let p = fix(t, Double(t) * 0.5)
            if let d = route.accept(p, after: samples.last, speed: 0.5) {
                samples.append(p)
                meters += d
            }
        }
        #expect(abs(meters - 75) < 3)
        #expect(samples.count >= 30)
        #expect(zip(samples, samples.dropFirst()).allSatisfy { $1.timestampOffsetSeconds - $0.timestampOffsetSeconds <= 5 })
    }

    @Test func stationaryDriftDoesNotAccumulate() {
        var route = SportRoute()
        var samples: [RoutePoint] = []
        for t in 0...160 {
            let p = fix(t, Double(t % 7))
            if let delta = route.accept(p, after: samples.last, speed: 0) {
                #expect(delta == 0)
                samples.append(p)
            }
        }
        #expect(samples.count == 33)
    }

    @Test func spikesAndBreaks() {
        var route = SportRoute()
        let start = fix(0, 0)
        #expect(route.accept(start, after: nil) == 0)
        #expect(route.accept(fix(5, 41), after: start) == nil)
        #expect(route.accept(fix(4, 1, 38), after: start) == nil)
        #expect(route.accept(fix(4, 15), after: start, resumedAt: 5) == nil)
        #expect(route.accept(fix(6, 60), after: start, resumedAt: 5) == 0)
        #expect(route.accept(fix(120, 200), after: start) == 0)
    }

    @Test func phoneFillsOnlyBoundedContinuousGaps() {
        let watch = [fix(0,0), fix(90,90)]
        let phone = (0...90).map { fix($0,Double($0)) }
        #expect(SportRoute.fused(watch: watch, phone: phone, breaks: []) == phone)
        #expect(SportRoute.fused(watch: watch, phone: phone, breaks: [30]) == watch)
        #expect(SportRoute.fused(watch: watch, phone: Array(phone.suffix(30)), breaks: []) == watch)
        let home = (0...90).map { fix($0,0) }
        #expect(SportRoute.fused(watch: watch, phone: home, breaks: []) == watch)
        let far = (0...90).map { fix($0, 300) }
        #expect(SportRoute.fused(watch: watch, phone: far, breaks: []) == watch)
        var spike = phone
        spike[30] = fix(30,90)
        #expect(SportRoute.fused(watch: watch, phone: spike, breaks: []) == watch)
    }

    @Test func companionMessagesRemainCompatible() throws {
        let old = Data(#"{"kind":"watchState","state":"recording"}"#.utf8)
        var payload = try DogWalkJSON.makeDecoder().decode(MirrorWalkLivePayload.self, from: old)
        #expect(payload.sportRecording == nil)
        payload.sportRecording = true
        payload.sentAt = Date(timeIntervalSince1970: 1800000000)
        let bytes = try DogWalkJSON.makeEncoder(prettyPrinted: false).encode(payload)
        let decoded = try DogWalkJSON.makeDecoder().decode(MirrorWalkLivePayload.self, from: bytes)
        #expect(decoded.sportRecording == true && decoded.sentAt == payload.sentAt)
    }
}

extension SportRouteTests {
    @Test func watchIDsAndUnknownFallback() {
        for n in 1...4 { #expect(WatchFamily(machine: "Watch7,\(n)") == .s9) }
        for n in 8...11 { #expect(WatchFamily(machine: "Watch7,\(n)") == .s10) }
        #expect(WatchFamily(machine: "Watch6,18") == .ultra)
        #expect(WatchFamily(machine: "Watch7,5") == .ultra2)
        #expect(WatchFamily(machine: "Watch7,12") == .ultra3)
        #expect(WatchFamily(machine: "Watch88,1") == .unknown)
    }

    @Test func bothOwnersUseBetterFixAndPreserveTime() {
        let accurate = (0...30).map { fix($0, Double($0)) }
        let biased = (0...30).map { fix($0, Double($0) + 6, 12) }
        for family in [WatchFamily.ultra, .s9, .s10, .unknown] {
            let fromPhone = SportRoute.fused(watch: accurate, phone: biased, breaks: [], family: family, watchOwnsWalk: false)
            let fromWatch = SportRoute.fused(watch: biased, phone: accurate, breaks: [], family: family)
            for route in [fromPhone, fromWatch] {
                #expect(route.map(\.timestampOffsetSeconds) == biased.map(\.timestampOffsetSeconds))
                #expect(abs(route[8].latitude - accurate[8].latitude) * 111_200 < 2)
                #expect(route[8].horizontalAccuracy == biased[8].horizontalAccuracy)
            }
            #expect(SportRoute.fused(watch: accurate, phone: biased, breaks: [], family: family) == accurate)
        }
    }

    @Test func watchBiasIsSmallAndDoesNotOverrideAccuracy() {
        let watch = (0...16).map { fix($0, Double($0)) }
        let phone = (0...16).map { fix($0, Double($0) + 4) }
        let ultra = SportRoute.fused(watch: watch, phone: phone, breaks: [], family: .ultra)
        let regular = SportRoute.fused(watch: watch, phone: phone, breaks: [], family: .s10)
        #expect(watch[8].latitude < ultra[8].latitude && ultra[8].latitude < regular[8].latitude)
        #expect(abs(ultra[8].latitude - regular[8].latitude) * 111_200 < 0.5)
    }

    @Test func rejectSeparatedPausedOrSpikingCompanion() {
        let walk = (0...30).map { fix($0, Double($0)) }
        let home = (0...30).map { fix($0, 0) }
        #expect(SportRoute.fused(watch: walk, phone: home, breaks: []) == walk)
        var other = (0...30).map { fix($0, Double($0) + 2) }
        other[10] = fix(10, 18)
        let route = SportRoute.fused(watch: walk, phone: other, breaks: [21])
        #expect(route[10] == walk[10])
        #expect(route[20] == walk[20])
        #expect(route[21] == walk[21])
        #expect(route[3] != walk[3])
    }

    @Test func watchRepairsPhoneGapButNeverPause() {
        let watch = (0...90).map { fix($0, Double($0)) }
        let phone = [watch[0], watch[90]]
        #expect(SportRoute.fused(watch: watch, phone: phone, breaks: [], watchOwnsWalk: false) == watch)
        #expect(SportRoute.fused(watch: watch, phone: phone, breaks: [22, 67], watchOwnsWalk: false) == phone)
    }

    @Test func leasesRejectLateStartAndOldWalk() throws {
        let t = Date(timeIntervalSince1970: 1_800_000_000.456)
        let id = UUID()
        let start = SportLease(id: id, start: t, issued: t, running: true)
        let stop = SportLease(id: id, start: t, issued: t + 1, running: false)
        let copy = try JSONDecoder().decode(SportLease.self, from: JSONEncoder().encode(start))
        #expect(copy.supersedes(nil, now: t))
        #expect(stop.supersedes(copy, now: t + 2))
        #expect(!copy.supersedes(stop, now: t + 2))
        #expect(!copy.supersedes(nil, now: t + 14))
        #expect(!SportLease(id: UUID(), start: t - 60, issued: t + 3, running: true).supersedes(stop, now: t + 3))
    }

    @Test func batchesDeduplicateAndRespectResume() throws {
        let t = Date(timeIntervalSince1970: 1_800_000_000.456)
        let id = UUID()
        let resumed = SportLease(id: id, start: t, issued: t + 6, running: true)
        let points = (0...12).map { fix($0, Double($0)) }
        var buffer: [RoutePoint] = []
        let stale = SportFixBatch(id: UUID(), family: .s9, points: points)
        stale.append(to: &buffer, lease: resumed, now: t + 10)
        #expect(buffer.isEmpty)
        let batch = SportFixBatch(id: id, family: .s10, points: points)
        let decoded = try JSONDecoder().decode(SportFixBatch.self, from: JSONEncoder().encode(batch))
        decoded.append(to: &buffer, lease: resumed, now: t + 40)
        #expect(buffer.isEmpty)
        decoded.append(to: &buffer, lease: resumed, now: t + 13)
        decoded.append(to: &buffer, lease: resumed, now: t + 14)
        #expect(buffer == Array(points[6...]))
    }
}

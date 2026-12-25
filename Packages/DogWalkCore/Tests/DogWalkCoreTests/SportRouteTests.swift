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

extension SportRouteTests {
    @Test func pulseIsLocalToActiveSegmentAndDeduplicated() throws {
        let now = Date(timeIntervalSince1970: 1800000000)
        let id = UUID(), start = now.addingTimeInterval(-40)
        var lease = SportLease(id: id, start: start, issued: now.addingTimeInterval(-10), running: true)
        var data = SportFixBatch(id: id, family: .unknown, points: [])
        let old = try JSONDecoder().decode(SportFixBatch.self, from: JSONEncoder().encode(data))
        #expect(old.pulse == nil)
        var avg = WalkPulseAverage()
        data.pulse = WatchPulse(time: now.addingTimeInterval(-4), bpm: 100)
        avg.ingest(data, lease: lease, now: now)
        lease.heartMode = .localOnly
        avg.ingest(data, lease: lease, now: now)
        #expect(avg.mean == nil)
        lease.heartMode = .outdoorWalking
        var wrong = SportFixBatch(id: UUID(), family: .s9, points: [])
        wrong.pulse = WatchPulse(time: now, bpm: 150)
        avg.ingest(wrong, lease: lease, now: now)
        for (offset, value) in [(-12, 77), (-4, 100), (-4, 110), (-3, 0), (-9, 125), (0, 140), (10, 145)] {
            data.pulse = WatchPulse(time: now.addingTimeInterval(Double(offset)), bpm: Double(value))
            avg.ingest(data, lease: lease, now: now)
        }
        #expect(avg.count == 2)
        #expect(avg.mean == 120)
    }

    @Test func countOnlyActualRouteContributions() {
        let full = (0...15).map { fix($0,Double($0)) }
        let gap = [full[0], full[15]]
        #expect(SportRoute.fusion(watch: gap, phone: full, breaks: []).used == 14)
        #expect(SportRoute.fusion(watch: full, phone: gap, breaks: [], watchOwnsWalk: false).used == 14)
        #expect(SportRoute.fusion(watch: gap, phone: full, breaks: [5]).used == 0)
        #expect(SportRoute.fusion(watch: full, phone: [], breaks: []).used == 0)
        let far = (0...15).map { fix($0,Double($0+100)) }
        #expect(SportRoute.fusion(watch: full, phone: far, breaks: []).used == 0)
    }
}

extension SportRouteTests {
    @Test func retryOnlyUnansweredWatchLaunches() {
        let t = Date(timeIntervalSince1970: 1800000000)
        var lease = SportLease(id: UUID(), start: t, issued: t, running: true)
        var state = WatchLaunchAttempts()
        func wake(_ reachable: Bool, _ offset: TimeInterval) -> Bool {
            state.shouldWake(for: lease, reachable: reachable, now: t + offset)
        }
        lease.heartMode = .localOnly
        #expect(!wake(false, 0))
        lease.heartMode = .outdoorWalking
        #expect(!wake(true, 0))
        #expect(wake(false, 0))
        #expect(!wake(false, 15))
        #expect(wake(true, 20))
        state.received(at: t+23)
        #expect(!wake(true, 45))
        #expect(wake(false, 55))
        #expect(!wake(false, 120))
    }

    @Test func cumulativeEnergyHandlesDuplicatesRestartsAndPauses() throws {
        let t = Date(timeIntervalSince1970: 1800000000)
        var lease = SportLease(id: UUID(), start: t, issued: t, running: true)
        var batch = SportFixBatch(id: lease.id, family: .s10, points: [])
        var totals = WalkEnergy()
        let first = WatchEnergy(start: t+1, through: t+9, kilocalories: 0.8)
        batch.energy = first
        let copy = try JSONDecoder().decode(SportFixBatch.self, from: JSONEncoder().encode(batch))
        #expect(copy.energy == first)
        lease.heartMode = .localOnly
        totals.ingest(copy, lease: lease, now: t+10)
        #expect(totals.segments.isEmpty)
        lease.heartMode = .otherProtectVO2
        totals.ingest(copy, lease: lease, now: t+10)
        totals.ingest(copy, lease: lease, now: t+11)
        for (start, end, kcal) in [(1.0,15.0,1.5),(1,14,2),(1,16,1),(13,20,4),(15,16,0),(17,20,0.5)] {
            batch.energy = WatchEnergy(start: t+start, through: t+end, kilocalories: kcal)
            totals.ingest(batch, lease: lease, now: t+21)
        }
        var wrong = SportFixBatch(id: UUID(), family: .s9, points: [])
        wrong.energy = WatchEnergy(start: t+21, through: t+25, kilocalories: 10)
        totals.ingest(wrong, lease: lease, now: t+25)
        var resumed = SportLease(id: lease.id, start: t, issued: t+30, running: true)
        resumed.heartMode = .otherProtectVO2
        batch.energy = wrong.energy
        totals.ingest(batch, lease: resumed, now: t+33)
        batch.energy = WatchEnergy(start: t+31, through: t+33, kilocalories: 0.2)
        totals.ingest(batch, lease: resumed, now: t+70)
        #expect(totals.segments.map(\.kilocalories) == [1.5, 0.5])
        totals.ingest(batch, lease: resumed, now: t+35)
        #expect(totals.segments.map(\.kilocalories) == [1.5, 0.5, 0.2])
    }

    @Test func healthWindowRejectsManualSamplesAndPauseOverlap() {
        let t = Date(timeIntervalSince1970: 1800000000)
        let window = WalkHealthWindow(start: t, end: t+60, pauses: [.init(start: t+20, end: t+30)])
        #expect(window.includes(t, t+20))
        #expect(!window.includes(t+20, t+20))
        #expect(!window.includes(t+18, t+31))
        #expect(!window.includes(t+25, t+26))
        #expect(window.includes(t+30, t+30))
        #expect(window.includes(t+30, t+60))
        #expect(!window.includes(t+60, t+60))
        #expect(!window.includes(t-2, t+1))
        #expect(!window.includes(t, t, manual: true))
        #expect(WalkHealthWindow.isWatch(product: "Watch8,1", model: nil))
        #expect(WalkHealthWindow.isWatch(product: nil, model: "Apple Watch"))
        #expect(!WalkHealthWindow.isWatch(product: "iPhone19,7", model: nil))
    }

    @Test func backgroundContextLeaseAndLockedRecovery() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let id = UUID()
        var active = SportLease(id: id, start: t, issued: t, running: false)
        active.heartMode = .otherProtectVO2
        active.phoneState = MirrorWalkLivePayload(kind: .watchState, walkID: id, state: "recording")
        // Background applicationContext accepts up to 35s cold-launch lag, rejects stale cache.
        #expect(active.supersedes(nil, now: t + 20, maxAge: 35))
        #expect(!active.supersedes(nil, now: t + 45, maxAge: 35))

        // Delayed "ended" lease delivered via applicationContext still terminates matching active walk.
        var ended = SportLease(id: id, start: t, issued: t + 5, running: false)
        ended.phoneState = MirrorWalkLivePayload(kind: .watchState, walkID: id, state: "ended")
        #expect(ended.supersedes(active, now: t + 180, maxAge: 35))
        #expect(!ended.supersedes(nil, now: t + 180, maxAge: 35))

        // Recovery cooldown reset allows an immediate wake retry once Watch unlocks or delivery fails.
        var attempts = WatchLaunchAttempts()
        var wakeSeg = SportLease(id: id, start: t, issued: t, running: true)
        wakeSeg.heartMode = .otherProtectVO2
        func tryWake(_ offset: TimeInterval) -> Bool {
            attempts.shouldWake(for: wakeSeg, reachable: false, now: t + offset)
        }
        #expect(tryWake(0))
        #expect(!tryWake(5))
        attempts.resetCooldownForRecovery()
        #expect(tryWake(5))
    }

    @Test func watchEnergyChunksSurvivePocketDropoutAndClockSkew() throws {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let id = UUID()
        var lease = SportLease(id: id, start: t, issued: t, running: true)
        lease.heartMode = .otherProtectVO2
        // Watch clock is 1.2s behind iPhone clock, and iPhone missed live packets for 20 minutes
        // until Watch flushed all 20 fine-grained 60s chunks right before finish.
        let chunks = (0..<20).map { i in
            WatchEnergy(start: t - 1.2 + Double(i * 60), through: t - 1.2 + Double((i + 1) * 60), kilocalories: 4.5)
        }
        var batch = SportFixBatch(id: id, family: .ultra4, points: [])
        batch.energyChunks = chunks
        batch.sessionAverageHeartRate = 113.4
        let decoded = try JSONDecoder().decode(SportFixBatch.self, from: JSONEncoder().encode(batch))
        #expect(decoded.energyChunks?.count == 20)
        #expect(decoded.sessionAverageHeartRate == 113.4)

        var energy = WalkEnergy()
        energy.ingest(decoded, lease: lease, now: t + 1200)
        // Re-ingesting the same full chunk list must deduplicate completely.
        energy.ingest(decoded, lease: lease, now: t + 1201)
        #expect(energy.increments.count == 20)
        #expect(abs(energy.increments.reduce(0) { $0 + $1.kilocalories } - 90.0) < 0.001)

        // Even if Apple Health already synced the first 2 minutes passively (10 kcal),
        // the remaining 18 fine-grained chunks are preserved without proration or loss.
        let normalized = energy.increments.map { seg in
            WatchEnergy(start: max(t, seg.start), through: min(t + 1200, seg.through), kilocalories: seg.kilocalories)
        }
        let window = WalkHealthWindow(start: t, end: t + 1200, pauses: [])
        let existing = [DateInterval(start: t, end: t + 118)]
        let coverage = WalkEnergy.uncovered(normalized, existing: existing, window: window)
        #expect(coverage.additions.count == 18)
        #expect(abs(coverage.additions.reduce(0) { $0 + $1.kilocalories } - 81.0) < 0.001)
    }
}

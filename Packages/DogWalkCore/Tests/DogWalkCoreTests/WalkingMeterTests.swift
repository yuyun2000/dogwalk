import Foundation
import Testing
@testable import DogWalkCore

@Suite("地下室计步与手机主记录")
struct WalkingMeterTests {
    let t = Date(timeIntervalSince1970: 1000)

    @Test func underground() {
        var interval = WalkingInterval(start: t)
        interval.update(through: t + 10, steps: 15, meters: 11)
        interval.update(through: t + 30, steps: 50, meters: 36)
        interval.update(through: t + 20, steps: 35, meters: 27)
        let result = interval.reading(at: t + 30)
        #expect(result.steps == 50 && result.distance == 36 && result.estimated)
    }

    @Test func pausedInterval() {
        var first = WalkingInterval(start: t)
        first.end = t + 20
        first.update(through: t + 20, steps: 30, meters: nil)
        first.update(through: t + 50, steps: 70, meters: 49)
        var second = WalkingInterval(start: t + 60)
        second.update(through: t + 80, steps: 30, meters: 20)
        #expect(first.reading(at: t + 80).distance + second.reading(at: t + 80).distance == 41)
    }

    @Test func gpsWithMotion() {
        var interval = WalkingInterval(start: t)
        for i in 0...10 {
            interval.fix(at: t + Double(i * 5), meters: i == 0 ? 0 : 6, accuracy: 5)
        }
        #expect(interval.reading(at: t + 50).distance == 60)
        interval.update(through: t + 50, steps: 82, meters: 55)
        let result = interval.reading(at: t + 50)
        #expect(!result.estimated && result.distance == 60)
        interval.fix(at: t + 150, meters: 90, accuracy: 12)
        interval.update(through: t + 150, steps: 204, meters: 150)
        #expect(interval.reading(at: t + 150).distance == 150)
    }

    @Test func drift() {
        var interval = WalkingInterval(start: t)
        interval.fix(at: t, meters: 0, accuracy: 20)
        interval.fix(at: t + 6, meters: 13, accuracy: 22)
        interval.update(through: t + 6, steps: 0, meters: nil)
        #expect(interval.reading(at: t + 6).distance == 0)
    }

    @Test func remote() throws {
        let id = UUID()
        let pause = WatchRemoteAction(walkID: id, command: .togglePause, pauseRequested: true, issued: t)
        var gate = RemoteActionGate()
        let wrong = gate.accept(pause, walkID: UUID(), now: t)
        let applied = gate.accept(pause, walkID: id, now: t)
        let duplicate = gate.accept(pause, walkID: id, now: t)
        #expect(!wrong && applied && !duplicate)
        let late = WatchRemoteAction(walkID: id, command: .endWalk, issued: t)
        let expired = gate.accept(late, walkID: id, now: t + 20)
        #expect(!expired)
        let mark = WatchRemoteAction(walkID: id, command: .logEvent,
            event: WalkEventDTO(walkID: id, type: .pee, timestamp: t), issued: t)
        let once = gate.accept(mark, walkID: id, now: t)
        let twice = gate.accept(mark, walkID: id, now: t)
        #expect(once && !twice)
        var lease = SportLease(id: id, start: t, issued: t + 5, running: false)
        lease.phoneState = MirrorWalkLivePayload(kind: .watchState, walkID: id, state: "paused")
        lease.phoneState?.stepCount = 7
        let decoded = try JSONDecoder().decode(SportLease.self, from: JSONEncoder().encode(lease))
        #expect(decoded.phoneState?.stepCount == 7 && decoded.phoneState?.state == "paused")
    }

    @Test func localHistory() throws {
        let dto = WalkRecordDTO(startDate: t, endDate: t + 60, activeSeconds: 60,
                                distanceMeters: 56, stepCount: 82, estimatedDistance: true, source: .watch)
        let decoded = try JSONDecoder().decode(WalkRecordDTO.self, from: JSONEncoder().encode(dto))
        #expect(decoded.stepCount == 82 && decoded.estimatedDistance == true && decoded.points.isEmpty)
        #expect(PrivacyRedactor.redact(walk: decoded, settings: .init()).stepCount == nil)
    }

    @Test func gpsWithMissingStepsAndBacktrackingJitter() {
        for dt in [5, 30] {
            var track = WalkingInterval(start: t)
            var jitter = WalkingInterval(start: t)
            for seconds in stride(from: 0, through: 120, by: dt) {
                let date = t + Double(seconds)
                let meters = seconds == 0 ? 0 : Double(dt)
                track.fix(at: date, meters: meters, accuracy: 5,
                          coordinate: .init(latitude: Double(seconds) / 111200, longitude: 0))
                jitter.fix(at: date, meters: seconds == 0 ? 0 : 5, accuracy: 5,
                           coordinate: .init(latitude: seconds.isMultiple(of: 10) ? 0 : 0.000045, longitude: 0))
            }
            #expect(track.reading(at: t+120).distance == 120)
            for steps in [0, 10, 170] {
                track.update(through: t+120, steps: steps, meters: nil)
                #expect(track.reading(at: t+120).distance == 120)
            }
            jitter.update(through: t+120, steps: 0, meters: nil)
            #expect(jitter.reading(at: t+120).distance == 0)
        }
    }

    @Test func normalSecondWalk() {
        let id = UUID()
        var end = SportLease(id: id, start: t, issued: t+60, running: false)
        end.phoneState = MirrorWalkLivePayload(kind: .watchState, walkID: id, state: "ended")
        var next = SportLease(id: UUID(), start: t+120, issued: t+120, running: false)
        next.phoneState = MirrorWalkLivePayload(kind: .watchState, walkID: next.id, state: "recording")
        #expect(next.supersedes(end, now: t+120))
        #expect(!end.supersedes(next, now: t+120))
        next.phoneState?.walkID = id
        #expect(!next.supersedes(end, now: t+120))
    }

    @Test func energyDoesNotDoubleCountOrProrate() {
        var lease = SportLease(id: UUID(), start: t, issued: t, running: true)
        lease.heartMode = .otherProtectVO2
        var batch = SportFixBatch(id: lease.id, family: .s10, points: [])
        var live = WalkEnergy()
        for minute in 1...30 {
            let through = t + Double(minute * 60)
            batch.energy = .init(start: t, through: through, kilocalories: Double(minute * 3))
            live.ingest(batch, lease: lease, now: through)
        }
        let window = WalkHealthWindow(start: t, end: t+1800, pauses: [])
        let sample = DateInterval(start: t+60, duration: 60)
        let result = WalkEnergy.uncovered(live.increments, existing: [sample], window: window)
        #expect(result.additions.reduce(0) { $0 + $1.kilocalories } == 87)
        #expect(!result.partial)
        let ambiguous = WalkEnergy.uncovered(live.segments, existing: [sample], window: window)
        #expect(ambiguous.partial && ambiguous.additions.isEmpty)
    }
}

import Foundation
import Testing
@testable import DogWalkCore

@Suite("足迹筛选与地图展示")
struct FootprintMapTests {
    @Test func localDaysAndDogs() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let dog = UUID()
        func walk(_ seconds: Double, _ id: UUID) -> WalkRecordDTO {
            let t = today.addingTimeInterval(seconds)
            return WalkRecordDTO(startDate: t, endDate: t.addingTimeInterval(120), activeSeconds: 120,
                                 distanceMeters: 120, source: .watch, dogIDs: [id])
        }
        let a = walk(-1, dog), b = walk(0, dog), c = walk(86399, dog), d = walk(86400, UUID())
        let walks = [a, b, c, d]
        #expect(FootprintPeriod.day(today).select(walks, dogID: nil, calendar: calendar) == [c,b])
        #expect(FootprintPeriod.range(c.startDate, a.startDate).select(walks, dogID: nil, calendar: calendar) == [c,b,a])
        #expect(FootprintPeriod.latest.select(walks, dogID: dog) == [c])
        #expect(FootprintPeriod.recent(2).select(walks, dogID: dog, now: today, calendar: calendar) == [c,b,a])
    }

    private func point(_ seconds: Double, _ meters: Double, accuracy: Double = 5) -> RoutePoint {
        RoutePoint(timestampOffsetSeconds: seconds, latitude: 0.00001 + meters / 111_200,
                   longitude: 1, horizontalAccuracy: accuracy)
    }

    @Test func noBridgeOverGapsOrJumps() {
        let raw = [point(0, 0), point(5, 6), point(8, 51), point(10, 9), point(13, 15),
                   point(73, 24), point(77, 29), point(78, 30, accuracy: 38)]
        let segments = FootprintMap.segments(raw)
        #expect(segments.map(\.count) == [2,2,2])
        #expect(raw.count == 8)
        #expect(FootprintMap.segments([point(0,0),point(1,1)]).isEmpty)
        #expect(FootprintMap.segments([point(0,0),point(0,8)]).count == 1)
    }

    @Test func minuteWindowClipsOverlappingWalk() {
        let start = Date(timeIntervalSince1970: 1800000000)
        let period = FootprintPeriod.minutes(start.addingTimeInterval(84), start.addingTimeInterval(60))
        let walk = WalkRecordDTO(startDate: start, endDate: start.addingTimeInterval(130),
                                 activeSeconds: 130, distanceMeters: 100, source: .phone)
        #expect(period.select([walk], dogID: nil) == [walk])
        let points = [point(59,0), point(60,5), point(119,10), point(120,15)]
        #expect(period.visiblePoints(points, start: start) == Array(points[1...2]))
    }

    @Test func eachWalkVotesOncePerCell() {
        var map = FootprintCoverage()
        let points = [point(0,0), point(5,8)]
        map.addWalk([points, points])
        #expect(map.cells.map(\.visits) == [1])
        map.addWalk([points])
        #expect(map.cells.map(\.visits) == [2])
    }
}

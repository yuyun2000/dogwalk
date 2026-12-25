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

    @Test func labelNeedsRepeatedEvidenceAndPreservesManualNames() throws {
        #expect(WalkNaming.agreedPlace(["滨江大道", "滨江大道"]) == nil)
        #expect(WalkNaming.agreedPlace(["公园路28号", "公园路28号"]) == nil)
        #expect(WalkNaming.agreedPlace(["滨江公园", "滨江大道"]) == nil)
        #expect(WalkNaming.agreedPlace(["滨江公园", "滨江大道", "滨江公园"]) == "滨江公园")
        #expect(WalkNaming.displayPlace("滨江大道", manual: true) == "滨江大道")
        let record = WalkRecordDTO(startDate: .now, endDate: .now, activeSeconds: 1, distanceMeters: 0,
                                   source: .phone, placeName: "滨江大道", placeEdited: true)
        let copy = try JSONDecoder().decode(WalkRecordDTO.self, from: JSONEncoder().encode(record))
        #expect(copy.placeEdited == true)
        #expect(copy.placeName == "滨江大道")
    }

    @Test func namingIgnoresIsolatedFixAndStationaryDuplicates() {
        let pts = [point(0, -500, accuracy: 50)] + (1...17).map { point(Double($0)*5, Double($0)*10) }
        let anchors = WalkNaming.anchors(pts, speedLimit: 5)
        #expect(anchors.count == 3)
        #expect(anchors.allSatisfy { $0.latitude > 0 })
        #expect(WalkNaming.anchors([point(0,0),point(1,1),point(2,0)], speedLimit: 5).isEmpty)
    }

    @Test func eventCannotUseAPreviousSegmentOrBadFix() {
        let t = Date()
        #expect(WalkEventLocation.usable(t, accuracy: 5, since: t, now: t))
        #expect(!WalkEventLocation.usable(t, accuracy: 19, since: t, now: t))
        #expect(!WalkEventLocation.usable(t, accuracy: 4, since: nil, now: t))
        #expect(!WalkEventLocation.usable(t, accuracy: 4, since: t.addingTimeInterval(2), now: t.addingTimeInterval(3)))
        #expect(!WalkEventLocation.usable(t, accuracy: 4, since: t, now: t.addingTimeInterval(13)))
    }

    @Test func finderRequiresExplicitRemovalAndFitsMinimumWrite() {
        #expect(CollarFinder.packet(nil) == Data([0]))
        #expect(CollarFinder.packet("") == nil)
        #expect(CollarFinder.packet("+1 (202) 555-0147") == Data([1] + Array("+12025550147".utf8)))
        #expect(CollarFinder.packet("+123456789012345")?.count == 17)
        for bad in ["123456", "1234567890123456", "1+2345678", "5550188\n", "＊12345678"] {
            #expect(CollarFinder.packet(bad) == nil)
        }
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

@Test func familiarRouteReturnDays() {
    var map = FamiliarRoutes()
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    func line(_ longitude: Double, count: Int = 20) -> [RoutePoint] {
        (0...count).map { i in
            RoutePoint(timestampOffsetSeconds: Double(i) * 5, latitude: 30 + Double(i) * 0.00009,
                       longitude: longitude, horizontalAccuracy: 4)
        }
    }
    map.addWalk([], start: date)
    #expect(map.days.isEmpty)
    map.addWalk([line(120), Array(line(120).reversed())], start: date)
    map.addWalk([line(120.00003)], start: date+60)
    #expect(map.newOnLatest.isEmpty)
    #expect(map.days.count == 1 && map.stops.allSatisfy { $0.days.count == 1 })
    map.addWalk([line(120.00004, count: 30)], start: date+86400)
    #expect(map.days.count == 2)
    #expect(map.stops.filter { $0.days.count == 2 }.count >= 8)
    #expect(!map.newOnLatest.isEmpty)
    #expect(map.latestWalk.filter { map.stops[$0].days.count == 1 }.allSatisfy { map.stops[$0].center.latitude > 30.0018 })
}

@Test func gpxKeepsRecordedTotals() throws {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let walk = WalkRecordDTO(startDate: start, endDate: start+600, activeSeconds: 420,
        distanceMeters: 315, stepCount: 550, averageHeartRate: 110, source: .phone,
        points: [RoutePoint(timestampOffsetSeconds: 10, latitude: 30, longitude: 120),
                 RoutePoint(timestampOffsetSeconds: 540, latitude: 30.005, longitude: 120)])
    let xml = GPXCodec.exportGPX(for: walk)
    let result = try GPXCodec.parseWithSummary(data: Data(xml.utf8))
    #expect(result.settled && result.walk.distanceMeters == 315 && result.walk.activeSeconds == 420)
    #expect(result.walk.startDate == start && result.walk.endDate == start+600)
    #expect(result.walk.stepCount == nil && result.walk.averageHeartRate == nil)
    for invalid in [xml.replacingOccurrences(of: "315.0", with: "nan"), GPXCodec.exportGPX(for: walk, includeSummary: false)] {
        let other = try GPXCodec.parseWithSummary(data: Data(invalid.utf8))
        #expect(!other.settled && other.walk.distanceMeters > 500)
    }
}

@Test func routeStrokesRespectGapsReversalsAndNewBranches() {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    func point(_ x: Double, _ y: Double = 0) -> RoutePoint {
        .init(timestampOffsetSeconds: x, latitude: 30 + x / 111200, longitude: 120 + y / 96000, horizontalAccuracy: 4)
    }
    let a = [point(0), point(25), point(50)]
    let b = [point(150), point(175)]
    var map = FamiliarRoutes()
    map.addWalk([a, b], start: start)
    map.addWalk([Array(a.reversed())], start: start+60)
    #expect(map.strokes.count == 2)
    #expect(map.strokes.allSatisfy { $0.frequency == .once })
    for day in 1...4 { map.addWalk([a], start: start + Double(day * 86400)) }
    map.addWalk([[point(25), point(25, 35)]], start: start + 5 * 86400)
    #expect(map.strokes.map(\.frequency) == [.frequent, .once, .new])
    #expect(map.mostVisitedDays == 5)
    #expect(map.strokes.flatMap { $0.points }.count == 7)
    var short = FamiliarRoutes()
    short.addWalk([[point(0), point(8)]], start: start)
    #expect(short.strokes.first?.points.count == 2)
}

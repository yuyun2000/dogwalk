import Foundation

/// Date filters use the local start day. A minute window clips overlapping walks.
public enum FootprintPeriod: Hashable, Sendable {
    case latest, day(Date), recent(Int), range(Date, Date), all

    case minutes(Date, Date)

    private var window: Range<Date>? {
        guard case .minutes(let a, let b) = self else { return nil }
        let start = floor(min(a,b).timeIntervalSince1970 / 60) * 60
        let end = floor(max(a,b).timeIntervalSince1970 / 60) * 60 + 60
        return Date(timeIntervalSince1970: start)..<Date(timeIntervalSince1970: end)
    }

    public func visiblePoints(_ points: [RoutePoint], start: Date) -> [RoutePoint] {
        guard let window else { return points }
        return points.filter { window.contains(start.addingTimeInterval($0.timestampOffsetSeconds)) }
    }

    public func select(_ walks: [WalkRecordDTO], dogID: UUID?, now: Date = .now,
                       calendar: Calendar = .current) -> [WalkRecordDTO] {
        let scope = DogRecordScope(dogID)
        let days: ClosedRange<Date>?
        switch self {
        case .day(let d): days = calendar.startOfDay(for: d)...calendar.startOfDay(for: d)
        case .recent(let n):
            let today = calendar.startOfDay(for: now)
            days = (calendar.date(byAdding: .day, value: 1 - max(1, n), to: today) ?? today)...today
        case .range(let a, let b):
            days = calendar.startOfDay(for: min(a,b))...calendar.startOfDay(for: max(a,b))
        case .latest, .all, .minutes: days = nil
        }
        let interval = window
        let result = walks.filter { walk in
            guard scope.includes(walkDogIDs: walk.dogIDs) else { return false }
            if let interval { return walk.startDate < interval.upperBound && walk.endDate >= interval.lowerBound }
            return days?.contains(calendar.startOfDay(for: walk.startDate)) ?? true
        }.sorted { $0.startDate > $1.startDate }
        return self == .latest ? Array(result.prefix(1)) : result
    }
}

/// Presentation only. Never feed interpolated positions back into GPX, storage or distance.
public enum FootprintMap {
    private static func distance(_ a: RoutePoint, _ b: RoutePoint) -> Double {
        GeoMath.distanceMeters(from: .init(latitude: a.latitude, longitude: a.longitude),
                               to: .init(latitude: b.latitude, longitude: b.longitude))
    }

    public static func segments(_ points: [RoutePoint], speedLimit: Double = 5, gapSeconds: Double = 60) -> [[RoutePoint]] {
        var parts: [[RoutePoint]] = []
        var current: [RoutePoint] = []
        func flush() {
            if !current.isEmpty { parts.append(current) }
            current = []
        }
        for p in points {
            guard GeoCoordinate(latitude: p.latitude, longitude: p.longitude).isValid,
                  p.timestampOffsetSeconds.isFinite, p.horizontalAccuracy.isFinite,
                  p.horizontalAccuracy >= 0, p.horizontalAccuracy <= 18 else {
                flush()
                continue
            }
            if let last = current.last {
                let dt = p.timestampOffsetSeconds - last.timestampOffsetSeconds
                let meters = distance(last, p)
                if dt < 0 || dt >= gapSeconds || (dt > 0 && meters > max(10, speedLimit * dt)) || meters > 100 {
                    flush()
                } else if meters < min(4, max(2, p.horizontalAccuracy * 0.55)) {
                    // Preserve the latest time while stationary without letting jitter crawl.
                    current[current.count - 1].timestampOffsetSeconds = p.timestampOffsetSeconds
                    continue
                }
            }
            current.append(p)
        }
        flush()
        return parts.compactMap { part in
            guard part.count >= 2 else { return nil }
            var output = part
            for i in 1..<(part.count - 1) {
                let a = part[i - 1], b = part[i], c = part[i + 1]
                guard c.timestampOffsetSeconds - a.timestampOffsetSeconds <= 35,
                      distance(a, b) < 16, distance(b, c) < 16 else { continue }
                // A three-point smoother bounded to short adjacent fixes.
                output[i].latitude = (a.latitude + 2 * b.latitude + c.latitude) / 4
                output[i].longitude = (a.longitude + 2 * b.longitude + c.longitude) / 4
            }
            return output
        }
    }
}

/// One vote per walk per cell. A longer stop or a faster sampling rate adds no votes.
public struct FootprintCoverage: Sendable {
    public struct Cell: Identifiable, Sendable {
        public let id: String
        public let center: GeoCoordinate
        public fileprivate(set) var visits: Int
    }
    private var bins: [String: Cell] = [:]
    public init() {}
    public mutating func addWalk(_ segments: [[RoutePoint]]) {
        var seen = Set<String>()
        for segment in segments {
            for p in segment {
                let y = floor(p.latitude * 111_200 / 25)
                let scale = max(0.01, cos((y + 0.5) * 25 / 111_200 * .pi / 180))
                let x = floor(p.longitude * 111_200 * scale / 25)
                let key = "\(Int(x)):\(Int(y))"
                guard seen.insert(key).inserted else { continue }
                let center = GeoCoordinate(latitude: (y + 0.5) * 25 / 111_200,
                                           longitude: (x + 0.5) * 25 / (111_200 * scale))
                bins[key, default: Cell(id: key, center: center, visits: 0)].visits += 1
            }
        }
    }
    public var cells: [Cell] {
        bins.values.sorted { $0.visits == $1.visits ? $0.id < $1.id : $0.visits > $1.visits }
    }
}

/// A day's walk counts once at each location, including out-and-back trips.
/// Snap nearby samples to the first actual fix, including across bucket edges.
public struct FamiliarRoutes: Sendable {
    public struct Stop: Sendable {
        public let center: GeoCoordinate
        public fileprivate(set) var days: Set<Date>
    }

    public enum Frequency: Int, CaseIterable, Sendable {
        case once, returning, frequent, new
    }

    /// Each edge is observed between consecutive fixes in a single reliable
    /// segment. Revisiting an edge in either direction reuses its geometry.
    private struct Edge: Hashable, Sendable {
        let low: Int
        let high: Int
        init(_ a: Int, _ b: Int) { low = min(a, b); high = max(a, b) }
    }
    private struct Link: Sendable {
        let start: GeoCoordinate
        let end: GeoCoordinate
        var days: Set<Date>
        var firstWalk: Date
    }
    private var links: [Edge: Link] = [:]
    private var order: [Edge] = []

    public struct Stroke: Sendable {
        public let frequency: Frequency
        public fileprivate(set) var points: [GeoCoordinate]
    }

    /// Consecutive links are batched only within one observed run. The
    /// renderer must never join two visits by proximity or dictionary order.
    private var breaks = Set<Int>()
    public var strokes: [Stroke] {
        var result: [Stroke] = []
        for (offset, key) in order.enumerated() {
            guard let link = links[key] else { continue }
            let level: Frequency
            if days.count > 1 && link.firstWalk == latestStart { level = .new }
            else if link.days.count >= 5 { level = .frequent }
            else if link.days.count >= 2 { level = .returning }
            else { level = .once }
            if !breaks.contains(offset), result.last?.frequency == level, result.last?.points.last == link.start {
                result[result.count - 1].points.append(link.end)
            } else {
                result.append(Stroke(frequency: level, points: [link.start, link.end]))
            }
        }
        return result
    }

    private mutating func addLink(_ a: Int, _ b: Int, start: GeoCoordinate, end: GeoCoordinate,
                                  day: Date, walk: Date) {
        guard start != end else { return }
        let key = Edge(a, b)
        if links[key] == nil {
            order.append(key)
            links[key] = Link(start: start, end: end, days: [day], firstWalk: walk)
        } else {
            links[key]?.days.insert(day)
            if let first = links[key]?.firstWalk, walk < first { links[key]?.firstWalk = walk }
            breaks.insert(order.count)
        }
    }

    public var mostVisitedDays: Int { links.values.map { $0.days.count }.max() ?? 0 }

    private struct Bucket: Hashable, Sendable {
        let x: Int
        let y: Int
        let z: Int
    }
    private var buckets: [Bucket: [Int]] = [:]
    public private(set) var stops: [Stop] = []
    public private(set) var days: Set<Date> = []
    public private(set) var latestWalk = Set<Int>()
    private var repeated = Set<Int>()
    public var newOnLatest: Set<Int> { latestWalk.subtracting(repeated) }
    private var latestStart: Date?
    public init() {}

    public mutating func addWalk(_ parts: [[RoutePoint]], start: Date, calendar: Calendar = .current) {
        guard parts.contains(where: { $0.count > 1 }) else { return }
        let day = calendar.startOfDay(for: start)
        days.insert(day)
        let latest = latestStart.map { start > $0 } ?? true
        if latest {
            repeated.formUnion(latestWalk)
            latestStart = start
            latestWalk.removeAll()
        }
        for part in parts where part.count > 1 {
            breaks.insert(order.count)
            var previous: Int?
            var shortStart: GeoCoordinate?
            var moved = false
            var last: GeoCoordinate?
            for (i, point) in part.enumerated() {
                let coord = GeoCoordinate(latitude: point.latitude, longitude: point.longitude)
                guard coord.isValid else {
                    previous = nil
                    shortStart = nil
                    last = nil
                    moved = false
                    breaks.insert(order.count)
                    continue
                }
                if i != part.count - 1, let last, GeoMath.distanceMeters(from: last, to: coord) < 7 { continue }
                last = coord
                let index = nearestOrInsert(coord)
                if shortStart == nil { shortStart = coord }
                if let previous, previous != index {
                    addLink(previous, index, start: stops[previous].center, end: stops[index].center, day: day, walk: start)
                    moved = true
                }
                previous = index
                stops[index].days.insert(day)
                if latest { latestWalk.insert(index) } else { repeated.insert(index) }
            }
            if !moved, let previous, let shortStart, let last {
                addLink(previous, previous, start: shortStart, end: last, day: day, walk: start)
            }
        }
    }

    private mutating func nearestOrInsert(_ point: GeoCoordinate) -> Int {
        // Earth-centred buckets bound the neighbour search at any latitude.
        let scale = 6_371_000.0 / 25
        let lat = point.latitude * .pi / 180, lon = point.longitude * .pi / 180
        let x = Int(floor(scale * cos(lat) * cos(lon)))
        let y = Int(floor(scale * cos(lat) * sin(lon)))
        let z = Int(floor(scale * sin(lat)))
        var best: Int?
        var radius = 20.0
        for a in (x-1)...(x+1) {
            for b in (y-1)...(y+1) {
                for c in (z-1)...(z+1) {
                    guard let indices = buckets[Bucket(x: a, y: b, z: c)] else { continue }
                    for index in indices {
                        let distance = GeoMath.distanceMeters(from: point, to: stops[index].center)
                        if distance < radius { best = index; radius = distance }
                    }
                }
            }
        }
        if let best { return best }
        let index = stops.count
        buckets[Bucket(x: x, y: y, z: z), default: []].append(index)
        stops.append(Stop(center: point, days: []))
        return index
    }
}

public enum WalkNaming {
    public static func displayPlace(_ raw: String?, manual: Bool) -> String? {
        guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        if manual { return name }
        let road = #"(?:大道|公路|高速|高架|路|街|巷|弄|胡同|立交桥|大桥|环线|道)(?:东段|西段|南段|北段|辅路|口|[0-9\-]+号?)?$|\b(?:road|street|avenue|blvd|boulevard|lane|rd|st|ave|highway|expressway)\.?$"#
        return name.range(of: road, options: [.regularExpression, .caseInsensitive]) == nil ? name : nil
    }

    public static func fallback(_ date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<9: return "清晨散步"
        case 9..<12: return "上午散步"
        case 12..<14: return "午间散步"
        case 14..<17: return "午后散步"
        case 17..<19: return "傍晚散步"
        default: return "夜间散步"
        }
    }

    /// Sample the interior of the reliable track. Never query the center of an
    /// empty loop or count several fixes at one stop as independent evidence.
    public static func anchors(_ points: [RoutePoint], speedLimit: Double) -> [GeoCoordinate] {
        let reliable = FootprintMap.segments(points, speedLimit: speedLimit).flatMap { $0 }
        guard reliable.count >= 3 else { return [] }
        var result = [GeoCoordinate]()
        for fraction in [0.5, 0.25, 0.75] {
            let p = reliable[Int(Double(reliable.count - 1) * fraction)]
            let coord = GeoCoordinate(latitude: p.latitude, longitude: p.longitude)
            if result.allSatisfy({ GeoMath.distanceMeters(from: $0, to: coord) >= 25 }) { result.append(coord) }
        }
        return result
    }

    public static func agreedPlace(_ names: [String]) -> String? {
        var seen = Set<String>()
        for name in names.compactMap({ displayPlace($0, manual: false) }) {
            if !seen.insert(name).inserted { return name }
        }
        return nil
    }
}

public enum WalkEventLocation {
    public static func usable(_ time: Date, accuracy: Double, since: Date?, now: Date = .now) -> Bool {
        guard let since, time >= since else { return false }
        return (0...18).contains(accuracy) && (0...12).contains(now.timeIntervalSince(time))
    }
}

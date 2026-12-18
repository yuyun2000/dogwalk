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

    public static func segments(_ points: [RoutePoint], speedLimit: Double = 5) -> [[RoutePoint]] {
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
                if dt < 0 || dt >= 60 || (dt > 0 && meters > max(10, speedLimit * dt)) || meters > 100 {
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

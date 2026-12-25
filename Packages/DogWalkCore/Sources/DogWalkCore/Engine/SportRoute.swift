import Foundation

/// Movement samples and the distance anchor have different lifetimes.
/// Recording an accurate fix while stopped must not accumulate GPS jitter.
public struct SportRoute: Sendable {
    private var anchor: RoutePoint?
    public init() {}

    private static func distance(_ a: RoutePoint, _ b: RoutePoint) -> Double {
        GeoMath.distanceMeters(from: .init(latitude: a.latitude, longitude: a.longitude),
                               to: .init(latitude: b.latitude, longitude: b.longitude))
    }

    private static func valid(_ p: RoutePoint) -> Bool {
        GeoCoordinate(latitude: p.latitude, longitude: p.longitude).isValid &&
        p.timestampOffsetSeconds.isFinite && p.timestampOffsetSeconds >= 0 &&
        (0...18).contains(p.horizontalAccuracy)
    }

    /// nil rejects a fix, zero records a fix without incrementing the odometer.
    public mutating func accept(_ p: RoutePoint, after last: RoutePoint?,
                                resumedAt: Double? = nil, speed: Double? = nil) -> Double? {
        guard Self.valid(p), p.timestampOffsetSeconds >= (resumedAt ?? 0) else { return nil }
        guard let last, last.timestampOffsetSeconds >= (resumedAt ?? 0) else {
            anchor = p
            return 0
        }
        let dt = p.timestampOffsetSeconds - last.timestampOffsetSeconds
        guard dt >= 0.8 else { return nil }
        if dt >= 25 {
            anchor = p
            return 0
        }
        let step = Self.distance(last, p)
        guard step <= max(6, 5 * dt) else { return nil }
        let ref = anchor ?? last
        let displacement = Self.distance(ref, p)
        let tolerance = min(6, max(2.5, max(ref.horizontalAccuracy, p.horizontalAccuracy) * 0.65))
        let stopped = speed.map { $0 >= 0 && $0 < 0.35 } ?? false
        if stopped || displacement < tolerance {
            if stopped { anchor = p }
            guard dt >= 5 || (!stopped && step >= 1) else { return nil }
            return 0
        }
        anchor = p
        return displacement
    }

    /// Keep the recording device's clock and odometer. Both devices may share errors,
    /// so never claim a confidence gain simply because two fixes agree.
    public static func fused(watch: [RoutePoint], phone: [RoutePoint], breaks: [Double],
                             family: WatchFamily = .unknown, watchOwnsWalk: Bool = true) -> [RoutePoint] {
        fusion(watch: watch, phone: phone, breaks: breaks, family: family, watchOwnsWalk: watchOwnsWalk).points
    }

    public static func fusion(watch: [RoutePoint], phone: [RoutePoint], breaks: [Double],
                              family: WatchFamily = .unknown, watchOwnsWalk: Bool = true)
        -> (points: [RoutePoint], used: Int) {
        var used = 0
        let primary = watchOwnsWalk ? watch : phone
        let other = watchOwnsWalk ? phone : watch
        guard primary.count > 1, other.count > 1 else { return (primary, 0) }
        let boundaries = breaks.sorted()
        func crosses(_ start: Double, _ end: Double) -> Bool {
            boundaries.contains { start < $0 && $0 <= end }
        }
        // A small tie-breaker, never a substitute for measured accuracy.
        let watchBias = family.isUltra ? 1.2 : 1.0
        // Compare displacement over a short window. Two devices that coincide only at
        // the front door must not pull the next few steps back toward home.
        func movingTogether(_ i: Int, _ j: Int) -> Bool {
            let t = primary[i].timestampOffsetSeconds
            var left = i, right = i, first = j, last = j
            while left > 0 && primary[left-1].timestampOffsetSeconds >= t - 8 { left -= 1 }
            while right + 1 < primary.count && primary[right+1].timestampOffsetSeconds <= t + 8 { right += 1 }
            while first > 0 && other[first-1].timestampOffsetSeconds >= t - 8 { first -= 1 }
            while last + 1 < other.count && other[last+1].timestampOffsetSeconds <= t + 8 { last += 1 }
            let a = primary[left], b = primary[right], c = other[first], d = other[last]
            guard !crosses(min(a.timestampOffsetSeconds, c.timestampOffsetSeconds),
                           max(b.timestampOffsetSeconds, d.timestampOffsetSeconds)) else { return false }
            let ownerTravel = distance(a, b), helperTravel = distance(c, d)
            if min(ownerTravel, helperTravel) < 2 && max(ownerTravel, helperTravel) > 6 { return false }
            if abs(a.timestampOffsetSeconds - c.timestampOffsetSeconds) <= 2 && distance(a, c) > 12 { return false }
            if abs(b.timestampOffsetSeconds - d.timestampOffsetSeconds) <= 2 && distance(b, d) > 12 { return false }
            return true
        }
        var nearby = 0
        var cursor = 0
        var output: [RoutePoint] = []
        output.reserveCapacity(primary.count)
        for i in primary.indices {
            let a = primary[i]
            let start = a.timestampOffsetSeconds
            while nearby + 1 < other.count &&
                    abs(other[nearby + 1].timestampOffsetSeconds - start) < abs(other[nearby].timestampOffsetSeconds - start) {
                nearby += 1
            }
            var merged = a
            let candidate = other[nearby]
            let time = candidate.timestampOffsetSeconds
            // Require local support on both sides, including the primary trajectory.
            // This rejects isolated jumps and avoids pulling a walker toward a device left behind.
            if i > 0, i + 1 < primary.count, nearby > 0, nearby + 1 < other.count,
               abs(time - start) <= 0.65, valid(a), valid(candidate), candidate.horizontalAccuracy <= 12,
               !crosses(min(primary[i-1].timestampOffsetSeconds, other[nearby-1].timestampOffsetSeconds),
                        max(primary[i+1].timestampOffsetSeconds, other[nearby+1].timestampOffsetSeconds)),
               supports(candidate, between: other[nearby-1], and: other[nearby+1]),
               supports(a, between: primary[i-1], and: primary[i+1]),
               distance(a, candidate) <= min(12, max(5, a.horizontalAccuracy + candidate.horizontalAccuracy)),
               abs(a.longitude - candidate.longitude) < 180, movingTogether(i, nearby) {
                let ownerError = max(3, a.horizontalAccuracy)
                let helperError = max(3, candidate.horizontalAccuracy)
                let ratio = ownerError / helperError * (watchOwnsWalk ? 1 / watchBias : watchBias)
                if ratio >= 0.8 {
                    // Taper the correction when joining the original line. An all-or-nothing
                    // cutoff here would reject a whole parallel track near the speed limit.
                    var weight = min(0.85, ratio * ratio / (1 + ratio * ratio))
                    while weight >= 0.05 {
                        var adjusted = a
                        adjusted.latitude += (candidate.latitude - a.latitude) * weight
                        adjusted.longitude += (candidate.longitude - a.longitude) * weight
                        if supports(adjusted, between: output.last ?? primary[i-1], and: primary[i+1]) {
                            used += 1
                            merged = adjusted
                            break
                        }
                        weight *= 0.9
                    }
                }
            }
            output.append(merged)
            guard i + 1 < primary.count else { continue }
            let b = primary[i+1]
            let end = b.timestampOffsetSeconds
            guard end - start >= 8, valid(a), valid(b), !crosses(start, end) else { continue }
            while cursor < other.count && other[cursor].timestampOffsetSeconds < start + 0.8 { cursor += 1 }
            var middle: [RoutePoint] = []
            while cursor < other.count && other[cursor].timestampOffsetSeconds <= end - 0.8 {
                let p = other[cursor]
                if valid(p), p.horizontalAccuracy <= 12 { middle.append(p) }
                cursor += 1
            }
            guard let first = middle.first, let last = middle.last,
                  first.timestampOffsetSeconds - start <= 6, end - last.timestampOffsetSeconds <= 6,
                  distance(a, first) <= 12, distance(b, last) <= 12,
                  distance(a, b) < 8 || distance(first, last) >= 2 else { continue }
            let chain = [a] + middle + [b]
            guard zip(chain, chain.dropFirst()).allSatisfy({ continuous($0, $1) }) else { continue }
            used += middle.count
            output.append(contentsOf: middle)
        }
        return (output, used)
    }

    private static func continuous(_ l: RoutePoint, _ r: RoutePoint) -> Bool {
        let dt = r.timestampOffsetSeconds - l.timestampOffsetSeconds
        return dt > 0 && dt <= 7 && distance(l, r) <= max(6, 5 * dt)
    }

    private static func supports(_ p: RoutePoint, between l: RoutePoint, and r: RoutePoint) -> Bool {
        valid(l) && valid(r) && continuous(l, p) && continuous(p, r)
    }
}

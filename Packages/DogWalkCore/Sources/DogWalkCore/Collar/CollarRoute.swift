import Foundation

/// Both series must use the same time origin. A leash is a maximum separation,
/// not a fixed offset, an accuracy radius, or a multiplier on the odometer.
public enum CollarRoute {
    public static func aligned(_ points: [RoutePoint], collarStart: Date, ownerStart: Date) -> [RoutePoint] {
        let offset = collarStart.timeIntervalSince(ownerStart)
        return points.map { p in
            var result = p
            result.timestampOffsetSeconds += offset
            return result
        }
    }

    static func distance(_ a: RoutePoint, _ b: RoutePoint) -> Double {
        GeoMath.distanceMeters(from: .init(latitude: a.latitude, longitude: a.longitude),
                               to: .init(latitude: b.latitude, longitude: b.longitude))
    }

    private static func valid(_ p: RoutePoint) -> Bool {
        p.timestampOffsetSeconds.isFinite && GeoCoordinate(latitude: p.latitude, longitude: p.longitude).isValid
    }

    // Do not extrapolate a stale owner fix through a pause or across a GPS jump.
    private static func reference(_ anchors: [RoutePoint], _ time: Double, _ i: inout Int) -> RoutePoint? {
        while i + 1 < anchors.count && anchors[i + 1].timestampOffsetSeconds <= time { i += 1 }
        let a = anchors[i]
        let t = time - a.timestampOffsetSeconds
        if t <= 0 || i + 1 == anchors.count { return abs(t) <= 0.75 ? a : nil }
        let b = anchors[i + 1]
        let span = b.timestampOffsetSeconds - a.timestampOffsetSeconds
        guard span > 0, span <= 10, abs(a.longitude - b.longitude) < 180,
              distance(a, b) <= max(6, span * 5) else {
            if t <= 0.75 { return a }
            return span - t <= 0.75 ? b : nil
        }
        var p = a
        p.latitude += (b.latitude - a.latitude) * t / span
        p.longitude += (b.longitude - a.longitude) * t / span
        return p
    }

    /// Screen-only check for records that were already leash-corrected at import.
    /// When the owner track has a gap, a raw dog fix can jump out of the
    /// corrected track. Reject impossible travel from a nearby anchor without
    /// projecting the owner across the gap or changing the recorded odometer.
    public static func displayPoints(_ points: [RoutePoint], owner: [RoutePoint], leash: Double) -> [RoutePoint] {
        guard (1...15).contains(leash) else { return points }
        let anchors = owner.filter { valid($0) && $0.horizontalAccuracy > 0 && $0.horizontalAccuracy <= 18 }
            .sorted { $0.timestampOffsetSeconds < $1.timestampOffsetSeconds }
        guard !anchors.isEmpty else { return points }
        var i = 0
        return points.filter { p in
            guard valid(p) else { return false }
            if p.timestampOffsetSeconds < anchors[i].timestampOffsetSeconds { i = 0 }
            guard reference(anchors, p.timestampOffsetSeconds, &i) == nil else { return true }
            var a = anchors[i]
            if i + 1 < anchors.count,
               abs(anchors[i+1].timestampOffsetSeconds - p.timestampOffsetSeconds) <
                abs(a.timestampOffsetSeconds - p.timestampOffsetSeconds) {
                a = anchors[i+1]
            }
            let dt = abs(p.timestampOffsetSeconds - a.timestampOffsetSeconds)
            return dt > 10 || distance(a, p) <= leash + max(6, 5 * dt) + a.horizontalAccuracy
        }
    }

    private static func nearestReference(_ anchors: [RoutePoint], _ time: Double, _ i: inout Int, maxGap: Double = 15) -> RoutePoint? {
        while i + 1 < anchors.count && anchors[i + 1].timestampOffsetSeconds <= time { i += 1 }
        let a = anchors[i]
        let dtA = time - a.timestampOffsetSeconds
        if dtA <= 0 || i + 1 == anchors.count {
            return abs(dtA) <= maxGap ? a : nil
        }
        let b = anchors[i + 1]
        let span = b.timestampOffsetSeconds - a.timestampOffsetSeconds
        if span > 0, span <= 20, abs(a.longitude - b.longitude) < 180,
           distance(a, b) <= max(10, span * 5) {
            var p = a
            p.latitude += (b.latitude - a.latitude) * dtA / span
            p.longitude += (b.longitude - a.longitude) * dtA / span
            return p
        }
        let dtB = b.timestampOffsetSeconds - time
        if dtA <= dtB {
            return dtA <= maxGap ? a : nil
        } else {
            return dtB <= maxGap ? b : nil
        }
    }

    /// Robust spatial diameter (2 * 90th-percentile radius from median coordinate).
    /// Immune to up to 10% wild indoor GPS outlier spikes while accurately approximating
    /// travel span across straight lines, out-and-backs, and loops.
    static func robustSpanMeters(_ points: [RoutePoint]) -> Double {
        guard points.count >= 2 else { return 0 }
        let lats = points.map(\.latitude).sorted()
        let lons = points.map(\.longitude).sorted()
        let center = RoutePoint(
            timestampOffsetSeconds: 0,
            latitude: lats[lats.count / 2],
            longitude: lons[lons.count / 2]
        )
        let radii = points.map { distance(center, $0) }.sorted()
        let p90 = radii[Int(Double(radii.count - 1) * 0.90)]
        return p90 * 2.0
    }

    public static func constrained(_ points: [RoutePoint], owner: [RoutePoint], leash: Double)
        -> (points: [RoutePoint], adjusted: Int) {
        guard (1...15).contains(leash), !points.isEmpty, !owner.isEmpty else { return (points, 0) }
        let anchors = owner.filter { valid($0) && $0.horizontalAccuracy > 0 && $0.horizontalAccuracy <= 18 }
            .sorted { $0.timestampOffsetSeconds < $1.timestampOffsetSeconds }
        guard !anchors.isEmpty else { return (points, 0) }

        let maxPullDistance = max(65.0, leash + 55.0)
        var i = 0
        var offsets = [(center: RoutePoint, delta: SIMD2<Double>)?]()
        offsets.reserveCapacity(points.count)
        var pairedDistances = [Double]()
        pairedDistances.reserveCapacity(points.count)

        for p in points {
            if p.timestampOffsetSeconds < anchors[i].timestampOffsetSeconds { i = 0 }
            guard valid(p), let a = reference(anchors, p.timestampOffsetSeconds, &i),
                  abs(p.longitude - a.longitude) < 180, abs(a.latitude) < 89 else {
                offsets.append(nil)
                continue
            }
            let dist = distance(a, p)
            pairedDistances.append(dist)
            // Never teleport a distant collar fix (e.g. collar left at home or huge GPS glitch)
            // onto the owner's leash ring.
            guard dist <= maxPullDistance else {
                offsets.append(nil)
                continue
            }
            let delta = SIMD2(p.latitude - a.latitude, p.longitude - a.longitude)
            let scale = leash / max(leash, dist)
            offsets.append((a, delta * scale))
        }

        // Session-level guard: if most paired fixes sit far away from the owner, the collar was not
        // moving on this leash — return untouched rather than pulling partial departure/return points.
        if pairedDistances.count >= 5 {
            let sorted = pairedDistances.sorted()
            if sorted[sorted.count / 2] > max(65.0, leash + 50.0) {
                return (points, 0)
            }
        }

        var result = points
        var adjusted = 0
        for k in points.indices {
            guard let current = offsets[k], distance(current.center, points[k]) > leash else { continue }
            // Smooth the direction of clipped residuals, never the owner's turn.
            // Keep in-range observations intact, including a dog crossing sides.
            var delta = current.delta * 2
            var weight = 2.0
            for j in [k - 1, k + 1] where points.indices.contains(j) {
                guard let neighbor = offsets[j],
                      abs(points[j].timestampOffsetSeconds - points[k].timestampOffsetSeconds) <= 2 else { continue }
                delta += neighbor.delta
                weight += 1
            }
            var p = points[k]
            p.latitude = current.center.latitude + delta.x / weight
            p.longitude = current.center.longitude + delta.y / weight
            let gain = leash / max(leash, distance(current.center, p))
            p.latitude = current.center.latitude + (p.latitude - current.center.latitude) * gain
            p.longitude = current.center.longitude + (p.longitude - current.center.longitude) * gain
            result[k] = p
            adjusted += 1
        }
        return (result, adjusted)
    }

    /// Detects a collar session that was left behind (e.g. stayed at home after auto-start at the door)
    /// while the owner walked away.
    public static func isLeftBehind(
        payload: CollarSessionPayload,
        owner: [RoutePoint],
        ownerStart: Date,
        ownerDistance: Double
    ) -> Bool {
        let alignedDog = aligned(payload.toRoutePoints(), collarStart: payload.startDate, ownerStart: ownerStart)
        let metrics = payload.toActivityMetrics()
        return evaluateLeftBehind(
            alignedDogPoints: alignedDog,
            activity: metrics,
            dogDistanceMeters: Double(payload.fusedDistanceMeters),
            collarDurationSeconds: Int(payload.durationSec),
            owner: owner,
            ownerDistance: ownerDistance,
            trustDogGPSAsIndependentTravel: true
        )
    }

    /// Detects a left-behind collar from an already-decoded/aligned standalone session (e.g. reverse-order
    /// Watch import upgrading a standalone collar record before leash correction runs).
    public static func isLeftBehind(
        alignedDogPoints: [RoutePoint],
        activity: DogCollarActivityMetrics?,
        dogDistanceMeters: Double,
        collarDurationSeconds: Int,
        owner: [RoutePoint],
        ownerDistance: Double
    ) -> Bool {
        evaluateLeftBehind(
            alignedDogPoints: alignedDogPoints,
            activity: activity,
            dogDistanceMeters: dogDistanceMeters,
            collarDurationSeconds: collarDurationSeconds,
            owner: owner,
            ownerDistance: ownerDistance,
            trustDogGPSAsIndependentTravel: true
        )
    }

    /// Heuristic for already-saved dual-track walks in the detail UI where legacy builds may have
    /// already leash-projected stationary home coordinates onto the owner's route.
    public static func looksLeftBehind(
        dogPoints: [RoutePoint],
        activity: DogCollarActivityMetrics?,
        dogDistanceMeters: Double,
        owner: [RoutePoint],
        ownerDistance: Double,
        durationSeconds: Int
    ) -> Bool {
        let validDogCount = dogPoints.filter { valid($0) && $0.horizontalAccuracy > 0 && $0.horizontalAccuracy <= 25 }.count
        let leashCorrections = activity?.leashCorrections ?? 0
        // Legacy records with heavy leash corrections had their dogPoints pulled onto the owner's track,
        // so those coordinates cannot be trusted as independent proof that the collar traveled with the owner.
        let trustGPS = validDogCount >= 5 && Double(leashCorrections) < Double(validDogCount) * 0.25
        let effectiveDuration = max(durationSeconds, activity?.totalActivitySeconds ?? 0)
        return evaluateLeftBehind(
            alignedDogPoints: dogPoints,
            activity: activity,
            dogDistanceMeters: dogDistanceMeters,
            collarDurationSeconds: effectiveDuration,
            owner: owner,
            ownerDistance: ownerDistance,
            trustDogGPSAsIndependentTravel: trustGPS
        )
    }

    /// Detects an accidentally triggered standalone collar session that stayed completely stationary
    /// (e.g. on a table or charger) with no matching owner walk.
    public static func isStationaryStandalone(payload: CollarSessionPayload) -> Bool {
        guard payload.durationSec >= 60 else { return false }
        let activeSec = Int(payload.walkSec) + Int(payload.trotSec) + Int(payload.sprintSec)
        let summaryTotal = Int(payload.restSec) + activeSec
        let totalSec = max(1, max(Int(payload.durationSec), summaryTotal))
        let activeRatio = Double(activeSec) / Double(totalSec)
        guard activeRatio < 0.08, Double(payload.fusedDistanceMeters) < 25 else { return false }
        let validDog = payload.toRoutePoints().filter { valid($0) && $0.horizontalAccuracy > 0 && $0.horizontalAccuracy <= 25 }
        return robustSpanMeters(validDog) < 30
    }

    private static func evaluateLeftBehind(
        alignedDogPoints: [RoutePoint],
        activity: DogCollarActivityMetrics?,
        dogDistanceMeters: Double,
        collarDurationSeconds: Int,
        owner: [RoutePoint],
        ownerDistance: Double,
        trustDogGPSAsIndependentTravel: Bool
    ) -> Bool {
        let validDog = alignedDogPoints
            .filter { valid($0) && $0.horizontalAccuracy > 0 && $0.horizontalAccuracy <= 25 }
            .sorted { $0.timestampOffsetSeconds < $1.timestampOffsetSeconds }
        let ownerAnchors = owner
            .filter { valid($0) && $0.horizontalAccuracy > 0 && $0.horizontalAccuracy <= 25 }
            .sorted { $0.timestampOffsetSeconds < $1.timestampOffsetSeconds }

        let collarSpan = robustSpanMeters(validDog)
        var traveledWithOwner = false

        if !validDog.isEmpty && !ownerAnchors.isEmpty {
            var i = 0
            var pairedDistances = [Double]()
            pairedDistances.reserveCapacity(validDog.count)
            for p in validDog {
                if p.timestampOffsetSeconds < ownerAnchors[i].timestampOffsetSeconds { i = 0 }
                guard let a = nearestReference(ownerAnchors, p.timestampOffsetSeconds, &i, maxGap: 15),
                      abs(p.longitude - a.longitude) < 180, abs(a.latitude) < 89 else { continue }
                pairedDistances.append(distance(a, p))
            }
            if pairedDistances.count >= 5 {
                let sorted = pairedDistances.sorted()
                let medianSep = sorted[sorted.count / 2]
                let p90Sep = sorted[Int(Double(sorted.count - 1) * 0.90)]
                let far120Ratio = Double(pairedDistances.filter { $0 > 120 }.count) / Double(pairedDistances.count)

                // A1: Collar stayed in one spot (<50m span) while owner walked away (>65m median, >=80m p90).
                if collarSpan < 50 && medianSep > 65 && p90Sep >= 80 {
                    return true
                }
                // A2: Collar remained far from owner (>150m median and >=65% of fixes >120m away).
                if medianSep > 150 && far120Ratio >= 0.65 {
                    return true
                }
                // Protects a dog carried in a stroller/backpack alongside the owner from the gait-only check.
                if trustDogGPSAsIndependentTravel && medianSep <= 55 && collarSpan >= 50 {
                    traveledWithOwner = true
                }
            }
        }

        // B: No evidence of traveling with owner + owner walked meaningfully + collar stayed almost
        // completely stationary with negligible distance.
        guard !traveledWithOwner, ownerDistance >= 100, collarDurationSeconds >= 120, let activity else {
            return false
        }
        let activeSec = max(0, activity.walkSeconds) + max(0, activity.trotSeconds) + max(0, activity.sprintSeconds)
        let totalSec = max(1, max(collarDurationSeconds, activity.totalActivitySeconds))
        let activeRatio = Double(activeSec) / Double(totalSec)
        let effectiveDist = max(0, min(dogDistanceMeters, activity.fusedDistanceMeters))
        return activeRatio < 0.08 && effectiveDist < max(35.0, ownerDistance * 0.12)
    }
}

public extension CollarSessionPayload {
    /// Local analysis overlays are never an import or a replacement for an original.
    func matchesReplay(sessionID: UInt32, start: Date, end: Date) -> Bool {
        flags & 0x18 == 0x18 && sessionId == sessionID && sessionID != 0 &&
            abs(startDate.timeIntervalSince(start)) <= 10 && abs(endDate.timeIntervalSince(end)) <= 10 &&
            durationSec > 0 && durationSec <= 28800 && points.count == Int(durationSec) &&
            points.enumerated().allSatisfy { Int($0.element.dtSec) == $0.offset + 1 }
    }

    /// Align dog timestamps with the parent walk, including delayed starts.
    func correctedRoute(owner: [RoutePoint], ownerStart: Date, leash: Double) -> (points: [RoutePoint], adjusted: Int) {
        let samples = points.compactMap { sample -> RoutePoint? in
            var coordinate = sample
            if sample.isProjected { coordinate.flags |= 1 }
            return coordinate.toRoutePoint()
        }
        let aligned = CollarRoute.aligned(samples, collarStart: startDate, ownerStart: ownerStart)
        return CollarRoute.constrained(aligned, owner: owner, leash: leash)
    }
}

/// Each index describes the second ending at offset + index + 1. Use original
/// timestamps, never the decimated or smoothed coordinates of the map line.
public struct CollarTimeline {
    public struct Frame {
        public let state: CollarActivityState?
        public let position: RoutePoint?
        public let ownerNetSpeed: Double?
    }
    public let frames: [Frame]
    public let runs: [Range<Int>]

    /// A missing fix at the tail does not mean that the sensors stopped.
    public var secondsWithoutFinalPosition: Int {
        frames.reversed().prefix { $0.position == nil }.count
    }

    public init?(metrics: DogCollarActivityMetrics?, dog: [RoutePoint], owner: [RoutePoint]) {
        guard let data = metrics?.gaitSamples, (1...28800).contains(data.count) else { return nil }
        let offset = metrics?.collarOffsetSeconds ?? 0
        guard offset.isFinite else { return nil }
        var positions = [Int: RoutePoint]()
        for p in dog where p.horizontalAccuracy > 0 && p.horizontalAccuracy <= 18 {
            let t = p.timestampOffsetSeconds - offset
            guard t >= 0.9, t <= Double(data.count) + 0.1, abs(t - t.rounded()) <= 0.1,
                  GeoCoordinate(latitude: p.latitude, longitude: p.longitude).isValid else { continue }
            positions[Int(t.rounded()) - 1] = p
        }
        let anchors = owner.filter {
            $0.timestampOffsetSeconds.isFinite && $0.horizontalAccuracy > 0 && $0.horizontalAccuracy <= 18 &&
            GeoCoordinate(latitude: $0.latitude, longitude: $0.longitude).isValid
        }.sorted { $0.timestampOffsetSeconds < $1.timestampOffsetSeconds }
        var left = 0, right = 0, lastBreak = 0
        var result = [Frame](), bursts = [Range<Int>]()
        for (i, raw) in data.enumerated() {
            let time = offset + Double(i+1)
            var speed: Double?
            // GPS displacement over a short window is context only. Reject
            // sparse windows, pauses and jumps, even if both endpoints exist.
            while right+1 < anchors.count && anchors[right+1].timestampOffsetSeconds <= time+4 {
                let a = anchors[right], b = anchors[right+1]
                let dt = b.timestampOffsetSeconds - a.timestampOffsetSeconds
                right += 1
                if dt <= 0 || dt > 5 || CollarRoute.distance(a,b) > max(6, 5*dt) { lastBreak = right }
            }
            while left < right && anchors[left].timestampOffsetSeconds < time-4 { left += 1 }
            if left >= lastBreak, right >= left+2 {
                let a = anchors[left], b = anchors[right]
                let span = b.timestampOffsetSeconds - a.timestampOffsetSeconds
                if span >= 5 { speed = CollarRoute.distance(a,b) / span }
            }
            let state = CollarActivityState(rawValue: raw)
            if state == .trot || state == .sprint {
                if let last = bursts.last, last.upperBound == i {
                    bursts[bursts.count-1] = last.lowerBound..<(i+1)
                } else { bursts.append(i..<(i+1)) }
            }
            result.append(Frame(state: state, position: positions[i], ownerNetSpeed: speed))
        }
        frames = result
        runs = bursts
    }
}

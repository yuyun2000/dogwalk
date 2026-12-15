import Foundation

public enum GeoMath {
    private static let earthRadiusMeters = 6_371_000.0

    public static func distanceMeters(from a: GeoCoordinate, to b: GeoCoordinate) -> Double {
        let lat1 = a.latitude * .pi / 180
        let lat2 = b.latitude * .pi / 180
        let dLat = (b.latitude - a.latitude) * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180

        let sinLat = sin(dLat / 2)
        let sinLon = sin(dLon / 2)
        let h = sinLat * sinLat + cos(lat1) * cos(lat2) * sinLon * sinLon
        let c = 2 * atan2(sqrt(h), sqrt(max(0, 1 - h)))
        return earthRadiusMeters * c
    }

    /// 评估实时 GPS 点相对于上一接受点是否应入轨与计入里程（避免固定 seg <= 200 永久死锁）。
    public enum StepDecision: Equatable, Sendable {
        /// 有效步行步长，追加该点并累加距离
        case acceptAndAddDistance(Double)
        /// 经历长时暂停或隧道/地下车库断连后的重定位：追加新锚点，但不把跨越盲区的直线算入异常瞬移
        case acceptAsReanchor
        /// 抖动过小或瞬时定位尖刺：丢弃
        case reject
    }

    public static func evaluateLiveStep(
        from prev: RoutePoint,
        to candidate: RoutePoint,
        minStepMeters: Double = 2.5,
        maxPlausibleSpeedMPS: Double = 12.0,
        reanchorGapSeconds: Double = 25.0,
        resumedAtOffset: TimeInterval? = nil
    ) -> StepDecision {
        guard GeoCoordinate(latitude: candidate.latitude, longitude: candidate.longitude).isValid,
              candidate.timestampOffsetSeconds.isFinite else {
            return .reject
        }
        if let resumedAtOffset {
            // Ignore queued fixes from the pause and start a new distance segment.
            guard candidate.timestampOffsetSeconds >= resumedAtOffset else { return .reject }
            if prev.timestampOffsetSeconds < resumedAtOffset { return .acceptAsReanchor }
        }
        let seg = distanceMeters(
            from: GeoCoordinate(latitude: prev.latitude, longitude: prev.longitude),
            to: GeoCoordinate(latitude: candidate.latitude, longitude: candidate.longitude)
        )
        guard seg >= minStepMeters else { return .reject }

        let dt = candidate.timestampOffsetSeconds - prev.timestampOffsetSeconds
        if dt <= 0 {
            return seg <= 12.0 ? .acceptAndAddDistance(seg) : .reject
        }
        let speed = seg / dt
        if speed <= maxPlausibleSpeedMPS {
            return .acceptAndAddDistance(seg)
        }
        // 超过断连阈值（如暂停后位移、穿隧道/地库）时，允许重新落锚避免整条轨迹死锁
        if dt >= reanchorGapSeconds && candidate.horizontalAccuracy >= 0 && candidate.horizontalAccuracy <= 40 {
            return .acceptAsReanchor
        }
        return .reject
    }

    public static func totalDistanceMeters(points: [RoutePoint]) -> Double {
        guard points.count > 1 else { return 0 }
        var total = 0.0
        var lastAccepted = points[0]
        for idx in 1..<points.count {
            let curr = points[idx]
            guard GeoCoordinate(latitude: curr.latitude, longitude: curr.longitude).isValid,
                  curr.timestampOffsetSeconds.isFinite else { continue }
            let seg = distanceMeters(
                from: GeoCoordinate(latitude: lastAccepted.latitude, longitude: lastAccepted.longitude),
                to: GeoCoordinate(latitude: curr.latitude, longitude: curr.longitude)
            )
            let dt = curr.timestampOffsetSeconds - lastAccepted.timestampOffsetSeconds
            if dt <= 0 {
                if seg <= 12.0 {
                    total += seg
                    lastAccepted = curr
                }
            } else {
                // 遛狗步行/慢跑合理瞬时速度上限 12 m/s（43.2 km/h），允许短暂 15m 定位误差缓冲
                let maxPlausible = max(15.0, dt * 12.0)
                if seg <= maxPlausible {
                    total += seg
                    lastAccepted = curr
                } else if dt >= 30.0 {
                    // 长时断连重锚：推进锚点但跳过不可信瞬移段
                    lastAccepted = curr
                }
            }
        }
        return total
    }

    public static func bounds(for points: [RoutePoint]) -> GeoBounds? {
        guard let first = points.first else { return nil }
        var minLat = first.latitude
        var maxLat = first.latitude
        var minLon = first.longitude
        var maxLon = first.longitude
        for p in points.dropFirst() {
            minLat = min(minLat, p.latitude)
            maxLat = max(maxLat, p.latitude)
            minLon = min(minLon, p.longitude)
            maxLon = max(maxLon, p.longitude)
        }
        return GeoBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
    }

    public static func centroid(for points: [RoutePoint]) -> GeoCoordinate? {
        guard !points.isEmpty else { return nil }
        let sumLat = points.reduce(0.0) { $0 + $1.latitude }
        let sumLon = points.reduce(0.0) { $0 + $1.longitude }
        return GeoCoordinate(
            latitude: sumLat / Double(points.count),
            longitude: sumLon / Double(points.count)
        )
    }

    /// 轻量抽稀：按最小距离与保活时间间隔过滤冗余点，保留起终点。
    public static func thin(
        points: [RoutePoint],
        minDistanceMeters: Double = 4.0,
        minIntervalSeconds: Double = 2.0,
        keepAliveSeconds: Double = 10.0
    ) -> [RoutePoint] {
        guard points.count > 2 else { return points }
        var result: [RoutePoint] = [points[0]]
        for idx in 1..<(points.count - 1) {
            let candidate = points[idx]
            let last = result[result.count - 1]
            let dist = distanceMeters(
                from: GeoCoordinate(latitude: last.latitude, longitude: last.longitude),
                to: GeoCoordinate(latitude: candidate.latitude, longitude: candidate.longitude)
            )
            let dt = candidate.timestampOffsetSeconds - last.timestampOffsetSeconds
            if (dist >= minDistanceMeters && dt >= minIntervalSeconds) || (dt >= keepAliveSeconds && dist >= 1.5) || dist >= minDistanceMeters * 2.5 {
                result.append(candidate)
            }
        }
        if let tail = points.last {
            result.append(tail)
        }
        return result
    }

    /// 供全轨迹总地图使用的轻量降采样，保证每条路线最多保留 maxPoints 个点（保留起终点）。
    public static func downsample(points: [RoutePoint], maxPoints: Int = 80) -> [RoutePoint] {
        guard points.count > maxPoints, maxPoints >= 2 else { return points }
        var result: [RoutePoint] = []
        result.reserveCapacity(maxPoints)
        let step = Double(points.count - 1) / Double(maxPoints - 1)
        for i in 0..<maxPoints {
            let index = min(points.count - 1, Int((Double(i) * step).rounded()))
            result.append(points[index])
        }
        return result
    }
}

/// RouteTrack 二进制编解码：紧凑 JSON 编码，编码前自动剔除非有限坐标避免单点 NaN 清空整条轨迹。
public enum RouteCodec {
    private struct PackedPoint: Codable {
        let t: Double
        let la: Double
        let lo: Double
        let ac: Double
        let al: Double?
    }

    public static func encode(_ points: [RoutePoint]) -> Data {
        let packed: [PackedPoint] = points.compactMap { pt in
            guard pt.timestampOffsetSeconds.isFinite,
                  pt.latitude.isFinite, (-90.0...90.0).contains(pt.latitude),
                  pt.longitude.isFinite, (-180.0...180.0).contains(pt.longitude) else {
                return nil
            }
            let safeAcc = pt.horizontalAccuracy.isFinite ? pt.horizontalAccuracy.rounded() : 10
            let safeAlt: Double? = {
                guard let a = pt.altitude, a.isFinite else { return nil }
                return (a * 10).rounded() / 10
            }()
            return PackedPoint(
                t: (pt.timestampOffsetSeconds * 10).rounded() / 10,
                la: (pt.latitude * 1_000_000).rounded() / 1_000_000,
                lo: (pt.longitude * 1_000_000).rounded() / 1_000_000,
                ac: safeAcc,
                al: safeAlt
            )
        }
        return (try? JSONEncoder().encode(packed)) ?? Data()
    }

    public static func decode(_ data: Data) -> [RoutePoint] {
        guard !data.isEmpty, let packed = try? JSONDecoder().decode([PackedPoint].self, from: data) else {
            return []
        }
        return packed.map {
            RoutePoint(
                timestampOffsetSeconds: $0.t,
                latitude: $0.la,
                longitude: $0.lo,
                horizontalAccuracy: $0.ac,
                altitude: $0.al
            )
        }
    }
}

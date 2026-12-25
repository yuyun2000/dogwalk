import Foundation

public struct PlaceCluster: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public var title: String
    public var city: String?
    /// 坐标在「仅地点名」或「家附近隐私保护」模式下可为空。
    public var centroid: GeoCoordinate?
    public var walkIDs: [UUID]
    public var visitCount: Int { walkIDs.count }
    public var lastVisited: Date
    public var totalActiveSeconds: Int
    public var totalDistanceMeters: Double

    public init(
        id: String,
        title: String,
        city: String?,
        centroid: GeoCoordinate?,
        walkIDs: [UUID],
        lastVisited: Date,
        totalActiveSeconds: Int,
        totalDistanceMeters: Double
    ) {
        self.id = id
        self.title = title
        self.city = city
        self.centroid = centroid
        self.walkIDs = walkIDs
        self.lastVisited = lastVisited
        self.totalActiveSeconds = totalActiveSeconds
        self.totalDistanceMeters = totalDistanceMeters
    }
}

public struct TripSuggestion: Identifiable, Equatable, Sendable {
    public var id: UUID { primaryWalkID }
    public let primaryWalkID: UUID
    public let suggestedTitle: String
    public let city: String?
    public let startDate: Date
    public let endDate: Date
    public let distanceFromHomeKm: Double
    public let matchingWalkIDs: [UUID]
}

public enum PlaceClusterEngine {
    /// 只展示这个地点所属遛狗中的实地打点，不能用遛狗中心或地名补全缺失坐标。
    public static func recentSocialEvents(for place: PlaceCluster, events: [WalkEventDTO], dogID: UUID? = nil) -> [WalkEventDTO] {
        guard let center = place.centroid, center.isValid else { return [] }
        let walks = Set(place.walkIDs)
        let nearby = events.filter { event in
            guard dogID == nil || event.dogID == dogID, event.type == .social, let id = event.walkID, walks.contains(id),
                  let lat = event.latitude, let lon = event.longitude else { return false }
            let point = GeoCoordinate(latitude: lat, longitude: lon)
            return point.isValid && GeoMath.distanceMeters(from: center, to: point) <= 200
        }
        return Array(nearby.sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp > $1.timestamp }
            return $0.id.uuidString < $1.id.uuidString
        }.prefix(3))
    }

    /// 将所有带坐标或边界框的遛狗记录按中心点距离（默认 400 m）聚合成常去地点。
    /// 支持传入轻量摘要 DTO（仅有 `bounds` 而无 `points`），无需解码全部轨迹点。
    public static func cluster(
        walks: [WalkRecordDTO],
        radiusMeters: Double = 400
    ) -> [PlaceCluster] {
        struct WorkingCluster {
            var anchorWalkID: UUID
            var title: String
            var city: String?
            var latSum: Double
            var lonSum: Double
            var count: Int
            var walkIDs: [UUID]
            var lastVisited: Date
            var totalActiveSeconds: Int
            var totalDistanceMeters: Double

            var centroid: GeoCoordinate {
                GeoCoordinate(latitude: latSum / Double(count), longitude: lonSum / Double(count))
            }
        }

        var working: [WorkingCluster] = []
        let sorted = walks.sorted { $0.startDate > $1.startDate }

        for walk in sorted {
            guard let center = GeoMath.centroid(for: walk.points) ?? walk.bounds?.center, center.isValid else { continue }
            if let idx = working.firstIndex(where: { GeoMath.distanceMeters(from: $0.centroid, to: center) <= radiusMeters }) {
                working[idx].latSum += center.latitude
                working[idx].lonSum += center.longitude
                working[idx].count += 1
                working[idx].walkIDs.append(walk.id)
                working[idx].lastVisited = max(working[idx].lastVisited, walk.startDate)
                working[idx].totalActiveSeconds += walk.activeSeconds
                working[idx].totalDistanceMeters += walk.distanceMeters
                if working[idx].title == "未命名地点", let name = walk.placeName, !name.isEmpty {
                    working[idx].title = name
                }
                if working[idx].city == nil, let city = walk.cityName, !city.isEmpty {
                    working[idx].city = city
                }
            } else {
                let fallbackTitle = (walk.placeName?.isEmpty == false ? walk.placeName! : nil)
                    ?? (walk.cityName?.isEmpty == false ? walk.cityName! : nil)
                    ?? "未命名地点"
                working.append(WorkingCluster(
                    anchorWalkID: walk.id,
                    title: fallbackTitle,
                    city: walk.cityName,
                    latSum: center.latitude,
                    lonSum: center.longitude,
                    count: 1,
                    walkIDs: [walk.id],
                    lastVisited: walk.startDate,
                    totalActiveSeconds: walk.activeSeconds,
                    totalDistanceMeters: walk.distanceMeters
                ))
            }
        }

        return working
            .map { cluster in
                // 使用稳定无冲突 ID（以该聚类最早/锚点记录 UUID 为基），避免质心漂移导致重复 ID
                let stableID = "place_\(cluster.anchorWalkID.uuidString.lowercased())"
                return PlaceCluster(
                    id: stableID,
                    title: cluster.title,
                    city: cluster.city,
                    centroid: cluster.centroid,
                    walkIDs: cluster.walkIDs,
                    lastVisited: cluster.lastVisited,
                    totalActiveSeconds: cluster.totalActiveSeconds,
                    totalDistanceMeters: cluster.totalDistanceMeters
                )
            }
            .sorted {
                if $0.visitCount != $1.visitCount { return $0.visitCount > $1.visitCount }
                return $0.lastVisited > $1.lastVisited
            }
    }

    /// 供「仅地点名模式」使用的无坐标地点聚类（按城市 + 地点名聚合，不输出任何经纬度）。
    public static func clusterByNameOnly(walks: [WalkRecordDTO]) -> [PlaceCluster] {
        var groups: [String: [WalkRecordDTO]] = [:]
        for walk in walks {
            let title = (walk.placeName?.isEmpty == false ? walk.placeName! : nil)
                ?? (walk.cityName?.isEmpty == false ? walk.cityName! : nil)
            guard let title else { continue }
            let key = "\(walk.cityName ?? "")|\(title)"
            groups[key, default: []].append(walk)
        }
        return groups.map { key, list in
            let sorted = list.sorted { $0.startDate > $1.startDate }
            let first = sorted[0]
            let title = (first.placeName?.isEmpty == false ? first.placeName! : nil) ?? first.cityName ?? "常去地点"
            return PlaceCluster(
                id: "name_\(key)",
                title: title,
                city: first.cityName,
                centroid: nil,
                walkIDs: sorted.map(\.id),
                lastVisited: first.startDate,
                totalActiveSeconds: sorted.reduce(0) { $0 + $1.activeSeconds },
                totalDistanceMeters: sorted.reduce(0.0) { $0 + $1.distanceMeters }
            )
        }
        .sorted {
            if $0.visitCount != $1.visitCount { return $0.visitCount > $1.visitCount }
            return $0.lastVisited > $1.lastVisited
        }
    }

    /// 离家超过阈值（默认 30 km）且尚未归属任何旅行时，自动聚合相近日期且同城/邻近的外出遛狗生成旅行建议。
    public static func detectTripSuggestions(
        walks: [WalkRecordDTO],
        existingTrips: [TripDTO],
        homeCenter: GeoCoordinate?,
        thresholdKm: Double = 30.0
    ) -> [TripSuggestion] {
        guard let homeCenter, homeCenter.isValid else { return [] }
        let assignedWalkIDs = Set(existingTrips.flatMap(\.walkIDs))
        let thresholdMeters = thresholdKm * 1000.0

        struct FarWalk {
            let walk: WalkRecordDTO
            let coord: GeoCoordinate
            let distKm: Double
        }

        let farWalks: [FarWalk] = walks
            .filter { !assignedWalkIDs.contains($0.id) && $0.tripID == nil }
            .compactMap { walk in
                let coord = walk.points.first.map { GeoCoordinate(latitude: $0.latitude, longitude: $0.longitude) }
                    ?? GeoMath.centroid(for: walk.points)
                    ?? walk.bounds?.center
                guard let coord, coord.isValid else { return nil }
                let dist = GeoMath.distanceMeters(from: homeCenter, to: coord)
                guard dist >= thresholdMeters else { return nil }
                return FarWalk(walk: walk, coord: coord, distKm: dist / 1000.0)
            }
            .sorted { $0.walk.startDate < $1.walk.startDate }

        guard !farWalks.isEmpty else { return [] }

        var groups: [[FarWalk]] = []
        for item in farWalks {
            if var last = groups.last, let prev = last.last {
                let timeClose = item.walk.startDate.timeIntervalSince(prev.walk.endDate) <= 48 * 3600
                let spatialClose = GeoMath.distanceMeters(from: prev.coord, to: item.coord) <= 80_000
                let cityCompatible: Bool = {
                    if let c1 = prev.walk.cityName, !c1.isEmpty, let c2 = item.walk.cityName, !c2.isEmpty {
                        return c1 == c2 || spatialClose
                    }
                    return spatialClose
                }()
                if timeClose && cityCompatible {
                    last.append(item)
                    groups[groups.count - 1] = last
                    continue
                }
            }
            groups.append([item])
        }

        return groups.map { group in
            let first = group[0].walk
            let last = group[group.count - 1].walk
            let maxDist = group.map(\.distKm).max() ?? thresholdKm
            let city = group.compactMap { $0.walk.cityName?.isEmpty == false ? $0.walk.cityName : nil }.first
            let place = group.compactMap { $0.walk.placeName?.isEmpty == false ? $0.walk.placeName : nil }.first
            let dest = city ?? place ?? "远途出行"
            return TripSuggestion(
                primaryWalkID: first.id,
                suggestedTitle: "\(dest)之旅",
                city: city,
                startDate: first.startDate,
                endDate: last.endDate,
                distanceFromHomeKm: maxDist,
                matchingWalkIDs: group.map(\.walk.id)
            )
        }.reversed()
    }
}

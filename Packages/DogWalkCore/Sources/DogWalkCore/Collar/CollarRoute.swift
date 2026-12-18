import Foundation

public extension CollarSessionPayload {
    /// Projected positions are opt-in. Raw GPS and the odometer are kept independent.
    func correctedRoute(owner: [RoutePoint], ownerStart: Date, leash: Double) -> (points: [RoutePoint], adjusted: Int) {
        let offset = startDate.timeIntervalSince(ownerStart)
        let anchors = owner.filter { $0.horizontalAccuracy > 0 && $0.horizontalAccuracy <= 8 }
            .sorted { $0.timestampOffsetSeconds < $1.timestampOffsetSeconds }
        var index = 0, adjusted = 0
        var result: [RoutePoint] = []
        for sample in points {
            var coordinate = sample
            if sample.isProjected { coordinate.flags |= 1 }
            guard var point = coordinate.toRoutePoint() else { continue }
            let time = point.timestampOffsetSeconds + offset
            if leash >= 1, leash <= 15, !anchors.isEmpty {
                while index+1 < anchors.count &&
                        abs(anchors[index+1].timestampOffsetSeconds-time) < abs(anchors[index].timestampOffsetSeconds-time) {
                    index += 1
                }
                let anchor = anchors[index]
                let dx = anchor.longitude - point.longitude
                let dy = anchor.latitude - point.latitude
                let distance = 111195 * hypot(dx * cos(point.latitude * .pi / 180), dy)
                let radius = leash + anchor.horizontalAccuracy
                if abs(anchor.timestampOffsetSeconds-time) <= 1.5,
                   point.horizontalAccuracy > anchor.horizontalAccuracy, distance > radius,
                   distance <= radius + 3 * point.horizontalAccuracy {
                    let weight = min(0.85, point.horizontalAccuracy / (point.horizontalAccuracy + anchor.horizontalAccuracy))
                    let gain = weight * (distance-radius) / distance
                    point.latitude += dy * gain
                    point.longitude += dx * gain
                    adjusted += 1
                }
            }
            result.append(point)
        }
        return (result, adjusted)
    }
}

import Foundation

/// One active interval between pauses. Pedometer reports are cumulative,
/// never deltas. Compare estimates for the same interval; don't add them.
struct WalkingInterval: Sendable {
    let start: Date
    var end: Date?
    private var lastFix: Date?
    private var coverage: TimeInterval = 0
    private var gps = 0.0
    private var anchor: GeoCoordinate?
    private var anchorDistance = 0.0
    private var supported = 0.0
    private var streak = 0
    private var previousAccuracy = Double.infinity
    private var sampleEnd: Date?
    private var steps: Int?
    private var meters: Double?

    init(start: Date) { self.start = start }

    mutating func fix(at date: Date, meters: Double, accuracy: Double, coordinate: GeoCoordinate? = nil) {
        guard end == nil, date >= start, date > (lastFix ?? .distantPast),
              meters.isFinite, meters >= 0, (0...65).contains(accuracy) else { return }
        if let lastFix {
            let dt = date.timeIntervalSince(lastFix)
            let accurate = max(previousAccuracy, accuracy) <= 15
            let regular = dt <= 12 && accurate
            if regular { coverage += dt }
            let sparse = accurate && dt >= 25 && dt < 60 && meters >= 12 && meters <= dt * 2.5
            if (dt < 25 && meters <= max(8, 5 * dt + 6)) || sparse {
                gps += meters
                if accurate && meters <= dt * 2.5 + 2 && meters > 0 {
                    streak += 1
                    anchorDistance += meters
                    // Require real displacement over several fixes. Stationary
                    // jitter can accumulate metres while ending near its origin.
                    if streak >= 3 && anchorDistance >= 20 {
                        let net = anchor.flatMap { a in coordinate.map { GeoMath.distanceMeters(from: a, to: $0) } }
                        if (net ?? anchorDistance) >= max(18, 0.7 * anchorDistance) {
                            supported += anchorDistance
                        }
                        anchor = coordinate
                        anchorDistance = 0
                        streak = 0
                    }
                } else {
                    anchor = coordinate
                    anchorDistance = 0
                    streak = 0
                }
            } else {
                anchor = coordinate
                anchorDistance = 0
                streak = 0
            }
        } else {
            anchor = coordinate
        }
        previousAccuracy = accuracy
        lastFix = date
    }

    mutating func update(through date: Date, steps: Int, meters: Double?) {
        guard date >= start, date >= (sampleEnd ?? start), date <= (end ?? .distantFuture),
              steps >= (self.steps ?? 0), Double(steps) <= 6 * date.timeIntervalSince(start) + 10 else { return }
        self.steps = steps
        sampleEnd = date
        self.meters = meters.flatMap { $0.isFinite && $0 >= 0 && $0 <= 2.5 * Double(steps) + 5 ? $0 : nil }
    }

    func reading(at date: Date) -> WalkingReading {
        let duration = (end ?? date).timeIntervalSince(start)
        let gpsOnly = WalkingReading(distance: gps, steps: steps)
        guard let steps, let sampleEnd else { return gpsOnly }
        let estimate = (meters ?? 0) > 0 ? (meters ?? 0) : Double(steps) * 0.70
        // Prefer a continuous, plausible outdoor track. A few scattered
        // basement fixes or a stationary GPS jump must not win by being longer.
        let continuous = coverage >= duration * 0.75
        let consistent = abs(gps - estimate) <= max(4, estimate * 0.28)
        let stale = (end ?? date).timeIntervalSince(sampleEnd) > 15
        if supported >= 30, supported >= gps * 0.65, gps >= estimate || consistent { return gpsOnly }
        if continuous && (stale || (consistent && gps > 0 && steps > 0)) { return gpsOnly }
        if stale && gps > estimate { return gpsOnly }
        return WalkingReading(distance: estimate, steps: steps, estimated: estimate > 0)
    }
}

public struct WalkingReading: Sendable {
    public var distance: Double
    public var steps: Int?
    public var estimated: Bool
    public init(distance: Double = 0, steps: Int? = nil, estimated: Bool = false) {
        self.distance = distance
        self.steps = steps
        self.estimated = estimated
    }
}

#if os(iOS) || os(watchOS)
import CoreMotion

@MainActor
public final class WalkingMeter {
    private let sensor = CMPedometer()
    private var intervals: [WalkingInterval] = []
    private var base = WalkingReading()
    private var generation = UUID()
    private var querying = Set<Int>()
    public var onChange: (@MainActor (WalkingReading) -> Void)?
    public var denied: Bool {
        let status = CMPedometer.authorizationStatus()
        return status == .denied || status == .restricted
    }

    public init() {}

    public func reset(base: WalkingReading = WalkingReading()) {
        generation = UUID()
        sensor.stopUpdates()
        intervals.removeAll()
        querying.removeAll()
        self.base = base
        onChange = nil
    }

    public func resume(at date: Date) {
        let index = intervals.count
        intervals.append(WalkingInterval(start: date))
        guard CMPedometer.isStepCountingAvailable(), !denied else { return }
        sensor.startUpdates(from: date, withHandler: handler(index, final: false))
    }

    public func fix(at date: Date, meters: Double, accuracy: Double, coordinate: GeoCoordinate? = nil) {
        guard !intervals.isEmpty else { return }
        intervals[intervals.count - 1].fix(at: date, meters: meters, accuracy: accuracy, coordinate: coordinate)
        publish()
    }

    public func pause(at date: Date) {
        guard let last = intervals.last, last.end == nil else { return }
        let index = intervals.count - 1
        intervals[index].end = date
        sensor.stopUpdates()
        guard date > last.start, CMPedometer.isStepCountingAvailable(), !denied else { return }
        querying.insert(index)
        sensor.queryPedometerData(from: last.start, to: date, withHandler: handler(index, final: true))
    }

    public func finish(at date: Date) async {
        pause(at: date)
        // A missing permission response must never block saving.
        for _ in 0..<20 where !querying.isEmpty && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        publish()
        generation = UUID()
        querying.removeAll()
    }

    private func handler(_ index: Int, final: Bool) -> CMPedometerHandler {
        let token = generation
        return { [weak self] data, _ in
            let date = data?.endDate
            let count = data?.numberOfSteps.intValue
            let distance = data?.distance?.doubleValue
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                if final { self.querying.remove(index) }
                guard let date, let count, final || self.intervals[index].end == nil else { return }
                self.intervals[index].update(through: final ? (self.intervals[index].end ?? date) : date,
                                             steps: count, meters: distance)
                self.publish()
            }
        }
    }

    private func publish() {
        let now = Date()
        var result = base
        for interval in intervals {
            let part = interval.reading(at: now)
            result.distance += part.distance
            if let count = part.steps { result.steps = (result.steps ?? 0) + count }
            result.estimated = result.estimated || part.estimated
        }
        onChange?(result)
    }
}
#endif

import Foundation

public enum GPXCodec {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    public enum GPXError: Error, LocalizedError {
        case emptyTrack
        case invalidXML

        public var errorDescription: String? {
            switch self {
            case .emptyTrack: "GPX 文件中未找到有效轨迹点。"
            case .invalidXML: "GPX XML 格式无法解析。"
            }
        }
    }

    public static func exportGPX(for walk: WalkRecordDTO, includeSummary: Bool = true) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let title = xmlEscape(walk.placeName ?? "遛狗记录")
        var lines: [String] = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<gpx version="1.1" creator="带狗去 (DogWalk)" xmlns="http://www.topografix.com/GPX/1/1" xmlns:dw="urn:dogwalk:summary:1">"#,
            "  <metadata>",
            "    <name>\(title)</name>",
            "    <time>\(formatter.string(from: walk.startDate))</time>",
            "  </metadata>"
        ]

        if includeSummary, walk.distanceMeters.isFinite, walk.distanceMeters >= 0 {
            let start = formatter.string(from: walk.startDate)
            let end = formatter.string(from: walk.endDate)
            lines.insert(#"    <extensions><dw:summary meters="\#(walk.distanceMeters)" seconds="\#(walk.activeSeconds)" start="\#(start)" end="\#(end)" points="\#(walk.points.count)"/></extensions>"#,
                         at: lines.count - 1)
        }

        // 导出的事件点作为 GPX Waypoint
        for event in walk.events {
            guard let lat = event.latitude, let lon = event.longitude,
                  GeoCoordinate(latitude: lat, longitude: lon).isValid else { continue }
            lines.append(#"  <wpt lat="\#(formatCoord(lat))" lon="\#(formatCoord(lon))">"#)
            lines.append("    <time>\(formatter.string(from: event.timestamp))</time>")
            lines.append("    <name>\(xmlEscape(event.type.displayName))</name>")
            if let note = event.note, !note.isEmpty {
                lines.append("    <desc>\(xmlEscape(note))</desc>")
            }
            lines.append("    <type>\(xmlEscape(event.type.rawValue))</type>")
            lines.append("  </wpt>")
        }

        lines.append("  <trk>")
        lines.append("    <name>\(title)</name>")
        lines.append("    <trkseg>")
        for point in walk.points {
            guard GeoCoordinate(latitude: point.latitude, longitude: point.longitude).isValid else { continue }
            let pointDate = walk.startDate.addingTimeInterval(point.timestampOffsetSeconds)
            lines.append(#"      <trkpt lat="\#(formatCoord(point.latitude))" lon="\#(formatCoord(point.longitude))">"#)
            if let alt = point.altitude, alt.isFinite {
                lines.append("        <ele>\(String(format: "%.1f", locale: posixLocale, alt))</ele>")
            }
            lines.append("        <time>\(formatter.string(from: pointDate))</time>")
            lines.append("      </trkpt>")
        }
        lines.append("    </trkseg>")
        lines.append("  </trk>")
        lines.append("</gpx>")
        return lines.joined(separator: "\n")
    }

    public static func parseGPX(data: Data, defaultWalkerName: String = "外部导入") throws -> WalkRecordDTO {
        try parseWithSummary(data: data, defaultWalkerName: defaultWalkerName).walk
    }

    public static func parseWithSummary(data: Data, defaultWalkerName: String = "外部导入") throws -> (walk: WalkRecordDTO, settled: Bool) {
        let delegate = GPXParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else {
            throw GPXError.invalidXML
        }
        let segments = delegate.segments.filter { !$0.isEmpty }
        let flatRaw = segments.flatMap { $0 }
        guard !flatRaw.isEmpty else {
            throw GPXError.emptyTrack
        }

        // 仅当全部点均有时间戳时按时间排序；混合缺失时间戳时保持原顺序，避免 .distantPast 破坏时间轴
        let allHaveTime = flatRaw.allSatisfy { $0.time != nil }
        let orderedSegments: [[GPXParserDelegate.RawPoint]] = allHaveTime
            ? segments.map { $0.sorted { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) } }
            : segments

        let allTimed = orderedSegments.flatMap { $0 }.compactMap(\.time)
        let earliest = allTimed.min() ?? Date()
        let latest = allTimed.max() ?? earliest
        let summary = delegate.summary.flatMap { value -> GPXParserDelegate.Summary? in
            let duration = value.end.timeIntervalSince(value.start)
            guard allHaveTime, delegate.summaryCount == 1, value.count == flatRaw.count,
                  value.start <= earliest, latest <= value.end.addingTimeInterval(1),
                  (0...604800).contains(duration), value.seconds >= 0, Double(value.seconds) <= duration + 1,
                  value.meters.isFinite, (0...max(100, duration * 12)).contains(value.meters) else { return nil }
            return value
        }
        let start = summary?.start ?? earliest
        let end = summary?.end ?? latest

        var allPoints: [RoutePoint] = []
        var totalDistance = 0.0
        var lastOffset = 0.0
        var pointIndex = 0

        for seg in orderedSegments {
            var segPoints: [RoutePoint] = []
            for raw in seg {
                let offset: Double
                if let t = raw.time {
                    offset = max(0, t.timeIntervalSince(start))
                    lastOffset = max(lastOffset, offset)
                } else {
                    offset = pointIndex == 0 ? 0 : (lastOffset + 5)
                    lastOffset = offset
                }
                let pt = RoutePoint(
                    timestampOffsetSeconds: offset,
                    latitude: raw.lat,
                    longitude: raw.lon,
                    horizontalAccuracy: 10,
                    altitude: raw.ele
                )
                segPoints.append(pt)
                allPoints.append(pt)
                pointIndex += 1
            }
            totalDistance += GeoMath.totalDistanceMeters(points: segPoints)
        }

        let activeSeconds = max(Int(end.timeIntervalSince(start)), Int(lastOffset.rounded()))
        let walkID = UUID()

        let events: [WalkEventDTO] = delegate.waypoints.compactMap { wp in
            let type = WalkEventType(rawValue: wp.type ?? "") ?? .note
            let resolvedNote: String? = {
                if let desc = wp.desc, !desc.isEmpty { return desc }
                if let name = wp.name, !name.isEmpty, name != type.displayName { return name }
                return nil
            }()
            return WalkEventDTO(
                walkID: walkID,
                type: type,
                timestamp: wp.time ?? start,
                latitude: wp.lat,
                longitude: wp.lon,
                note: resolvedNote
            )
        }

        let walk = WalkRecordDTO(
            id: walkID,
            startDate: start,
            endDate: end > start ? end : start.addingTimeInterval(Double(activeSeconds)),
            activeSeconds: summary?.seconds ?? max(1, activeSeconds),
            distanceMeters: summary?.meters ?? totalDistance,
            source: .importFile,
            walkerName: defaultWalkerName,
            placeName: delegate.trackName ?? delegate.metadataName,
            events: events,
            points: allPoints,
            bounds: GeoMath.bounds(for: allPoints)
        )
        return (walk, summary != nil)
    }

    private static func formatCoord(_ value: Double) -> String {
        String(format: "%.6f", locale: posixLocale, value)
    }

    private static func xmlEscape(_ text: String) -> String {
        // 剥离 XML 1.0 非法控制字符
        let safeScalars = text.unicodeScalars.filter { scalar in
            let v = scalar.value
            return v == 0x09 || v == 0x0A || v == 0x0D || v >= 0x20
        }
        return String(String.UnicodeScalarView(safeScalars))
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

private final class GPXParserDelegate: NSObject, XMLParserDelegate {
    struct Summary {
        let meters: Double
        let seconds: Int
        let start: Date
        let end: Date
        let count: Int
    }
    var summary: Summary?
    var summaryCount = 0

    struct RawPoint {
        var lat: Double
        var lon: Double
        var ele: Double?
        var time: Date?
    }

    struct RawWaypoint {
        var lat: Double
        var lon: Double
        var name: String?
        var desc: String?
        var type: String?
        var time: Date?
    }

    var trackName: String?
    var metadataName: String?
    var segments: [[RawPoint]] = []
    var waypoints: [RawWaypoint] = []

    private var elementStack: [String] = []
    private var currentText = ""
    private var extensionDepth = 0
    private var currentSegment: [RawPoint] = []
    private var currentPoint: RawPoint?
    private var currentWaypoint: RawWaypoint?

    private func localName(_ elementName: String) -> String {
        if let idx = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: idx)...])
        }
        return elementName
    }

    private func parseDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return DogWalkJSON.parseISO8601(trimmed)
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = localName(elementName)
        elementStack.append(name)
        currentText = ""

        if namespaceURI == "urn:dogwalk:summary:1", elementStack == ["gpx", "metadata", "extensions", "summary"] {
            summaryCount += 1
            if let meters = Double(attributeDict["meters"] ?? ""), let seconds = Int(attributeDict["seconds"] ?? ""),
               let start = parseDate(attributeDict["start"] ?? ""), let end = parseDate(attributeDict["end"] ?? ""),
               let count = Int(attributeDict["points"] ?? "") {
                summary = Summary(meters: meters, seconds: seconds, start: start, end: end, count: count)
            }
        }
        if name == "extensions" {
            extensionDepth += 1
            return
        }
        guard extensionDepth == 0 else { return }

        switch name {
        case "trkseg":
            currentSegment = []
        case "trkpt", "rtept":
            if let latStr = attributeDict["lat"], let lonStr = attributeDict["lon"],
               let lat = Double(latStr), let lon = Double(lonStr),
               GeoCoordinate(latitude: lat, longitude: lon).isValid {
                currentPoint = RawPoint(lat: lat, lon: lon)
            }
        case "wpt":
            if let latStr = attributeDict["lat"], let lonStr = attributeDict["lon"],
               let lat = Double(latStr), let lon = Double(lonStr),
               GeoCoordinate(latitude: lat, longitude: lon).isValid {
                currentWaypoint = RawWaypoint(lat: lat, lon: lon)
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if extensionDepth == 0 {
            currentText += string
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if extensionDepth == 0, let str = String(data: CDATABlock, encoding: .utf8) {
            currentText += str
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = localName(elementName)
        let parent = elementStack.count >= 2 ? elementStack[elementStack.count - 2] : nil
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        defer {
            if !elementStack.isEmpty { elementStack.removeLast() }
            currentText = ""
        }

        if name == "extensions" {
            extensionDepth = max(0, extensionDepth - 1)
            return
        }
        guard extensionDepth == 0 else { return }

        if currentPoint != nil {
            switch name {
            case "ele":
                if let val = Double(trimmed), val.isFinite {
                    currentPoint?.ele = val
                }
            case "time":
                currentPoint?.time = parseDate(trimmed)
            case "trkpt", "rtept":
                if let p = currentPoint {
                    currentSegment.append(p)
                }
                currentPoint = nil
            default:
                break
            }
        } else if currentWaypoint != nil {
            switch name {
            case "name":
                if !trimmed.isEmpty { currentWaypoint?.name = trimmed }
            case "desc":
                if !trimmed.isEmpty { currentWaypoint?.desc = trimmed }
            case "type":
                if !trimmed.isEmpty { currentWaypoint?.type = trimmed }
            case "time":
                currentWaypoint?.time = parseDate(trimmed)
            case "wpt":
                if let wp = currentWaypoint {
                    waypoints.append(wp)
                }
                currentWaypoint = nil
            default:
                break
            }
        } else {
            switch name {
            case "trkseg", "rte":
                if !currentSegment.isEmpty {
                    segments.append(currentSegment)
                    currentSegment = []
                }
            case "name":
                if !trimmed.isEmpty {
                    if parent == "trk" || parent == "rte", trackName == nil {
                        trackName = trimmed
                    } else if parent == "metadata", metadataName == nil {
                        metadataName = trimmed
                    }
                }
            default:
                break
            }
        }
    }
}

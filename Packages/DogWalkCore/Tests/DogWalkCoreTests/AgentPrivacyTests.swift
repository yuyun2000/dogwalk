import Foundation
import Testing
@testable import DogWalkCore

@Suite("Agent 导出隐私")
struct AgentPrivacyTests {
    private let workoutID = UUID()
    private let home = GeoCoordinate(latitude: 30, longitude: 120)
    private let now = Date()

    private func walk(source: WalkSource) -> WalkRecordDTO {
        WalkRecordDTO(
            startDate: now, endDate: now.addingTimeInterval(600),
            activeSeconds: 600, distanceMeters: 820, averageHeartRate: 134.75,
            source: source, hkWorkoutID: workoutID, dogIDs: [UUID()],
            note: "沿河散步",
            points: [
                RoutePoint(timestampOffsetSeconds: 0, latitude: home.latitude, longitude: home.longitude),
                RoutePoint(timestampOffsetSeconds: 600, latitude: 30.007, longitude: 120)
            ],
            photoAssetIDs: ["local-photo-id"], inlinePhotosBase64: ["aGVsbG8="]
        )
    }

    @Test("无论位置权限和记录来源，概览保留，JSON 不含人的心率、健康训练标识和照片")
    func walkPrivacy() throws {
        let cases: [(AgentPrivacySettings, Int)] = [
            (.init(mode: .exact), 2),
            (.init(mode: .exact, includeRoutes: false), 0),
            (.init(mode: .homeRadius, homeCenter: home), 1),
            (.init(mode: .homeRadius), 0),
            (.init(mode: .placeNameOnly), 0)
        ]
        for source in WalkSource.allCases {
            let original = walk(source: source)
            for (settings, pointCount) in cases {
                let safe = PrivacyRedactor.redact(walk: original, settings: settings)
                let data = try DogWalkJSON.makeEncoder().encode(safe)
                let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
                for field in ["averageHeartRate", "hkWorkoutID", "photoAssetIDs", "inlinePhotosBase64"] {
                    #expect(json[field] == nil)
                }
                #expect(safe.id == original.id)
                #expect(safe.dogIDs == original.dogIDs)
                #expect(safe.source == source)
                #expect(safe.activeSeconds == original.activeSeconds)
                #expect(safe.distanceMeters == original.distanceMeters)
                #expect(safe.points.count == pointCount)
                #expect(safe.note == original.note)
            }
            #expect(original.hkWorkoutID == workoutID)
            #expect(original.averageHeartRate == 134.75)
            #expect(original.photoAssetIDs == ["local-photo-id"])
            #expect(original.inlinePhotosBase64 == ["aGVsbG8="])
        }
    }

    @Test("Markdown 即使收到原始记录也不写心率，导出的 GPX 仍可读")
    func summaries() {
        let original = walk(source: .watch)
        let markdown = PrivacyRedactor.renderWalkMarkdown(walk: original, dogNamesByID: [:])
        let safe = PrivacyRedactor.redact(walk: original, settings: .init(mode: .exact))
        let gpx = GPXCodec.exportGPX(for: safe)
        for value in ["心率", "134.75", workoutID.uuidString, "local-photo-id", "aGVsbG8="] {
            #expect(!markdown.contains(value))
            #expect(!gpx.contains(value))
        }
        #expect(markdown.contains("沿河散步"))
        #expect(markdown.contains(ChineseFormat.distance(original.distanceMeters)))
        #expect(gpx.contains("<trkpt"))
    }

    @Test("旅行日记可正常解码，保留正文与关联记录，去除封面、照片和相册标识")
    func tripPrivacy() throws {
        let original = TripDTO(
            title: "周末", startDate: now, endDate: now, coverAssetID: "cover-id", walkIDs: [UUID()],
            entries: [
                TripEntryDTO(day: now, text: "沿河散步", photoAssetIDs: ["first"], inlinePhotosBase64: ["aGVsbG8="]),
                TripEntryDTO(day: now, text: "回家", photoAssetIDs: ["second"])
            ]
        )
        let safe = PrivacyRedactor.redact(trip: original)
        let data = try DogWalkJSON.makeEncoder().encode(safe)
        let decoded = try DogWalkJSON.makeDecoder().decode(TripDTO.self, from: data)
        #expect(decoded.coverAssetID == nil)
        #expect(decoded.walkIDs == original.walkIDs)
        #expect(decoded.entries.map(\.text) == original.entries.map(\.text))
        #expect(decoded.entries.allSatisfy { $0.photoAssetIDs.isEmpty && $0.inlinePhotosBase64 == nil })
        #expect(original.coverAssetID == "cover-id")
        #expect(original.entries.first?.photoAssetIDs == ["first"])
        #expect(original.entries.first?.inlinePhotosBase64 == ["aGVsbG8="])
    }
}

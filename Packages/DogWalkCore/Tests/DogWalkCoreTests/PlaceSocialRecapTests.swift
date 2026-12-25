import DogWalkCore
import Foundation
import Testing

@Suite("足迹社会化回顾")
struct PlaceSocialRecapTests {
    let walkID = UUID()
    var place: PlaceCluster {
        PlaceCluster(id: "park", title: "公园", city: nil,
                     centroid: GeoCoordinate(latitude: 30, longitude: 120), walkIDs: [walkID],
                     lastVisited: .now, totalActiveSeconds: 360, totalDistanceMeters: 300)
    }

    @Test func filterDogBeforeLimit() {
        let a = UUID(), b = UUID()
        let events = (0...3).map { i in
            WalkEventDTO(walkID: walkID, type: .social, timestamp: Date(timeIntervalSince1970: Double(i)),
                         latitude: 30, longitude: 120, dogID: i == 0 ? a : b)
        }
        #expect(PlaceClusterEngine.recentSocialEvents(for: place, events: events, dogID: a).map(\.id) == [events[0].id])
        #expect(PlaceClusterEngine.recentSocialEvents(for: place, events: events).allSatisfy { $0.dogID == b })
    }

    @Test("同一地点取最近三次打点，并保留待确认和修改后的反应")
    func recentMatches() {
        var events = (0..<4).map { offset in
            WalkEventDTO(walkID: walkID, type: .social, timestamp: Date(timeIntervalSince1970: Double(offset)),
                         latitude: 30.0017, longitude: 120, reaction: .pending)
        }
        events[2].reaction = .afraid
        events[1].reaction = .curious
        let matches = PlaceClusterEngine.recentSocialEvents(for: place, events: events)
        #expect(matches.map(\.id) == [events[3].id, events[2].id, events[1].id])
        #expect(matches.map(\.reaction) == [.pending, .afraid, .curious])
    }

    @Test("拒绝未定位、无效坐标、相距过远、其他遛狗及无关类型的打点")
    func rejectUnrelatedEvents() {
        let events = [
            WalkEventDTO(walkID: walkID, type: .social),
            WalkEventDTO(walkID: walkID, type: .social, latitude: 30, longitude: 480),
            WalkEventDTO(walkID: walkID, type: .social, latitude: 30.002, longitude: 120),
            WalkEventDTO(walkID: UUID(), type: .social, latitude: 30, longitude: 120),
            WalkEventDTO(type: .social, latitude: 30, longitude: 120),
            WalkEventDTO(walkID: walkID, type: .note, latitude: 30, longitude: 120)
        ]
        #expect(PlaceClusterEngine.recentSocialEvents(for: place, events: events).isEmpty)
        var hidden = place
        hidden.centroid = nil
        let located = WalkEventDTO(walkID: walkID, type: .social, latitude: 30, longitude: 120)
        #expect(PlaceClusterEngine.recentSocialEvents(for: hidden, events: [located]).isEmpty)
    }
}

import Foundation
import Testing
@testable import DogWalkCore

@Suite("日常遛狗")
struct DailyWalkTests {
    @Test("首条记录无需档案表单，保留已定制的布局")
    func firstRecord() {
        #expect(QuickStartProfile.name("  \n") == "我的狗狗")
        #expect(QuickStartProfile.name(" 团子 🐾  ") == "团子 🐾")
        #expect(QuickStartProfile.name(String(repeating: "🐕", count: 50)).count == 32)
        var layout = AgentUILayoutSpec()
        #expect(layout.supportsSimpleHome)
        layout.phoneHomeModules.swapAt(0, 1)
        #expect(!layout.supportsSimpleHome)
        #expect(!AgentUILayoutSpec(customGreeting: "早上好").supportsSimpleHome)
    }

    @Test("暂停期间移动不计入里程，恢复后从新的位置继续")
    func resumeDistance() {
        func point(_ seconds: Double, _ latitude: Double) -> RoutePoint {
            RoutePoint(timestampOffsetSeconds: seconds, latitude: latitude, longitude: 120, horizontalAccuracy: 4)
        }
        let before = point(10, 30), cached = point(23, 30.0004), after = point(26, 30.0005)
        let next = point(31, 30.00055)
        #expect(GeoMath.evaluateLiveStep(from: before, to: cached, resumedAtOffset: 25) == .reject)
        #expect(GeoMath.evaluateLiveStep(from: before, to: after, resumedAtOffset: 25) == .acceptAsReanchor)
        guard case .acceptAndAddDistance(let distance) = GeoMath.evaluateLiveStep(from: after, to: next, resumedAtOffset: 25) else {
            Issue.record("恢复后遗漏首个有效步长")
            return
        }
        #expect((5.5 ... 5.6).contains(distance))
    }

    @Test("两条通道的重复、迟到和已生效的指令不会反转状态")
    func pauseControl() throws {
        let walkID = UUID()
        var control = WatchPauseControl()
        func changes(_ command: MirrorWalkLivePayload, isPaused: Bool) -> Bool {
            control.shouldChange(command, isPaused: isPaused)
        }
        let request = MirrorWalkLivePayload(kind: .phoneCommand, walkID: walkID, command: .togglePause,
                                           pauseRequested: true, commandTime: 12.25)
        let bytes = try DogWalkJSON.makeEncoder().encode(request)
        let copy = try DogWalkJSON.makeDecoder().decode(MirrorWalkLivePayload.self, from: bytes)
        #expect(copy.walkID == walkID)
        #expect(changes(request, isPaused: false))
        #expect(!changes(copy, isPaused: true))
        #expect(!changes(copy, isPaused: false))
        var resume = request
        resume.pauseRequested = false
        resume.commandTime = 13.5
        #expect(changes(resume, isPaused: true))
        #expect(!changes(copy, isPaused: false))
        resume.commandTime = 14
        #expect(!changes(resume, isPaused: false))
        let legacy = try DogWalkJSON.makeDecoder().decode(MirrorWalkLivePayload.self,
            from: Data(#"{"kind":"phoneCommand","command":"togglePause"}"#.utf8))
        #expect(changes(legacy, isPaused: false))
    }

    @Test("损坏草稿单独保留，缺失或有效草稿不会被移动")
    func invalidDraft() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("draft.json")
        var moved = 0
        func read() -> [String]? {
            WalkCheckpoint.load([String].self, at: url) { moved += 1 }
        }
        #expect(read() == nil)
        try Data("[]".utf8).write(to: url, options: .atomic)
        #expect(read() == [])
        #expect(moved == 0)
        let broken = Data("[".utf8)
        try broken.write(to: url, options: .atomic)
        #expect(read() == nil)
        #expect(moved == 1)
        #expect(!fm.fileExists(atPath: url.path))
        let files = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let retained = try #require(files.first)
        #expect(retained.pathExtension == "invalid")
        #expect(try Data(contentsOf: retained) == broken)
    }
}

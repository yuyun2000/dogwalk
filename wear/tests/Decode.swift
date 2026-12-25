import Foundation
import DogWalkCore

let root = URL(fileURLWithPath: CommandLine.arguments[1])
func sample(_ name: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(name)) }
let challenge = try sample("challenge")
let preview = try CollarSessionPayload.decode(sample("collar-replay-105.dwck"))
precondition(preview.matchesReplay(sessionID: 105, start: preview.startDate, end: preview.endDate))
precondition(!preview.matchesReplay(sessionID: 106, start: preview.startDate, end: preview.endDate))
precondition(!preview.matchesReplay(sessionID: 105, start: preview.startDate.addingTimeInterval(60), end: preview.endDate))
let live = try CollarSessionPayload.decode(sample("00000069/walk.dwck"))
precondition(!live.matchesReplay(sessionID: 105, start: live.startDate, end: live.endDate))
precondition(live.toActivityMetrics().motionRevision == 6)
precondition(live.toRoutePoints() == preview.toRoutePoints())
let walkID = UUID()
for op in [2, 3] {
    let key = Data(repeating: 0, count: 32)
    guard let packet = WatchCollarLink.command(key: key, challenge: challenge, walk: walkID, stop: op == 3)
    else { fatalError("no packet") }
    precondition(WatchCollarLink.command(key: Data(repeating: 1, count: 32), challenge: challenge, walk: walkID, stop: op == 3) == nil)
    let sid = packet.dropFirst().prefix(4).reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    precondition(sid == WatchCollarLink.sessionID(walkID) && sid != 0)
    try packet.write(to: root.appendingPathComponent("watch\(op)"))
}
let profile = WatchCollarLink.command(key: Data(repeating: 0, count: 32), challenge: challenge,
    walk: walkID, stop: false, dog: UUID())!
try profile.write(to: root.appendingPathComponent("profile"))
let gait = try CollarSessionPayload.decode(sample("00000067/walk.dwck"))
let metrics = gait.toActivityMetrics()
precondition(metrics.inferredSeconds == 2 && metrics.shakeSeconds == 1)
precondition(gait.toRoutePoints().count == 13)
let route = gait.correctedRoute(owner: [], ownerStart: gait.startDate, leash: 0)
precondition(route.points.count == 15 && route.points.last?.timestampOffsetSeconds == 15)
let anchor = RoutePoint(timestampOffsetSeconds: 13, latitude: 22.00025, longitude: 114, horizontalAccuracy: 3)
let constrained = gait.correctedRoute(owner: [anchor], ownerStart: gait.startDate, leash: 2)
precondition(constrained.adjusted > 0 && constrained.points.count == route.points.count)
let stale = gait.correctedRoute(owner: [anchor], ownerStart: gait.startDate.addingTimeInterval(100), leash: 2)
precondition(stale.adjusted == 0)
print("Gait OK: projected 2 seconds, trailing gap excluded, leash and stale anchor checked")
let status = try CollarStatusPacket.decode(sample("status"))
precondition(status.sessionId == 0xfedcba98 && status.elapsedSec == 3 && status.fusedDistanceMeters == 6)
var assembler = CollarDataStreamAssembler()
guard case let .sessionList(list) = try assembler.ingest(sample("list")),
      list.count == 1, list[0].sessionId == status.sessionId, list[0].hasGPS, !list[0].isSynced,
      list[0].pointCount == 5 else { fatalError("bad list") }
var corrupt = try sample("chunk0")
corrupt[11] ^= 1
do { _ = try assembler.ingest(corrupt); fatalError("unchecked CRC16") }
catch CollarProtocolError.invalidCRC16 { }
for i in [2, 1, 3] { _ = try assembler.ingest(sample("chunk\(i)")) }
guard case let .sessionData(id, data) = try assembler.ingest(sample("chunk0")) else { fatalError("incomplete") }
let walk = try CollarSessionPayload.decode(data)
precondition(walk.sessionId == id && walk.durationSec == 5 && walk.toRoutePoints().count == 2)
precondition(walk.toActivityMetrics().estimatedSteps == 6)
precondition(walk.toActivityMetrics().includesStepDistance == true)
precondition(walk.toRoutePoints().first?.horizontalAccuracy == 5)
var damaged = data
damaged[39] ^= 1
do { _ = try CollarSessionPayload.decode(damaged); fatalError("unchecked CRC32") }
catch CollarProtocolError.invalidCRC32 { }
guard case let .transferResult(_, result) = try assembler.ingest(sample("ack")),
      result.statusCode == .ackOK, result.totalBytes == data.count else { fatalError("bad ACK") }
print("DogWalkCore OK: status, session list, reordered chunks, DWCK, CRC rejection, ACK")
for path in CommandLine.arguments.dropFirst(2) {
    let recorded = try CollarSessionPayload.decode(Data(contentsOf: URL(fileURLWithPath: path)))
    print("Captured DWCK: \(recorded.durationSec)s, \(recorded.points.count) samples, \(recorded.toRoutePoints().count) GPS points")
}

import Foundation
import CryptoKit

public enum WatchCollarLink {
    public static let grantUUID = "D06A0007-4B7A-4D57-9C31-7A6F5E8B0001"
    public static let remoteUUID = "D06A0008-4B7A-4D57-9C31-7A6F5E8B0001"
    public static let profileUUID = "D06A0009-4B7A-4D57-9C31-7A6F5E8B0001"
    public static let watchFlag: UInt8 = 4

    // Both controllers derive the same nonzero wire identifier after a relaunch.
    public static func sessionID(_ walk: UUID) -> UInt32 {
        var uuid = walk.uuid
        let hash = withUnsafeBytes(of: &uuid) { SHA256.hash(data: Data($0)) }
        return max(1, hash.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
    }

    public static func command(key: Data, challenge: Data, walk: UUID, stop: Bool, dog: UUID? = nil) -> Data? {
        guard key.count == 32, challenge.count == 20,
              challenge.prefix(8).elementsEqual(SHA256.hash(data: key).prefix(8)) else { return nil }
        var sid = sessionID(walk).littleEndian
        var body = Data([stop ? 3 : 2])
        withUnsafeBytes(of: &sid) { body.append(contentsOf: $0) }
        if !stop, let dog {
            var token = sessionID(dog).littleEndian
            withUnsafeBytes(of: &token) { body.append(contentsOf: $0) }
        }
        let tag = HMAC<SHA256>.authenticationCode(for: challenge + body, using: SymmetricKey(data: key))
        body.append(contentsOf: tag.prefix(15))
        return body
    }
}

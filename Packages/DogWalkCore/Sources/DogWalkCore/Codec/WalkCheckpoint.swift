import Foundation

/// Do not treat a protected or temporarily unreadable file as a corrupt draft.
public enum WalkCheckpoint {
    public static func load<T: Decodable>(_ type: T.Type, at url: URL, onInvalid: () -> Void) -> T? {
        guard let bytes = try? Data(contentsOf: url) else { return nil }
        do {
            return try DogWalkJSON.makeDecoder().decode(type, from: bytes)
        } catch {
            let copy = url.deletingLastPathComponent().appendingPathComponent("draft-\(UUID().uuidString).invalid")
            do {
                try FileManager.default.moveItem(at: url, to: copy)
                onInvalid()
            } catch {
                // Keep the file in place. The start guard will prevent overwriting it.
            }
            return nil
        }
    }
}
